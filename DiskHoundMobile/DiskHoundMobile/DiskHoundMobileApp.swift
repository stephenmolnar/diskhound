import SwiftUI
import UserNotifications
import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        Secrets.bootstrap()
        UNUserNotificationCenter.current().delegate = self
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { ok, _ in
            if ok { DispatchQueue.main.async { application.registerForRemoteNotifications() } }
        }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let t = deviceToken.map { String(format: "%02x", $0) }.joined()
        UserDefaults.standard.set(t, forKey: "pushToken")
        Task { @MainActor in
            Client.shared.pushToken = t
            await Client.shared.registerPush()
        }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        NSLog("[DiskHoundMobile] push registration failed: \(error)")
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let type = response.notification.request.content.userInfo["type"] as? String ?? ""
        Task { @MainActor in AppRouter.shared.tab = type == "daily" ? 2 : ["balloon", "milestone", "newfile"].contains(type) ? 1 : type == "test" ? 0 : 3 }
        completionHandler()
    }
}

@MainActor
@Observable
final class AppRouter {
    static let shared = AppRouter()
    var tab = 0
}

@main
struct DiskHoundMobileApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .preferredColorScheme(.dark)
                .onChange(of: phase) { _, p in
                    if p == .active {
                        Client.shared.startDiscovery()
                        Client.shared.startPolling()
                        UNUserNotificationCenter.current().setBadgeCount(0)
                    } else if p == .background {
                        Client.shared.stopPolling()
                    }
                }
        }
    }
}
