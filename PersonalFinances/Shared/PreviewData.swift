import Foundation
import SwiftData

/// In-memory sample data for SwiftUI previews.
@MainActor
enum PreviewData {
    static let container: ModelContainer = {
        let schema = Schema(AppSchema.models)
        let container = try! ModelContainer(for: schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext

        let card = Account(name: "Platinum ••1234", currencyCode: "UAH", balance: 18_250, source: .monobank,
                           externalId: "demo", monoType: "platinum", role: .personal, syncTransactions: true)
        let white = Account(name: "White ••5678", currencyCode: "UAH", balance: 309, source: .monobank,
                            externalId: "demo-white", monoType: "white", role: .business)
        let fop = Account(name: "FOP USD", currencyCode: "USD", balance: 45_130, source: .monobank,
                          externalId: "demo-fop", monoType: "fop", role: .business)
        let jar = Account(name: "На зал", currencyCode: "UAH", balance: 1_200, source: .monobank,
                          externalId: "demo-jar", isJar: true, role: .savings)
        let cash = Account(name: "Готівка", currencyCode: "UAH", balance: 3_100)
        [card, white, fop, jar, cash].forEach(context.insert)
        context.insert(HeldFund(ownerName: "Дівчина", currencyCode: "USD", balance: 4_990, accountExternalId: "demo-fop"))
        context.insert(Asset(name: "Toyota RAV4", kind: .car, value: 18_000, currencyCode: "USD", purchasePrice: 22_000))

        let calendar = Calendar.current
        let samples: [(Decimal, SpendingCategory, String, Int)] = [
            (-845, .groceries, "Сільпо", 0), (-320, .restaurants, "Львівські круасани", 1),
            (-1_200, .transport, "OKKO", 3), (45_000, .income, "Зарплата", 5),
            (-2_499, .shopping, "Rozetka", 8), (-650, .utilities, "Київстар", 12),
            (-390, .subscriptions, "Netflix", 35), (-1_100, .groceries, "АТБ", 40),
        ]
        for (amount, category, note, daysAgo) in samples {
            let date = calendar.date(byAdding: .day, value: -daysAgo, to: .now)!
            context.insert(TransactionRecord(amount: amount, currencyCode: "UAH", date: date, note: note, category: category, account: card))
        }

        let bill = BillSplit(title: "Вечеря в Канапі", total: 2_400, currencyCode: "UAH")
        context.insert(bill)
        for (i, share) in SplitCalculator.equalShares(total: 2_400, count: 3).enumerated() {
            let s = SplitShare(personName: ["Я", "Олена", "Тарас"][i], amount: share, isMe: i == 0, isSettled: i == 0)
            s.bill = bill
            context.insert(s)
        }

        context.insert(PaymentReminder(title: "Оренда", amount: 15_000, dueDate: calendar.date(byAdding: .day, value: 4, to: .now)!))

        for monthsAgo in 0..<6 {
            let month = calendar.startOfMonth(for: calendar.date(byAdding: .month, value: -monthsAgo, to: .now)!)
            context.insert(BalanceSnapshot(month: month, total: Decimal(110_000 - monthsAgo * 4_500), baseCurrency: "UAH"))
        }
        return container
    }()
}
