import Foundation

/// Converts between currencies using "UAH per 1 unit" rates (Monobank's native quote).
struct CurrencyConverter {
    var uahRates: [String: Double]

    func rate(for code: String) -> Double? {
        code == CurrencyCodes.uah ? 1 : uahRates[code]
    }

    func canConvert(_ code: String) -> Bool { rate(for: code) != nil }

    func convert(_ amount: Decimal, from: String, to: String) -> Decimal? {
        if from == to { return amount }
        guard let fromRate = rate(for: from), let toRate = rate(for: to), toRate > 0 else { return nil }
        let inUAH = amount * Decimal(fromRate)
        return (inUAH / Decimal(toRate)).rounded(scale: 2)
    }
}

/// Which money statistics are about.
enum StatsScope: String, CaseIterable, Identifiable {
    case personal, business, all
    var id: String { rawValue }
    var title: String {
        switch self {
        case .personal: "Особисті"
        case .business: "Бізнес"
        case .all: "Усі"
        }
    }

    func includes(_ tx: TransactionValue) -> Bool {
        guard tx.flow.countsInStats else { return false }
        switch self {
        case .personal: return tx.role != .business
        case .business: return tx.role == .business
        // Salary is income only from the personal point of view; for the whole picture it's
        // money moving from my FOP to my card, and the FOP's client payments are the real income.
        case .all: return tx.flow != .salary
        }
    }
}

/// Lightweight value copy of a transaction, so calculations don't depend on SwiftData.
struct TransactionValue: Hashable {
    var amount: Decimal
    var currencyCode: String
    var category: SpendingCategory
    var date: Date
    var flow: TransactionFlow = .regular
    var role: AccountRole = .personal
}

struct MonthlySummary {
    var income: Decimal = 0
    /// Positive number.
    var expenses: Decimal = 0
    var byCategory: [(category: SpendingCategory, amount: Decimal)] = []
    /// Transactions skipped because their currency had no known rate.
    var unconvertedCount = 0

    var net: Decimal { income - expenses }
}

enum ReportCalculator {
    static func summarize(
        _ transactions: [TransactionValue],
        month: Date,
        base: String,
        converter: CurrencyConverter,
        scope: StatsScope = .all,
        calendar: Calendar = .current
    ) -> MonthlySummary {
        let interval = calendar.monthInterval(containing: month)
        var summary = MonthlySummary()
        var categories: [SpendingCategory: Decimal] = [:]

        for tx in transactions where tx.date >= interval.start && tx.date < interval.end && scope.includes(tx) {
            guard let amount = converter.convert(tx.amount, from: tx.currencyCode, to: base) else {
                summary.unconvertedCount += 1
                continue
            }
            if amount >= 0 {
                summary.income += amount
            } else {
                summary.expenses += -amount
                categories[tx.category, default: 0] += -amount
            }
        }
        summary.byCategory = categories
            .map { (category: $0.key, amount: $0.value) }
            .sorted { $0.amount > $1.amount }
        return summary
    }
}

enum SplitCalculator {
    /// Splits `total` into `count` shares that add up exactly to `total`;
    /// leftover minor units (cents) go to the first shares.
    static func equalShares(total: Decimal, count: Int, scale: Int = 2) -> [Decimal] {
        guard count > 0 else { return [] }
        let unit = pow(Decimal(10), scale)
        let totalUnits = (total * unit).rounded(scale: 0)
        let baseUnits = (totalUnits / Decimal(count)).rounded(scale: 0, mode: .down)
        var remainder = totalUnits - baseUnits * Decimal(count)
        return (0..<count).map { _ in
            var units = baseUnits
            if remainder > 0 {
                units += 1
                remainder -= 1
            }
            return units / unit
        }
    }

    /// The other person's part when I pay `myPercent` of `total` (e.g. 40 → they owe 60%).
    static func otherShare(total: Decimal, myPercent: Int) -> Decimal {
        let clamped = max(0, min(100, myPercent))
        return (total * Decimal(100 - clamped) / 100).rounded(scale: 2)
    }

    struct PersonBalance: Identifiable, Hashable {
        var name: String
        var currencyCode: String
        /// Positive: they owe me. Negative: I owe them.
        var amount: Decimal
        var id: String { "\(name)|\(currencyCode)" }
    }

    /// Net outstanding balance per person across all bills.
    static func balances(for bills: [BillSplit]) -> [PersonBalance] {
        var totals: [String: PersonBalance] = [:]
        func add(_ name: String, _ currency: String, _ amount: Decimal) {
            let key = "\(name.lowercased())|\(currency)"
            totals[key, default: PersonBalance(name: name, currencyCode: currency, amount: 0)].amount += amount
        }
        for bill in bills where !bill.isRejected {
            if bill.paidByMe {
                for share in bill.shares where !share.isMe && !share.isSettled {
                    add(share.personName, bill.currencyCode, share.amount)
                }
            } else if !bill.payerName.isEmpty {
                for share in bill.shares where share.isMe && !share.isSettled {
                    add(bill.payerName, bill.currencyCode, -share.amount)
                }
            }
        }
        return totals.values.filter { $0.amount != 0 }.sorted { $0.name < $1.name }
    }
}
