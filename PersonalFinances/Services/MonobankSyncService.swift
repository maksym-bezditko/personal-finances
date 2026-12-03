import Foundation
import Observation
import SwiftData

/// Pulls accounts, jars and statements from Monobank into SwiftData,
/// respecting the 1-request-per-minute limit on personal endpoints.
@MainActor
@Observable
final class MonobankSyncService {
    enum State: Equatable {
        case idle
        case working(String)
        case waiting(seconds: Int, next: String)
        case failed(String)
        case finished(Date)
    }

    private(set) var state: State = .idle
    var isBusy: Bool {
        switch state {
        case .working, .waiting: true
        default: false
        }
    }

    private let client: any MonobankAPI
    private let defaults: UserDefaults
    private static let lastRequestKey = "monobank.lastPersonalRequest"

    init(client: any MonobankAPI = MonobankClient(), defaults: UserDefaults = .standard) {
        self.client = client
        self.defaults = defaults
    }

    var hasToken: Bool {
        _ = SyncService.shared.secretsRevision  // re-evaluate when the token arrives from another device
        return KeychainStore.get(.monobankToken) != nil
    }

    /// Saves the token and performs the first sync. The token is removed again if Monobank rejects it.
    func connect(token: String, context: ModelContext, historyDays: Int) async {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        KeychainStore.set(trimmed, for: .monobankToken)
        await sync(context: context, historyDays: historyDays)
    }

    func disconnect(context: ModelContext, deleteData: Bool) {
        KeychainStore.delete(.monobankToken)
        defaults.removeObject(forKey: SettingsKey.monobankClientName)
        if deleteData {
            let monobank = AccountSource.monobank.rawValue
            try? context.delete(model: Account.self, where: #Predicate { $0.sourceRaw == monobank })
            try? context.save()
        }
        state = .idle
    }

    func sync(context: ModelContext, historyDays: Int) async {
        guard !isBusy, let token = KeychainStore.get(.monobankToken) else { return }
        do {
            let info = try await throttled(label: "рахунки") {
                try await self.client.clientInfo(token: token)
            }
            defaults.set(info.name, forKey: SettingsKey.monobankClientName)
            let accounts = upsertAccounts(from: info, context: context)
            try context.save()

            for account in accounts where account.syncTransactions {
                try await importStatement(for: account, token: token, historyDays: historyDays, context: context)
                try context.save()
            }
            state = .finished(.now)
        } catch is CancellationError {
            state = .idle
        } catch {
            if (error as? MonobankError) == .invalidToken {
                KeychainStore.delete(.monobankToken)
            }
            state = .failed(error.localizedDescription)
        }
    }

    // MARK: - Accounts

    private func upsertAccounts(from info: MonoClientInfo, context: ModelContext) -> [Account] {
        let monobank = AccountSource.monobank.rawValue
        let existing = (try? context.fetch(FetchDescriptor<Account>(predicate: #Predicate { $0.sourceRaw == monobank }))) ?? []
        var byId = Dictionary(existing.compactMap { a in a.externalId.map { ($0, a) } }, uniquingKeysWith: { a, _ in a })
        var result: [Account] = []

        for remote in info.accounts {
            let currency = CurrencyCodes.alpha(for: remote.currencyCode) ?? "UAH"
            let balance = Decimal(minorUnits: remote.balance - remote.creditLimit, exponent: CurrencyCodes.exponent(for: currency))
            let account = byId[remote.id] ?? {
                let pan = remote.maskedPan.first.map { " ••" + String($0.suffix(4)) } ?? ""
                let created = Account(
                    name: remote.type == "fop" ? "FOP \(currency)" : "\(remote.type.capitalized)\(pan)",
                    currencyCode: currency,
                    balance: balance,
                    source: .monobank,
                    externalId: remote.id,
                    syncTransactions: true
                )
                context.insert(created)
                byId[remote.id] = created
                return created
            }()
            if account.monoType == nil {
                // First time we learn the type (also upgrades accounts imported by older versions).
                account.role = Account.defaultRole(forMonoType: remote.type)
                if remote.type == "fop" {
                    account.name = "FOP \(currency)"
                } else if account.name.hasPrefix("Mono ") {
                    account.name = String(account.name.dropFirst(5))
                }
            }
            account.monoType = remote.type
            account.balance = balance
            account.currencyCode = currency
            result.append(account)
        }

        for jar in info.jars ?? [] {
            let currency = CurrencyCodes.alpha(for: jar.currencyCode) ?? "UAH"
            let balance = Decimal(minorUnits: jar.balance, exponent: CurrencyCodes.exponent(for: currency))
            let account = byId[jar.id] ?? {
                let created = Account(name: jar.title, currencyCode: currency, balance: balance,
                                      source: .monobank, externalId: jar.id, isJar: true, role: .savings)
                context.insert(created)
                byId[jar.id] = created
                return created
            }()
            if account.name.hasPrefix("Jar: ") {
                account.name = String(account.name.dropFirst(5))
                account.role = .savings
            }
            account.balance = balance
            result.append(account)
        }
        return result
    }

    // MARK: - Statements

    private func importStatement(for account: Account, token: String, historyDays: Int, context: ModelContext) async throws {
        guard let accountId = account.externalId else { return }
        let now = Date()
        let earliest = now.addingTimeInterval(-Double(historyDays) * 86_400)
        // Re-fetch the last 2 days to pick up holds that changed.
        var from = max(earliest, account.lastSyncedAt?.addingTimeInterval(-2 * 86_400) ?? earliest)

        var known = Dictionary(
            account.transactions.compactMap { tx in tx.externalId.map { ($0, tx) } },
            uniquingKeysWith: { a, _ in a }
        )

        while from < now {
            let windowEnd = min(now, from.addingTimeInterval(MonobankClient.maxStatementRange))
            var to = windowEnd
            // Paging: Monobank returns at most 500 items, newest first.
            while true {
                let items = try await throttled(label: "транзакції «\(account.name)»") {
                    try await self.client.statement(token: token, accountId: accountId, from: from, to: to)
                }
                for item in items {
                    let amount = Decimal(minorUnits: item.amount, exponent: CurrencyCodes.exponent(for: account.currencyCode))
                    let date = Date(timeIntervalSince1970: TimeInterval(item.time))
                    let note = [item.description, item.comment].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — ")
                    if let tx = known[item.id] {
                        tx.amount = amount
                        tx.date = date
                        tx.note = note
                        tx.counterName = item.counterName
                    } else {
                        let tx = TransactionRecord(
                            amount: amount, currencyCode: account.currencyCode, date: date, note: note,
                            category: .from(mcc: item.mcc, amount: amount), mcc: item.mcc,
                            externalId: item.id, counterName: item.counterName,
                            categoryStatus: .mcc, account: account
                        )
                        context.insert(tx)
                        known[item.id] = tx
                    }
                }
                guard items.count >= MonobankClient.statementPageSize, let oldest = items.last else { break }
                to = Date(timeIntervalSince1970: TimeInterval(oldest.time - 1))
            }
            from = windowEnd
        }
        account.lastSyncedAt = now
    }

    // MARK: - Rate limiting

    private func throttled<T>(label: String, _ operation: () async throws -> T) async throws -> T {
        if let last = defaults.object(forKey: Self.lastRequestKey) as? Date {
            let wait = MonobankClient.personalRequestInterval - Date().timeIntervalSince(last)
            if wait > 0 {
                for remaining in stride(from: Int(wait.rounded(.up)), to: 0, by: -1) {
                    state = .waiting(seconds: remaining, next: label)
                    try await Task.sleep(for: .seconds(1))
                }
            }
        }
        state = .working("Завантажую \(label)…")
        defaults.set(Date(), forKey: Self.lastRequestKey)
        return try await operation()
    }
}
