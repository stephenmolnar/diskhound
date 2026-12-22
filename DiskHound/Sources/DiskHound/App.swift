import SwiftUI
import AppKit
import UserNotifications

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        if Demo.on {
            NSApp.setActivationPolicy(.regular)
            Task { @MainActor in Demo.start() }
            return
        }
        Secrets.bootstrap()
        NSApp.setActivationPolicy(.regular)
        UNUserNotificationCenter.current().delegate = self
        Task { @MainActor in
            Notifier.shared.requestLocalPermission()
            Monitor.shared.start()
            APIServer.shared.start()
            AgentAPI.shared.start()
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { APIServer.shared.advertise() }
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { sender.windows.first { $0.canBecomeMain }?.makeKeyAndOrderFront(nil) }
        return true
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }
}

@main
struct DiskHoundApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    init() {
        let a = CommandLine.arguments
        if a.count == 3, a[1] == "--add-apns-key" { exit(Secrets.addAPNsKey(path: a[2])) }
    }

    var body: some Scene {
        WindowGroup("DiskHound") {
            ContentView().defaultAppStorage(Prefs.d)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1380, height: 900)

        MenuBarExtra {
            MenuBarView()
        } label: {
            MenuLabel()
        }
        .menuBarExtraStyle(.window)
    }
}

struct MenuLabel: View {
    let m = Monitor.shared
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: m.scan.running ? "dot.radiowaves.left.and.right" : (m.internalVolume.map { $0.freeFraction < 0.05 } ?? false) ? "externaldrive.badge.exclamationmark" : "internaldrive")
            Text(m.internalVolume.map { Fmt.bytes($0.free) } ?? "—")
        }
    }
}
