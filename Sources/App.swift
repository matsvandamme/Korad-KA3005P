import SwiftUI
import UserNotifications

/// One model and API server for the whole app (main window, menu bar, HTTP API).
enum Shared {
    static let model = PSUModel()
    static let api: APIServer = {
        let api = APIServer(model: model)
        api.start()
        return api
    }()
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        _ = Shared.api
    }

    // Keep running in the menu bar when the window is closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // Show banners even while the app is in front.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}

@main
struct KA3005PApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("KA3005P", id: "main") {
            ContentView(m: Shared.model)
        }
        .defaultSize(width: 1040, height: 700)

        MenuBarExtra {
            MenuPanel(m: Shared.model)
        } label: {
            MenuLabel(m: Shared.model)
        }
        .menuBarExtraStyle(.window)
    }
}
