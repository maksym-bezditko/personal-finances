import Foundation
import SwiftData

enum AccountSource: String, Codable {
    case manual, monobank
}

/// What the money on an account is for. Drives personal vs business statistics.
enum AccountRole: String, Codable, CaseIterable, Identifiable {
    case personal, business, savings
    var id: String { rawValue }
    var title: String {
        switch self {
        case .personal: "Особисті"
        case .business: "Бізнес"
        case .savings: "Заощадження"
        }
    }
}

/// Top-level section an account is shown in.
enum AccountGroup: String, CaseIterable, Identifiable {
    case cards, fop, jars, other
    var id: String { rawValue }
    var title: String {
        switch self {
        case .cards: "Картки"
        case .fop: "Рахунки ФОП"
        case .jars: "Банки"
        case .other: "Інші рахунки"
        }
    }
}

@Model
final class Account {
    var name: String
    var currencyCode: String
    /// Own funds (for Monobank credit cards the credit limit is already subtracted).
    var balance: Decimal
    var sourceRaw: String
    /// Monobank account / jar id.
    var externalId: String?
    var isJar: Bool
    /// Monobank account type: black, white, platinum, iron, fop, yellow, …
    var monoType: String? = nil
    var roleRaw: String = AccountRole.personal.rawValue
    /// Whether the Monobank statement for this account should be imported.
    var syncTransactions: Bool
    var lastSyncedAt: Date?
    var isArchived: Bool
    var createdAt: Date
    /// Cloud id for manual accounts (Monobank ones use their external id). Assigned by `SyncService`.
    var syncId: String = ""

    @Relationship(deleteRule: .cascade, inverse: \TransactionRecord.account)
    var transactions: [TransactionRecord] = []

    init(
        name: String,
        currencyCode: String,
        balance: Decimal,
        source: AccountSource = .manual,
        externalId: String? = nil,
        isJar: Bool = false,
        monoType: String? = nil,
        role: AccountRole = .personal,
        syncTransactions: Bool = false
    ) {
        self.name = name
        self.currencyCode = currencyCode
        self.balance = balance
        self.sourceRaw = source.rawValue
        self.externalId = externalId
        self.isJar = isJar
        self.monoType = monoType
        self.roleRaw = role.rawValue
        self.syncTransactions = syncTransactions
        self.isArchived = false
        self.createdAt = .now
    }

    var source: AccountSource {
        get { AccountSource(rawValue: sourceRaw) ?? .manual }
        set { sourceRaw = newValue.rawValue }
    }

    var role: AccountRole {
        get { AccountRole(rawValue: roleRaw) ?? .personal }
        set { roleRaw = newValue.rawValue }
    }

    var group: AccountGroup {
        if isJar { return .jars }
        if monoType == "fop" { return .fop }
        if source == .monobank { return .cards }
        return .other
    }

    var symbol: String {
        switch group {
        case .jars: "takeoutbag.and.cup.and.straw"
        case .fop: "briefcase"
        case .cards: "creditcard"
        case .other: "wallet.pass"
        }
    }

    /// Default role for a Monobank account type: platinum = personal spending, white/FOP = business.
    static func defaultRole(forMonoType type: String) -> AccountRole {
        switch type {
        case "white", "fop": .business
        default: .personal
        }
    }
}

/// How a transaction should be treated in statistics.
enum TransactionFlow: String, Codable, CaseIterable, Identifiable {
    /// Normal income or spending.
    case regular
    /// Money moved between my own accounts.
    case internalTransfer
    /// Currency sold/bought between my own accounts.
    case currencyExchange
    /// Someone else's money I'm holding (e.g. withdrawals for my girlfriend).
    case heldFund
    /// Salary I pay myself from the FOP (counts as personal income).
    case salary
    /// FOP side of the salary payout (not a business expense).
    case ownerPayout

    var id: String { rawValue }

    var title: String {
        switch self {
        case .regular: "Звичайна"
        case .internalTransfer: "Між моїми рахунками"
        case .currencyExchange: "Обмін валюти"
        case .heldFund: "Чужі гроші"
        case .salary: "Зарплата собі"
        case .ownerPayout: "Виплата зарплати з ФОП"
        }
    }

    var symbol: String {
        switch self {
        case .regular: "circle"
        case .internalTransfer: "arrow.left.arrow.right"
        case .currencyExchange: "dollarsign.arrow.circlepath"
        case .heldFund: "person.crop.circle.badge.clock"
        case .salary: "banknote"
        case .ownerPayout: "briefcase"
        }
    }

    /// Whether this flow is part of income/spending statistics at all.
    var countsInStats: Bool {
        switch self {
        case .regular, .salary: true
        default: false
        }
    }
}

/// Where a transaction's category came from.
enum CategoryStatus: String, Codable {
    /// Guessed from MCC, waiting for AI.
    case mcc
    /// AI was confident.
    case ai
    /// AI wasn't sure; waiting for the user.
    case needsReview
    /// Matched a rule learned from the user's earlier choice.
    case rule
    /// Set by the user.
    case user
}

/// Named `TransactionRecord` to avoid clashing with SwiftUI's `Transaction`.
@Model
final class TransactionRecord {
    /// Negative = money out, positive = money in. In `currencyCode`.
    var amount: Decimal
    var currencyCode: String
    var date: Date
    var note: String
    var categoryRaw: String
    var mcc: Int?
    /// Monobank statement item id, used for de-duplication.
    var externalId: String?
    /// Counterparty name for transfers (from Monobank).
    var counterName: String? = nil
    var flowRaw: String = TransactionFlow.regular.rawValue
    /// True once the user picked the flow by hand, so auto-detection leaves it alone.
    var flowLocked: Bool = false
    /// Defaults to `.mcc` so transactions imported by older versions get AI-categorized too.
    var categoryStatusRaw: String = CategoryStatus.mcc.rawValue
    /// AI's question when it wasn't sure about the category.
    var aiQuestion: String? = nil
    /// Comma-separated category raw values the AI considered.
    var aiAlternativesRaw: String = ""
    var heldFundId: UUID? = nil
    /// Cloud id for manual transactions (Monobank ones use their external id). Assigned by `SyncService`.
    var syncId: String = ""
    var account: Account?

    init(
        amount: Decimal,
        currencyCode: String,
        date: Date = .now,
        note: String = "",
        category: SpendingCategory,
        mcc: Int? = nil,
        externalId: String? = nil,
        counterName: String? = nil,
        categoryStatus: CategoryStatus = .user,
        account: Account? = nil
    ) {
        self.amount = amount
        self.currencyCode = currencyCode
        self.date = date
        self.note = note
        self.categoryRaw = category.rawValue
        self.mcc = mcc
        self.externalId = externalId
        self.counterName = counterName
        self.categoryStatusRaw = categoryStatus.rawValue
        self.account = account
    }

    var category: SpendingCategory {
        get { SpendingCategory(rawValue: categoryRaw) ?? .other }
        set { categoryRaw = newValue.rawValue }
    }

    var flow: TransactionFlow {
        get { TransactionFlow(rawValue: flowRaw) ?? .regular }
        set { flowRaw = newValue.rawValue }
    }

    var categoryStatus: CategoryStatus {
        get { CategoryStatus(rawValue: categoryStatusRaw) ?? .user }
        set { categoryStatusRaw = newValue.rawValue }
    }

    var aiAlternatives: [SpendingCategory] {
        aiAlternativesRaw.split(separator: ",").compactMap { SpendingCategory(rawValue: String($0)) }
    }

    var isImported: Bool { externalId != nil }

    var title: String { note.isEmpty ? category.title : note }

    /// Stable key used for notifications and merchant rules.
    var key: String { externalId ?? String(describing: persistentModelID.hashValue) }

    var value: TransactionValue {
        TransactionValue(amount: amount, currencyCode: currencyCode, category: category, date: date,
                         flow: flow, role: account?.role ?? .personal)
    }
}

@Model
final class BillSplit {
    var title: String
    var total: Decimal
    var currencyCode: String
    var date: Date
    var paidByMe: Bool
    /// Who paid when it wasn't me.
    var payerName: String
    /// Firestore id when shared with a friend who uses the app.
    var remoteId: String? = nil
    var friendUid: String? = nil
    /// pending / accepted / rejected / settled, mirrored from Firestore.
    var remoteStatus: String? = nil
    /// Cloud id for bills not shared through Firestore splits. Assigned by `SyncService`.
    var syncId: String = ""

    @Relationship(deleteRule: .cascade, inverse: \SplitShare.bill)
    var shares: [SplitShare] = []

    init(title: String, total: Decimal, currencyCode: String, date: Date = .now, paidByMe: Bool = true, payerName: String = "") {
        self.title = title
        self.total = total
        self.currencyCode = currencyCode
        self.date = date
        self.paidByMe = paidByMe
        self.payerName = payerName
    }

    var sortedShares: [SplitShare] {
        shares.sorted { ($0.isMe ? 0 : 1, $0.personName) < ($1.isMe ? 0 : 1, $1.personName) }
    }

    var isRejected: Bool { remoteStatus == "rejected" }

    /// How much others still owe me for this bill.
    var owedToMe: Decimal {
        guard paidByMe, !isRejected else { return 0 }
        return shares.filter { !$0.isMe && !$0.isSettled }.reduce(0) { $0 + $1.amount }
    }

    /// How much I still owe the payer.
    var iOwe: Decimal {
        guard !paidByMe, !isRejected else { return 0 }
        return shares.filter { $0.isMe && !$0.isSettled }.reduce(0) { $0 + $1.amount }
    }

    var isSettled: Bool { owedToMe == 0 && iOwe == 0 }
}

@Model
final class SplitShare {
    var personName: String
    var amount: Decimal
    var isMe: Bool
    var isSettled: Bool
    var bill: BillSplit?

    init(personName: String, amount: Decimal, isMe: Bool = false, isSettled: Bool = false) {
        self.personName = personName
        self.amount = amount
        self.isMe = isMe
        self.isSettled = isSettled
    }
}

enum ReminderRepeat: String, CaseIterable, Codable, Identifiable {
    case none, weekly, monthly, yearly
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: "Ніколи"
        case .weekly: "Щотижня"
        case .monthly: "Щомісяця"
        case .yearly: "Щороку"
        }
    }
}

@Model
final class PaymentReminder {
    var title: String
    var amount: Decimal?
    var currencyCode: String
    var dueDate: Date
    var repeatRaw: String
    var isEnabled: Bool
    var notificationId: String

    init(title: String, amount: Decimal? = nil, currencyCode: String = CurrencyCodes.uah, dueDate: Date, repeats: ReminderRepeat = .monthly) {
        self.title = title
        self.amount = amount
        self.currencyCode = currencyCode
        self.dueDate = dueDate
        self.repeatRaw = repeats.rawValue
        self.isEnabled = true
        self.notificationId = UUID().uuidString
    }

    var repeats: ReminderRepeat {
        get { ReminderRepeat(rawValue: repeatRaw) ?? .none }
        set { repeatRaw = newValue.rawValue }
    }

    /// Next occurrence after the current due date, or nil for one-off reminders.
    func nextDueDate(calendar: Calendar = .current) -> Date? {
        switch repeats {
        case .none: nil
        case .weekly: calendar.date(byAdding: .weekOfYear, value: 1, to: dueDate)
        case .monthly: calendar.date(byAdding: .month, value: 1, to: dueDate)
        case .yearly: calendar.date(byAdding: .year, value: 1, to: dueDate)
        }
    }
}

/// Total money across all accounts, captured once per month (latest value wins).
@Model
final class BalanceSnapshot {
    /// Money available now: all accounts minus money held for others.
    var total: Decimal
    /// Value of property (car, flat, …) at the time of the snapshot.
    var assets: Decimal = 0
    var month: Date
    var baseCurrency: String
    var takenAt: Date

    init(month: Date, total: Decimal, assets: Decimal = 0, baseCurrency: String) {
        self.month = month
        self.total = total
        self.assets = assets
        self.baseCurrency = baseCurrency
        self.takenAt = .now
    }

    /// Everything I own: money + property.
    var wealth: Decimal { total + assets }
}

enum AssetKind: String, CaseIterable, Identifiable, Codable {
    case car, realEstate, electronics, jewelry, investments, other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .car: "Авто"
        case .realEstate: "Нерухомість"
        case .electronics: "Техніка"
        case .jewelry: "Прикраси й годинники"
        case .investments: "Інвестиції"
        case .other: "Інше"
        }
    }

    var symbol: String {
        switch self {
        case .car: "car.fill"
        case .realEstate: "house.fill"
        case .electronics: "laptopcomputer"
        case .jewelry: "sparkles"
        case .investments: "chart.line.uptrend.xyaxis"
        case .other: "shippingbox.fill"
        }
    }
}

/// Something valuable I own that isn't money on an account: a car, a flat, a laptop.
/// Counts towards "everything I own", but not towards money available right now.
@Model
final class Asset {
    var id: UUID
    var name: String
    var kindRaw: String
    /// Current estimated value (what I'd get if I sold it).
    var value: Decimal
    var currencyCode: String
    var purchasePrice: Decimal?
    var note: String
    var valueUpdatedAt: Date
    var createdAt: Date

    init(name: String, kind: AssetKind, value: Decimal, currencyCode: String,
         purchasePrice: Decimal? = nil, note: String = "") {
        self.id = UUID()
        self.name = name
        self.kindRaw = kind.rawValue
        self.value = value
        self.currencyCode = currencyCode
        self.purchasePrice = purchasePrice
        self.note = note
        self.valueUpdatedAt = .now
        self.createdAt = .now
    }

    var kind: AssetKind {
        get { AssetKind(rawValue: kindRaw) ?? .other }
        set { kindRaw = newValue.rawValue }
    }
}

/// Money that sits on my account but belongs to someone else (e.g. girlfriend's USD on the FOP).
@Model
final class HeldFund {
    var id: UUID
    var ownerName: String
    /// Comma-separated names/words that identify transfers to this person in bank statements.
    var recipientKeywords: String
    var currencyCode: String
    var balance: Decimal
    /// Monobank account the money is kept on.
    var accountExternalId: String?
    var createdAt: Date

    @Relationship(deleteRule: .cascade, inverse: \HeldFundEntry.fund)
    var entries: [HeldFundEntry] = []

    init(ownerName: String, recipientKeywords: String = "", currencyCode: String, balance: Decimal, accountExternalId: String? = nil) {
        self.id = UUID()
        self.ownerName = ownerName
        self.recipientKeywords = recipientKeywords
        self.currencyCode = currencyCode
        self.balance = balance
        self.accountExternalId = accountExternalId
        self.createdAt = .now
    }

    var keywords: [String] {
        recipientKeywords.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty }
    }
}

@Model
final class HeldFundEntry {
    /// Positive = deposit, negative = withdrawal. In the fund's currency.
    var amount: Decimal
    var date: Date
    var note: String
    /// Statement item that triggered an automatic withdrawal (for de-duplication).
    var transactionExternalId: String?
    var fund: HeldFund?

    init(amount: Decimal, date: Date = .now, note: String, transactionExternalId: String? = nil) {
        self.amount = amount
        self.date = date
        self.note = note
        self.transactionExternalId = transactionExternalId
    }
}

/// "Always put this merchant in this category", learned from the user's corrections.
@Model
final class MerchantRule {
    var merchantKey: String
    var categoryRaw: String
    var createdAt: Date

    init(merchantKey: String, category: SpendingCategory) {
        self.merchantKey = merchantKey
        self.categoryRaw = category.rawValue
        self.createdAt = .now
    }

    var category: SpendingCategory { SpendingCategory(rawValue: categoryRaw) ?? .other }

    /// Normalizes a statement description so "SILPO #123" and "Silpo #87" match.
    static func key(for description: String) -> String {
        description.lowercased()
            .components(separatedBy: CharacterSet.letters.inverted)
            .filter { $0.count > 1 }
            .prefix(3)
            .joined(separator: " ")
    }
}

enum AppSchema {
    static let models: [any PersistentModel.Type] = [
        Account.self, TransactionRecord.self, BillSplit.self, SplitShare.self,
        PaymentReminder.self, BalanceSnapshot.self, HeldFund.self, HeldFundEntry.self, MerchantRule.self,
        Asset.self,
    ]
}
