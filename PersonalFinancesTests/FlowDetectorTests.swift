import Foundation
import Testing
@testable import PersonalFinances

struct FlowDetectorTests {
    let calendar = Calendar(identifier: .gregorian)
    let fundId = UUID()

    private func date(day: Int, hour: Int, minute: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }

    private func item(_ id: String, _ account: String, _ group: AccountGroup, _ role: AccountRole,
                      _ amount: Decimal, _ currency: String, _ date: Date, _ text: String = "") -> FlowDetector.Item {
        FlowDetector.Item(id: id, accountId: account, accountGroup: group, accountRole: role, amount: amount,
                          currencyCode: currency, date: date, text: text.lowercased(), flow: .regular, locked: false)
    }

    private var detector: FlowDetector {
        FlowDetector(
            funds: [FlowDetector.Fund(id: fundId, currencyCode: "USD", keywords: ["олена"])],
            converter: CurrencyConverter(uahRates: ["USD": 41.5]),
            calendar: calendar
        )
    }

    /// Sell her USD on the FOP → UAH to Platinum → same UAH to her. Nothing counts as personal spending.
    @Test func girlfriendWithdrawalChain() {
        let items = [
            item("sale", "fop-usd", .fop, .business, -100, "USD", date(day: 15, hour: 10, minute: 0), "Продаж валюти"),
            item("uah-in", "fop-uah", .fop, .business, 4_150, "UAH", date(day: 15, hour: 10, minute: 5), "Продаж валюти"),
            item("uah-out", "fop-uah", .fop, .business, -4_150, "UAH", date(day: 15, hour: 10, minute: 10), "На картку"),
            item("card-in", "platinum", .cards, .personal, 4_150, "UAH", date(day: 15, hour: 10, minute: 10), "З ФОП рахунку"),
            item("to-her", "platinum", .cards, .personal, -4_150, "UAH", date(day: 15, hour: 10, minute: 20), "Олена Б."),
        ]
        let changes = detector.detect(items)

        for id in ["sale", "uah-in", "uah-out", "card-in", "to-her"] {
            #expect(changes[id]?.flow == .heldFund, "\(id) should be held money")
        }
        #expect(changes["to-her"]?.heldFundId == fundId)
        #expect(changes["to-her"]?.fundWithdrawal == 100)
    }

    /// Early-month transfer from the FOP to my personal card is salary.
    @Test func salaryAtStartOfMonth() {
        let items = [
            item("payout", "fop-uah", .fop, .business, -50_000, "UAH", date(day: 2, hour: 9, minute: 0)),
            item("salary", "platinum", .cards, .personal, 50_000, "UAH", date(day: 2, hour: 9, minute: 1)),
        ]
        let changes = detector.detect(items)
        #expect(changes["salary"]?.flow == .salary)
        #expect(changes["payout"]?.flow == .ownerPayout)
    }

    /// The same transfer mid-month is just money moving between my accounts.
    @Test func midMonthTransferIsInternal() {
        let items = [
            item("out", "platinum", .cards, .personal, -1_000, "UAH", date(day: 18, hour: 12, minute: 0)),
            item("in", "white", .cards, .business, 1_000, "UAH", date(day: 18, hour: 12, minute: 0)),
        ]
        let changes = detector.detect(items)
        #expect(changes["out"]?.flow == .internalTransfer)
        #expect(changes["in"]?.flow == .internalTransfer)
    }

    /// Selling USD on the FOP: "Переказ між власними рахунками" (USD) + "З доларового рахунку ФОП" (UAH) a second later.
    @Test func fopCurrencySaleWithoutExchangeWords() {
        let items = [
            item("usd", "fop-usd", .fop, .business, -500, "USD", date(day: 14, hour: 11, minute: 3), "Переказ між власними рахунками"),
            item("uah", "fop-uah", .fop, .business, 20_400, "UAH", date(day: 14, hour: 11, minute: 3), "З доларового рахунку ФОП для переказу на картку"),
        ]
        let changes = detector.detect(items)
        #expect(changes["usd"]?.flow == .currencyExchange)
        #expect(changes["uah"]?.flow == .currencyExchange)
    }

    /// Money from my own account in another bank, and jar top-ups, aren't income or spending.
    @Test func ownMoneyFromOtherBanksAndJars() {
        var d = detector
        d.ownerName = "Шевченко Тарас"
        let items = [
            item("ukrsib", "platinum", .cards, .personal, 210_000, "UAH", date(day: 12, hour: 16, minute: 6),
                 "Від: Шевченко Тарас Григорович — Особисті кошти"),
            item("jar", "platinum", .cards, .personal, -20_000, "UAH", date(day: 5, hour: 14, minute: 51), "Поповнення «На продукти»"),
            item("friend", "platinum", .cards, .personal, 5_000, "UAH", date(day: 12, hour: 15, minute: 43), "Від: Олена Коваленко"),
        ]
        let changes = d.detect(items)
        #expect(changes["ukrsib"]?.flow == .internalTransfer)
        #expect(changes["jar"]?.flow == .internalTransfer)
        #expect(changes["friend"] == nil)
    }

    /// A transfer to her without the matching incoming money is an ordinary transfer, not her money.
    @Test func transferToFundOwnerWithoutFundingIsRegular() {
        let items = [item("gift", "platinum", .cards, .personal, -1_677, "UAH", date(day: 7, hour: 14, minute: 42), "Олена Б.")]
        #expect(detector.detect(items).isEmpty)
    }

    /// Regular shopping is left alone.
    @Test func regularSpendingUntouched() {
        let items = [item("shop", "platinum", .cards, .personal, -845, "UAH", date(day: 3, hour: 18, minute: 0), "Сільпо")]
        #expect(detector.detect(items).isEmpty)
    }

    /// Transactions the user changed by hand are never re-detected.
    @Test func lockedItemsAreSkipped() {
        var a = item("out", "platinum", .cards, .personal, -1_000, "UAH", date(day: 18, hour: 12, minute: 0))
        a.locked = true
        let b = item("in", "white", .cards, .business, 1_000, "UAH", date(day: 18, hour: 12, minute: 0))
        #expect(detector.detect([a, b]).isEmpty)
    }
}

struct NetWorthTests {
    @Test func propertyCountsInWealthButNotInAvailable() {
        let converter = CurrencyConverter(uahRates: ["USD": 40])
        let accounts = [
            Account(name: "Platinum", currencyCode: "UAH", balance: 20_000),
            Account(name: "FOP USD", currencyCode: "USD", balance: 6_000),
        ]
        let held = [HeldFund(ownerName: "Дівчина", currencyCode: "USD", balance: 4_990)]
        let car = [Asset(name: "Авто", kind: .car, value: 15_000, currencyCode: "USD")]

        let total = NetWorthService.total(of: accounts, heldFunds: held, assets: car, in: "UAH", converter: converter)

        // 20 000 + 6 000·40 − 4 990·40 = 60 400 available; car 600 000.
        #expect(total.amount == 60_400)
        #expect(total.assets == 600_000)
        #expect(total.wealth == 660_400)
        #expect(total.missingCurrencies.isEmpty)
    }
}

struct SplitRatioTests {
    @Test(arguments: [(50, "50"), (40, "60"), (60, "40"), (100, "0")])
    func otherShare(myPercent: Int, expected: String) {
        #expect(SplitCalculator.otherShare(total: 100, myPercent: myPercent) == Decimal(string: expected))
    }

    @Test func personalScopeExcludesBusinessAndTransfers() {
        let base = TransactionValue(amount: -100, currencyCode: "UAH", category: .groceries, date: .now)
        var business = base
        business.role = .business
        var held = base
        held.flow = .heldFund
        var salary = base
        salary.amount = 50_000
        salary.flow = .salary
        #expect(StatsScope.personal.includes(base))
        #expect(!StatsScope.personal.includes(business))
        #expect(!StatsScope.personal.includes(held))
        #expect(StatsScope.personal.includes(salary))
        #expect(StatsScope.business.includes(business))
        #expect(!StatsScope.all.includes(salary))
    }
}
