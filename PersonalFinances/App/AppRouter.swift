import Foundation
import Observation

/// Navigation state shared between notification taps and the UI.
@MainActor
@Observable
final class AppRouter {
    static let shared = AppRouter()

    enum Tab: Hashable {
        case overview, spending, split, reminders, reports
    }

    enum Sheet: String, Identifiable {
        case review, updateBalances, friends
        var id: String { rawValue }
    }

    var tab: Tab = .overview
    var sheet: Sheet?

    func handle(route: String?) {
        switch route.flatMap(NotificationScheduler.Route.init(rawValue:)) {
        case .review:
            tab = .spending
            sheet = .review
        case .updateBalances:
            tab = .overview
            sheet = .updateBalances
        case .report:
            tab = .reports
        case .friends:
            tab = .split
            sheet = .friends
        case nil:
            break
        }
    }
}
