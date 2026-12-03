import Foundation
import SwiftData

enum NetWorthService {
    struct Total {
        /// Money available now: all accounts minus money held for other people.
        var amount: Decimal
        /// Money on my accounts that belongs to others (already subtracted from `amount`).
        var held: Decimal
        /// Estimated value of property (car, flat, …). Not available right away.
        var assets: Decimal = 0
        /// Currencies we couldn't convert (no rate yet).
        var missingCurrencies: Set<String>

        /// Everything I own: available money + property.
        var wealth: Decimal { amount + assets }
    }

    static func total(of accounts: [Account], heldFunds: [HeldFund] = [], assets: [Asset] = [],
                      in base: String, converter: CurrencyConverter) -> Total {
        var sum: Decimal = 0
        var held: Decimal = 0
        var property: Decimal = 0
        var missing = Set<String>()
        for asset in assets {
            if let value = converter.convert(asset.value, from: asset.currencyCode, to: base) {
                property += value
            } else {
                missing.insert(asset.currencyCode)
            }
        }
        for account in accounts where !account.isArchived {
            if let value = converter.convert(account.balance, from: account.currencyCode, to: base) {
                sum += value
            } else {
                missing.insert(account.currencyCode)
            }
        }
        for fund in heldFunds where fund.balance != 0 {
            if let value = converter.convert(fund.balance, from: fund.currencyCode, to: base) {
                held += value
            } else {
                missing.insert(fund.currencyCode)
            }
        }
        return Total(amount: sum - held, held: held, assets: property, missingCurrencies: missing)
    }

    /// Stores (or updates) this month's snapshot of available money and property.
    @MainActor
    static func recordSnapshot(context: ModelContext, converter: CurrencyConverter, base: String, now: Date = .now) {
        let descriptor = FetchDescriptor<Account>(predicate: #Predicate { !$0.isArchived })
        let accounts = (try? context.fetch(descriptor)) ?? []
        let assets = (try? context.fetch(FetchDescriptor<Asset>())) ?? []
        guard !accounts.isEmpty || !assets.isEmpty else { return }
        let funds = (try? context.fetch(FetchDescriptor<HeldFund>())) ?? []
        let total = total(of: accounts, heldFunds: funds, assets: assets, in: base, converter: converter)
        guard total.missingCurrencies.isEmpty else { return }

        let month = Calendar.current.startOfMonth(for: now)
        let existing = try? context.fetch(FetchDescriptor<BalanceSnapshot>(predicate: #Predicate { $0.month == month }))
        if let snapshot = existing?.first {
            snapshot.total = total.amount
            snapshot.assets = total.assets
            snapshot.baseCurrency = base
            snapshot.takenAt = now
        } else {
            context.insert(BalanceSnapshot(month: month, total: total.amount, assets: total.assets, baseCurrency: base))
        }
        try? context.save()
    }
}
