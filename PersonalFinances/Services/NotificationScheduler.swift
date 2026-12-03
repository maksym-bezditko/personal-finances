import Foundation
import UserNotifications

/// Local notifications for payment reminders and the monthly report.
enum NotificationScheduler {
    static let monthlyReportId = "monthly-report"
    static let balanceUpdateId = "balance-update"

    /// Keys in `userInfo` used to route taps.
    enum Route: String {
        case review, updateBalances, report, friends
    }

    @discardableResult
    static func requestAuthorization() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: return true
        case .denied: return false
        default: return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        }
    }

    struct ReminderInfo: Sendable {
        var id: String
        var title: String
        var body: String
        var date: Date
        var repeats: ReminderRepeat
        var enabled: Bool
    }

    @MainActor
    static func info(for reminder: PaymentReminder) -> ReminderInfo {
        let amount = reminder.amount.map { " — \($0.money(reminder.currencyCode))" } ?? ""
        return ReminderInfo(
            id: reminder.notificationId,
            title: "Час платити",
            body: reminder.title + amount,
            date: reminder.dueDate,
            repeats: reminder.repeats,
            enabled: reminder.isEnabled
        )
    }

    static func schedule(_ info: ReminderInfo) async {
        cancel(id: info.id)
        guard info.enabled, await requestAuthorization() else { return }

        let calendar = Calendar.current
        let components: DateComponents
        switch info.repeats {
        case .none:
            guard info.date > .now else { return }
            components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: info.date)
        case .weekly:
            components = calendar.dateComponents([.weekday, .hour, .minute], from: info.date)
        case .monthly:
            components = calendar.dateComponents([.day, .hour, .minute], from: info.date)
        case .yearly:
            components = calendar.dateComponents([.month, .day, .hour, .minute], from: info.date)
        }

        let content = UNMutableNotificationContent()
        content.title = info.title
        content.body = info.body
        content.sound = .default
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: info.repeats != .none)
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: info.id, content: content, trigger: trigger))
    }

    static func cancel(id: String) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
    }

    /// Fires on the 1st of every month at 10:00.
    static func setMonthlyReport(enabled: Bool) async {
        cancel(id: monthlyReportId)
        guard enabled, await requestAuthorization() else { return }
        let content = UNMutableNotificationContent()
        content.title = "Звіт за місяць готовий"
        content.body = "Подивіться, скільки у вас грошей на всіх рахунках і куди пішли гроші минулого місяця."
        content.sound = .default
        content.userInfo = ["route": Route.report.rawValue]
        var components = DateComponents()
        components.day = 1
        components.hour = 10
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: true)
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: monthlyReportId, content: content, trigger: trigger))
    }

    /// Fires on the 10th of every month at 10:00: time to update balances across all banks.
    static func setBalanceUpdateReminder(enabled: Bool) async {
        cancel(id: balanceUpdateId)
        guard enabled, await requestAuthorization() else { return }
        let content = UNMutableNotificationContent()
        content.title = "Оновіть баланси"
        content.body = "Сьогодні 10-те: синхронізуйте Monobank і оновіть суми на інших банківських рахунках та готівку."
        content.sound = .default
        content.userInfo = ["route": Route.updateBalances.rawValue]
        var components = DateComponents()
        components.day = 10
        components.hour = 10
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: true)
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: balanceUpdateId, content: content, trigger: trigger))
    }

    struct CategoryQuestion: Sendable {
        var id: String
        var merchant: String
        var amount: String
        var question: String
    }

    /// Delivered immediately. Each transaction gets its own identifier so they pile up (grouped) in Notification Center.
    static func postCategoryQuestion(_ question: CategoryQuestion) async {
        guard await requestAuthorization() else { return }
        let content = UNMutableNotificationContent()
        content.title = "Яка категорія? \(question.merchant) · \(question.amount)"
        content.body = question.question
        content.threadIdentifier = "category-review"
        content.sound = .default
        content.userInfo = ["route": Route.review.rawValue, "transaction": question.id]
        let request = UNNotificationRequest(identifier: "category-\(question.id)", content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }

    /// Friend requests and shared splits (shown while the app is running / in the background).
    static func postSocial(id: String, title: String, body: String) async {
        guard await requestAuthorization() else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.threadIdentifier = "friends"
        content.sound = .default
        content.userInfo = ["route": Route.friends.rawValue]
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }
}
