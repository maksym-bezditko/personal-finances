import Foundation
import SwiftData

/// Applies `FlowDetector` to stored transactions and keeps held-fund balances in sync.
@MainActor
enum FlowService {
    /// Look back this far when detecting patterns.
    static let lookback: TimeInterval = 120 * 86_400

    static func run(context: ModelContext, converter: CurrencyConverter) {
        let since = Date().addingTimeInterval(-lookback)
        let descriptor = FetchDescriptor<TransactionRecord>(predicate: #Predicate { $0.date >= since })
        guard let transactions = try? context.fetch(descriptor), !transactions.isEmpty else { return }
        let funds = (try? context.fetch(FetchDescriptor<HeldFund>())) ?? []

        // Held-money legs already have fund entries, and the user's manual choices are final:
        // both stay as they are. Everything else is re-detected from scratch, so rule improvements
        // also fix older transactions.
        let isFixed = { (tx: TransactionRecord) in tx.flowLocked || tx.flow == .heldFund }
        let items: [FlowDetector.Item] = transactions.compactMap { tx in
            guard let account = tx.account, let id = tx.externalId else { return nil }
            return FlowDetector.Item(
                id: id,
                accountId: account.externalId ?? account.name,
                accountGroup: account.group,
                accountRole: account.role,
                amount: tx.amount,
                currencyCode: tx.currencyCode,
                date: tx.date,
                text: (tx.note + " " + (tx.counterName ?? "")).lowercased(),
                flow: isFixed(tx) ? tx.flow : .regular,
                locked: isFixed(tx)
            )
        }
        let detector = FlowDetector(
            funds: funds.map { FlowDetector.Fund(id: $0.id, currencyCode: $0.currencyCode, keywords: $0.keywords) },
            converter: converter,
            ownerName: UserDefaults.standard.string(forKey: SettingsKey.monobankClientName) ?? ""
        )
        let changes = detector.detect(items)

        let fundsById = Dictionary(uniqueKeysWithValues: funds.map { ($0.id, $0) })

        for tx in transactions where !isFixed(tx) {
            guard let id = tx.externalId, tx.account != nil else { continue }
            let change = changes[id] ?? FlowDetector.Change(flow: .regular)
            if change.flow == tx.flow && change.fundWithdrawal == nil { continue }

            let previous = tx.flow
            tx.flow = change.flow
            tx.heldFundId = change.heldFundId
            let userChoseCategory = tx.categoryStatus == .user
            if !change.flow.countsInStats {
                if !userChoseCategory { tx.category = .transfers }
                if !userChoseCategory { tx.categoryStatus = .rule }
            } else if change.flow == .salary {
                tx.category = .income
                tx.categoryStatus = .rule
            } else if change.flow == .regular, previous != .regular, !userChoseCategory {
                // No longer a transfer: let MCC and the AI decide the category again.
                tx.category = SpendingCategory.from(mcc: tx.mcc ?? 0, amount: tx.amount)
                tx.categoryStatus = .mcc
            }
            if let fundId = change.heldFundId, let amount = change.fundWithdrawal, let fund = fundsById[fundId],
               !fund.entries.contains(where: { $0.transactionExternalId == id }) {
                let entry = HeldFundEntry(amount: -amount, date: tx.date,
                                          note: "Надіслано \((-tx.amount).money(tx.currencyCode)) — \(fund.ownerName)",
                                          transactionExternalId: id)
                entry.fund = fund
                context.insert(entry)
                fund.balance -= amount
            }
        }
        try? context.save()
    }

    /// Seeds the girlfriend's held money on the USD FOP account the first time FOP accounts appear.
    static func seedDefaultHeldFundIfNeeded(context: ModelContext) {
        let key = "heldFund.seeded"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        let accounts = (try? context.fetch(FetchDescriptor<Account>())) ?? []
        guard let usdFop = accounts.first(where: { $0.group == .fop && $0.currencyCode == "USD" }) else { return }
        let existing = (try? context.fetchCount(FetchDescriptor<HeldFund>())) ?? 0
        if existing == 0 {
            let fund = HeldFund(ownerName: "Дівчина", currencyCode: "USD", balance: 4_990, accountExternalId: usdFop.externalId)
            context.insert(fund)
            let entry = HeldFundEntry(amount: 4_990, note: "Початковий баланс")
            entry.fund = fund
            context.insert(entry)
        }
        UserDefaults.standard.set(true, forKey: key)
        try? context.save()
    }
}
