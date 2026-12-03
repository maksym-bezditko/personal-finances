import Foundation

/// Finds money-movement patterns in bank statements so they don't distort statistics:
///
/// 1. **Internal transfers** – the same amount leaves one of my accounts and arrives on another within minutes.
/// 2. **Currency exchange** – e.g. USD sold on the FOP and UAH credited to my FOP/card. Detected either by
///    timing (both legs within a few minutes, amounts match at the current rate) or by exchange words.
/// 3. **Own money elsewhere** – transfers between my own accounts that have only one leg in Monobank:
///    from/to my accounts in other banks (counterparty is me), jar top-ups and withdrawals.
/// 4. **Held money withdrawals** – a personal card receives X and then X goes to a person whose money I keep
///    (e.g. girlfriend's USD on the FOP). The USD sale that funded it reduces her balance.
/// 5. **Salary** – at the start of the month, money moved from the FOP to my personal card.
///
/// Pure logic over value types so it can be unit tested.
struct FlowDetector {
    struct Item {
        var id: String
        var accountId: String
        var accountGroup: AccountGroup
        var accountRole: AccountRole
        var amount: Decimal
        var currencyCode: String
        var date: Date
        /// Lower-cased description + counterparty name.
        var text: String
        var flow: TransactionFlow
        var locked: Bool
    }

    struct Fund {
        var id: UUID
        var currencyCode: String
        var keywords: [String]
    }

    struct Change: Equatable {
        var flow: TransactionFlow
        var heldFundId: UUID? = nil
        /// Amount to subtract from the fund (positive number, in the fund's currency).
        var fundWithdrawal: Decimal? = nil
    }

    var funds: [Fund]
    var converter: CurrencyConverter
    /// My name as the bank shows it (e.g. "Шевченко Тарас"), to recognise transfers to/from my other banks.
    var ownerName: String = ""
    var calendar: Calendar = .current

    static let transferWindow: TimeInterval = 15 * 60
    static let crossCurrencyWindow: TimeInterval = 5 * 60
    static let crossCurrencyTolerance = 0.1
    static let exchangeWindow: TimeInterval = 2 * 86_400
    static let withdrawalWindow: TimeInterval = 2 * 86_400
    static let salaryLastDay = 7
    private static let exchangeWords = ["продаж", "купівля", "обмін", "конверт", "exchange", "sale of", "валют"]
    private static let fopWords = ["фоп", "fop", "підприєм"]
    /// Phrases Monobank uses for moves between my own accounts and jars.
    private static let ownTransferWords = [
        "між власними рахунками", "особисті кошти", "поповнення «", "зняття банки", "з банки «", "на банку «",
    ]

    /// Lower-cased name parts; a counterparty must contain at least two of them (surname + first name).
    private var ownerNameParts: [String] {
        ownerName.lowercased().split(whereSeparator: { !$0.isLetter && $0 != "'" && $0 != "’" })
            .map(String.init).filter { $0.count > 1 }
    }

    func detect(_ items: [Item]) -> [String: Change] {
        var changes: [String: Change] = [:]
        var pairedWith: [String: String] = [:]
        let free = { (item: Item) in !item.locked && changes[item.id] == nil }
        let sorted = items.sorted { $0.date < $1.date }
        let outgoing = sorted.filter { $0.amount < 0 }
        let incoming = sorted.filter { $0.amount > 0 }

        let fundKeywords = funds.flatMap(\.keywords)
        let isToFundOwner = { (item: Item) in fundKeywords.contains(where: item.text.contains) }
        let isExchange = { (item: Item) in Self.exchangeWords.contains(where: item.text.contains) }
        let nameParts = ownerNameParts
        let isOwnMoney = { (item: Item) -> Bool in
            if Self.ownTransferWords.contains(where: item.text.contains) { return true }
            guard nameParts.count >= 2 else { return false }
            return nameParts.filter { item.text.contains($0) }.count >= 2
        }
        func pair(_ a: Item, _ b: Item, as flow: TransactionFlow) {
            changes[a.id] = Change(flow: flow)
            changes[b.id] = Change(flow: flow)
            pairedWith[a.id] = b.id
            pairedWith[b.id] = a.id
        }

        // 1. Same-currency transfers between my accounts.
        // Payments to a fund owner and currency-sale proceeds are never "between my accounts".
        for out in outgoing where free(out) && !isToFundOwner(out) && !isExchange(out) {
            if let match = incoming.first(where: {
                free($0) && !isExchange($0) && $0.accountId != out.accountId && $0.currencyCode == out.currencyCode
                    && $0.amount == -out.amount && abs($0.date.timeIntervalSince(out.date)) <= Self.transferWindow
            }) {
                pair(out, match, as: .internalTransfer)
            }
        }

        // 2a. Cross-currency moves between my accounts: both legs within minutes, amounts match at the rate.
        for out in outgoing where free(out) && !isToFundOwner(out) {
            guard let expected = converter.convert(-out.amount, from: out.currencyCode, to: CurrencyCodes.uah) else { continue }
            if let match = incoming.first(where: {
                free($0) && $0.accountId != out.accountId && $0.currencyCode != out.currencyCode
                    && abs($0.date.timeIntervalSince(out.date)) <= Self.crossCurrencyWindow
                    && isClose(converter.convert($0.amount, from: $0.currencyCode, to: CurrencyCodes.uah),
                               expected, tolerance: Self.crossCurrencyTolerance)
            }) {
                pair(out, match, as: .currencyExchange)
            }
        }

        // 2b. Currency sales described as such, with the proceeds arriving later.
        for out in outgoing where free(out) && isExchange(out) {
            guard let expected = converter.convert(-out.amount, from: out.currencyCode, to: CurrencyCodes.uah) else { continue }
            if let match = incoming.first(where: {
                free($0) && $0.currencyCode != out.currencyCode
                    && $0.date >= out.date.addingTimeInterval(-3600)
                    && $0.date <= out.date.addingTimeInterval(Self.exchangeWindow)
                    && isClose(converter.convert($0.amount, from: $0.currencyCode, to: CurrencyCodes.uah), expected, tolerance: 0.05)
            }) {
                pair(out, match, as: .currencyExchange)
            } else {
                changes[out.id] = Change(flow: .currencyExchange)
            }
        }

        // 3. One-legged moves of my own money: other banks in my name, jars.
        for item in sorted where free(item) && !isToFundOwner(item) && isOwnMoney(item) {
            changes[item.id] = Change(flow: .internalTransfer)
        }

        // 4. Withdrawals of held money: the card receives X, then X goes to the fund owner.
        for fund in funds where !fund.keywords.isEmpty {
            for out in outgoing where out.accountRole != .business && !out.locked && out.flow != .heldFund
                && changes[out.id]?.flow != .heldFund && fund.keywords.contains(where: out.text.contains) {
                // Funding leg on the same card shortly before. Without it, it's an ordinary transfer to her.
                guard let funding = incoming.last(where: {
                    $0.accountId == out.accountId && !$0.locked && changes[$0.id]?.flow != .heldFund
                        && $0.date <= out.date && out.date.timeIntervalSince($0.date) <= Self.withdrawalWindow
                        && abs($0.amount + out.amount) <= 1
                }) else { continue }
                // The fund-currency sale that produced the money.
                let sale = outgoing.last(where: {
                    $0.currencyCode == fund.currencyCode && $0.amount < 0
                        && (changes[$0.id]?.flow == .currencyExchange || $0.flow == .currencyExchange)
                        && $0.date <= out.date && out.date.timeIntervalSince($0.date) <= Self.withdrawalWindow * 1.5
                })
                let withdrawal = sale.map { -$0.amount }
                    ?? converter.convert(-out.amount, from: out.currencyCode, to: fund.currencyCode)

                changes[out.id] = Change(flow: .heldFund, heldFundId: fund.id, fundWithdrawal: withdrawal)
                changes[funding.id] = Change(flow: .heldFund, heldFundId: fund.id)
                if let other = pairedWith[funding.id], changes[other]?.flow == .internalTransfer {
                    changes[other] = Change(flow: .heldFund, heldFundId: fund.id)
                }
                if let sale {
                    changes[sale.id] = Change(flow: .heldFund, heldFundId: fund.id)
                    if let other = pairedWith[sale.id] {
                        changes[other] = Change(flow: .heldFund, heldFundId: fund.id)
                    }
                }
            }
        }

        // 5. Salary: early in the month, money from the FOP lands on a personal card.
        for inc in incoming where !inc.locked && inc.accountRole == .personal
            && calendar.component(.day, from: inc.date) <= Self.salaryLastDay {
            let current = changes[inc.id]?.flow ?? inc.flow
            guard current == .internalTransfer || current == .regular else { continue }
            let partner = pairedWith[inc.id].flatMap { id in items.first { $0.id == id } }
            let fromFOP = partner?.accountGroup == .fop || (partner == nil && Self.fopWords.contains(where: inc.text.contains))
            guard fromFOP else { continue }
            changes[inc.id] = Change(flow: .salary)
            if let partner { changes[partner.id] = Change(flow: .ownerPayout) }
        }

        // Only report actual changes.
        return changes.filter { id, change in
            guard let item = items.first(where: { $0.id == id }) else { return false }
            return item.flow != change.flow || change.fundWithdrawal != nil
        }
    }

    private func isClose(_ value: Decimal?, _ expected: Decimal, tolerance: Double) -> Bool {
        guard let value, expected != 0 else { return false }
        return abs((value - expected).doubleValue / expected.doubleValue) <= tolerance
    }
}
