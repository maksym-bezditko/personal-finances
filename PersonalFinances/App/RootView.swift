import SwiftUI
import SwiftData

/// Shows sign-in until the user is signed in (or chose to continue without an account).
struct AuthGate: View {
    @Environment(AuthService.self) private var auth
    @AppStorage("auth.offline") private var offline = false

    var body: some View {
        Group {
            if auth.profile != nil || offline {
                RootView()
            } else {
                AuthView()
            }
        }
        .onAppear { auth.start() }
    }
}

struct RootView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @Environment(AuthService.self) private var auth
    @Environment(FriendsService.self) private var friends
    @Environment(AppRouter.self) private var router
    @AppStorage(SettingsKey.balanceReminder) private var balanceReminder = true
    @AppStorage(SettingsKey.monthlyReportReminder) private var monthlyReport = false

    var body: some View {
        @Bindable var router = router
        TabView(selection: $router.tab) {
            OverviewView()
                .tabItem { Label("Огляд", systemImage: "house") }
                .tag(AppRouter.Tab.overview)
            TransactionsView()
                .tabItem { Label("Витрати", systemImage: "list.bullet.rectangle") }
                .tag(AppRouter.Tab.spending)
            SplitsView()
                .tabItem { Label("Розділити", systemImage: "person.2") }
                .badge(friends.badgeCount)
                .tag(AppRouter.Tab.split)
            RemindersView()
                .tabItem { Label("Нагадування", systemImage: "bell") }
                .tag(AppRouter.Tab.reminders)
            ReportsView()
                .tabItem { Label("Звіти", systemImage: "chart.pie") }
                .tag(AppRouter.Tab.reports)
        }
        .sheet(item: $router.sheet) { sheet in
            switch sheet {
            case .review: ReviewCategoriesView()
            case .updateBalances: UpdateBalancesView()
            case .friends: FriendsView()
            }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            guard phase == .active else {
                if phase == .background { AppDelegate.scheduleRefresh() }
                return
            }
            Task {
                await NotificationScheduler.setBalanceUpdateReminder(enabled: balanceReminder)
                await NotificationScheduler.setMonthlyReport(enabled: monthlyReport)
                await AppServices.shared.refreshAll(includeMonobank: false)
            }
        }
        .onChange(of: auth.profile, initial: true) { _, profile in
            if let profile {
                friends.start(profile: profile, context: context)
                SyncService.shared.start(uid: profile.uid, context: context)
            } else {
                friends.stop()
                SyncService.shared.stop()
            }
        }
    }
}
