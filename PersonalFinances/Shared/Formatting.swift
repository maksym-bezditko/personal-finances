import Foundation

extension Decimal {
    /// Localized currency string, e.g. "₴1,234.50".
    func money(_ currencyCode: String) -> String {
        formatted(.currency(code: currencyCode))
    }

    var doubleValue: Double { NSDecimalNumber(decimal: self).doubleValue }

    func rounded(scale: Int = 2, mode: NSDecimalNumber.RoundingMode = .plain) -> Decimal {
        var source = self
        var result = Decimal()
        NSDecimalRound(&result, &source, scale, mode)
        return result
    }

    /// Converts an amount in minor units (kopiyky, cents) into a Decimal.
    init(minorUnits: Int64, exponent: Int = 2) {
        self = Decimal(minorUnits) / pow(Decimal(10), exponent)
    }
}

extension Calendar {
    func startOfMonth(for date: Date) -> Date {
        self.date(from: dateComponents([.year, .month], from: date)) ?? startOfDay(for: date)
    }

    func monthInterval(containing date: Date) -> DateInterval {
        let start = startOfMonth(for: date)
        let end = self.date(byAdding: .month, value: 1, to: start) ?? start
        return DateInterval(start: start, end: end)
    }
}

enum SettingsKey {
    static let baseCurrency = "settings.baseCurrency"
    static let historyDays = "settings.monobank.historyDays"
    static let monobankClientName = "settings.monobank.clientName"
    static let monthlyReportReminder = "settings.monthlyReportReminder"
    static let balanceReminder = "settings.balanceReminder"
}
