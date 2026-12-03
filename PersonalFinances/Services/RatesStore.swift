import Foundation
import Observation

/// Exchange rates from Monobank's public `/bank/currency` endpoint, cached in UserDefaults.
@MainActor
@Observable
final class RatesStore {
    private(set) var uahRates: [String: Double]
    private(set) var updatedAt: Date?
    private(set) var lastError: String?
    private(set) var isRefreshing = false

    private let client: any MonobankAPI
    private let defaults: UserDefaults
    private static let ratesKey = "rates.uah"
    private static let updatedKey = "rates.updatedAt"

    init(client: any MonobankAPI = MonobankClient(), defaults: UserDefaults = .standard) {
        self.client = client
        self.defaults = defaults
        self.uahRates = defaults.dictionary(forKey: Self.ratesKey) as? [String: Double] ?? [:]
        self.updatedAt = defaults.object(forKey: Self.updatedKey) as? Date
    }

    var converter: CurrencyConverter { CurrencyConverter(uahRates: uahRates) }

    func refreshIfStale(maxAge: TimeInterval = 3600) async {
        if let updatedAt, Date().timeIntervalSince(updatedAt) < maxAge { return }
        await refresh()
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            let list = try await client.currencyRates()
            var map = uahRates
            for rate in list where rate.currencyCodeB == 980 {
                guard let code = CurrencyCodes.alpha(for: rate.currencyCodeA), let mid = rate.midRate else { continue }
                map[code] = mid
            }
            uahRates = map
            updatedAt = .now
            lastError = nil
            defaults.set(map, forKey: Self.ratesKey)
            defaults.set(updatedAt, forKey: Self.updatedKey)
        } catch {
            lastError = error.localizedDescription
        }
    }
}
