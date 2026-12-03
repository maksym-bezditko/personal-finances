import Foundation

/// ISO 4217 helpers. Monobank uses numeric codes (980 = UAH), the app stores alphabetic ones.
enum CurrencyCodes {
    static let uah = "UAH"

    static let numericToAlpha: [Int: String] = [
        980: "UAH", 840: "USD", 978: "EUR", 826: "GBP", 985: "PLN", 756: "CHF",
        203: "CZK", 392: "JPY", 124: "CAD", 36: "AUD", 348: "HUF", 752: "SEK",
        578: "NOK", 208: "DKK", 949: "TRY", 156: "CNY", 933: "BYN", 946: "RON",
        975: "BGN", 376: "ILS", 784: "AED", 764: "THB", 981: "GEL", 398: "KZT",
        498: "MDL", 941: "RSD", 410: "KRW", 356: "INR", 702: "SGD", 344: "HKD",
    ]

    /// Currencies offered in pickers.
    static let common = ["UAH", "USD", "EUR", "GBP", "PLN", "CHF", "CZK"]

    static func alpha(for numeric: Int) -> String? { numericToAlpha[numeric] }

    /// Number of minor-unit digits. Almost everything uses 2.
    static func exponent(for alpha: String) -> Int {
        switch alpha {
        case "JPY", "KRW": return 0
        default: return 2
        }
    }
}
