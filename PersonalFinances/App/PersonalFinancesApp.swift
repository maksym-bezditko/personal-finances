import SwiftUI
import SwiftData
import UserNotifications
import BackgroundTasks
import GoogleSignIn

@main
struct PersonalFinancesApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var rates = AppServices.shared.rates
    @State private var monobank = AppServices.shared.monobank
    @State private var categorizer = AppServices.shared.categorizer
    @State private var auth = AuthService()
    @State private var friends = FriendsService()
    @State private var router = AppRouter.shared

    var body: some Scene {
        WindowGroup {
            AuthGate()
                .environment(rates)
                .environment(monobank)
                .environment(categorizer)
                .environment(auth)
                .environment(friends)
                .environment(router)
                .onOpenURL { GIDSignIn.sharedInstance.handle($0) }
        }
        .modelContainer(AppServices.shared.container)
    }
}

/// Long-lived services shared by the UI and background refresh.
@MainActor
final class AppServices {
    static let shared = AppServices()

    let container: ModelContainer = {
        do {
            return try ModelContainer(for: Schema(AppSchema.models))
        } catch {
            fatalError("Could not open the database: \(error)")
        }
    }()
    let rates = RatesStore()
    let monobank = MonobankSyncService()
    let categorizer = CategorizationService()

    /// Full refresh: rates → Monobank → pattern detection → AI categories → monthly snapshot.
    func refreshAll(includeMonobank: Bool) async {
        let context = container.mainContext
        let base = UserDefaults.standard.string(forKey: SettingsKey.baseCurrency) ?? CurrencyCodes.uah
        await rates.refreshIfStale()
        // Right after sign-in on a new device: let the cloud data arrive first, so we don't import or
        // categorize everything a second time. `SyncService` calls this again once it's ready.
        guard !SyncService.shared.isWaitingForFirstDownload else { return }
        if includeMonobank && monobank.hasToken {
            let days = UserDefaults.standard.object(forKey: SettingsKey.historyDays) as? Int ?? 31
            await monobank.sync(context: context, historyDays: days)
        }
        FlowService.seedDefaultHeldFundIfNeeded(context: context)
        FlowService.run(context: context, converter: rates.converter)
        await categorizer.run(context: context)
        NetWorthService.recordSnapshot(context: context, converter: rates.converter, base: base)
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    static let refreshTaskId = (Bundle.main.bundleIdentifier ?? "PersonalFinances") + ".refresh"

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        AuthService.configureFirebase()
        UNUserNotificationCenter.current().delegate = self
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.refreshTaskId, using: nil) { task in
            Self.handleRefresh(task as! BGAppRefreshTask)
        }
        return true
    }

    func application(_ app: UIApplication, open url: URL, options: [UIApplication.OpenURLOptionsKey: Any] = [:]) -> Bool {
        GIDSignIn.sharedInstance.handle(url)
    }

    // MARK: Background refresh (Monobank sync + AI categories while the app is closed)

    static func scheduleRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: refreshTaskId)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 4 * 3600)
        try? BGTaskScheduler.shared.submit(request)
    }

    private static func handleRefresh(_ task: BGAppRefreshTask) {
        scheduleRefresh()
        let work = Task { @MainActor in
            await AppServices.shared.refreshAll(includeMonobank: true)
            task.setTaskCompleted(success: true)
        }
        task.expirationHandler = { work.cancel() }
    }

    // MARK: Notifications

    /// Show notifications as banners even while the app is open.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let route = response.notification.request.content.userInfo["route"] as? String
        await MainActor.run { AppRouter.shared.handle(route: route) }
    }
}
