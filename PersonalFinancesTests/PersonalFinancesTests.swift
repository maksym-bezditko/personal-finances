import Foundation
import Testing
@testable import PersonalFinances

// Note: Decimal float literals go through Double (33.34 → 33.340000000000004),
// so exact expectations use Decimal(string:).
struct SplitCalculatorTests {
    @Test func equalSharesAddUpToTotal() {
        let shares = SplitCalculator.equalShares(total: 100, count: 3)
        #expect(shares == ["33.34", "33.33", "33.33"].map { Decimal(string: $0)! })
        #expect(shares.reduce(0, +) == 100)
    }

    @Test func equalSharesEvenSplit() {
        #expect(SplitCalculator.equalShares(total: 2_400, count: 3) == [800, 800, 800])
    }

    @Test func equalSharesZeroPeople() {
        #expect(SplitCalculator.equalShares(total: 10, count: 0).isEmpty)
    }
}

struct CurrencyConverterTests {
    let converter = CurrencyConverter(uahRates: ["USD": 41.5, "EUR": 44.0])

    @Test func sameCurrencyIsIdentity() {
        #expect(converter.convert(123.45, from: "USD", to: "USD") == 123.45)
    }

    @Test func toUAH() {
        #expect(converter.convert(100, from: "USD", to: "UAH") == 4_150)
    }

    @Test func crossRate() {
        #expect(converter.convert(44, from: "EUR", to: "USD") == Decimal(string: "46.65"))
    }

    @Test func unknownCurrency() {
        #expect(converter.convert(1, from: "XYZ", to: "UAH") == nil)
    }
}

struct CategoryMappingTests {
    @Test(arguments: [
        (5411, SpendingCategory.groceries),
        (5812, .restaurants),
        (5541, .transport),
        (4829, .transfers),
        (5999, .shopping),
    ])
    func mccMapping(mcc: Int, expected: SpendingCategory) {
        #expect(SpendingCategory.from(mcc: mcc, amount: -10) == expected)
    }

    @Test func positiveUnknownIsIncome() {
        #expect(SpendingCategory.from(mcc: 1234, amount: 500) == .income)
    }
}

struct ReportCalculatorTests {
    @Test func summarizesOnlySelectedMonth() {
        let calendar = Calendar(identifier: .gregorian)
        let date = { (m: Int, d: Int) in calendar.date(from: DateComponents(year: 2026, month: m, day: d))! }
        let txs = [
            TransactionValue(amount: -100, currencyCode: "UAH", category: .groceries, date: date(11, 3)),
            TransactionValue(amount: -10, currencyCode: "USD", category: .shopping, date: date(11, 15)),
            TransactionValue(amount: 1_000, currencyCode: "UAH", category: .income, date: date(11, 20)),
            TransactionValue(amount: -999, currencyCode: "UAH", category: .groceries, date: date(10, 31)),
            TransactionValue(amount: -5, currencyCode: "XYZ", category: .other, date: date(11, 2)),
        ]
        let summary = ReportCalculator.summarize(
            txs, month: date(11, 10), base: "UAH",
            converter: CurrencyConverter(uahRates: ["USD": 40]), calendar: calendar
        )
        #expect(summary.income == 1_000)
        #expect(summary.expenses == 500)
        #expect(summary.byCategory.first?.category == .shopping)
        #expect(summary.unconvertedCount == 1)
    }
}

struct MonobankDecodingTests {
    @Test func decodesClientInfo() throws {
        let json = """
        {"clientId":"abc","name":"Test User","webHookUrl":"","permissions":"psfj",
         "accounts":[{"id":"acc1","sendId":"x","balance":1500000,"creditLimit":1000000,"type":"black",
                      "currencyCode":980,"cashbackType":"UAH","maskedPan":["537541******1234"],"iban":"UA00"}],
         "jars":[{"id":"jar1","sendId":"j","title":"Vacation","description":"","currencyCode":980,"balance":250000,"goal":1000000}]}
        """
        let info = try JSONDecoder().decode(MonoClientInfo.self, from: Data(json.utf8))
        #expect(info.accounts.count == 1)
        let account = try #require(info.accounts.first)
        #expect(Decimal(minorUnits: account.balance - account.creditLimit) == 5_000)
        #expect(info.jars?.first?.title == "Vacation")
    }

    @Test func midRatePrefersCross() {
        let rate = MonoCurrencyRate(currencyCodeA: 985, currencyCodeB: 980, date: 0, rateBuy: nil, rateSell: nil, rateCross: 10.5)
        #expect(rate.midRate == 10.5)
        let buySell = MonoCurrencyRate(currencyCodeA: 840, currencyCodeB: 980, date: 0, rateBuy: 41, rateSell: 42, rateCross: nil)
        #expect(buySell.midRate == 41.5)
    }
}
