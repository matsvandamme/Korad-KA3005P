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
        Shared.model.appearance.apply()  // didSet doesn't run for the value set in init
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

/// The Supply menu. Switching the output *off* gets the easy shortcut (⌘., the macOS
/// "cancel" key); switching it on needs ⌘⇧O so it can't happen by a stray keypress.
struct SupplyMenu: View {
    @ObservedObject var m: PSUModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(m.outputOn ? "Turn Output Off" : "Turn Output On") { m.setOutput(!m.outputOn) }
            .keyboardShortcut("o", modifiers: [.command, .shift])
            .disabled(!m.connected)
        Button("Output Off") { m.setOutput(false, soft: false) }  // at once, skipping any soft end
            .keyboardShortcut(".", modifiers: .command)
            .disabled(!m.connected)
        Divider()
        Button("Edit Voltage") { focus(.volts) }
            .keyboardShortcut("e", modifiers: .command)
            .disabled(!m.connected || m.chargeActive)
        Button("Edit Current") { focus(.amps) }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            .disabled(!m.connected || m.chargeActive)
        Divider()
        ForEach(1...5, id: \.self) { n in
            Button("Recall M\(n)") { m.recall(n) }
                .keyboardShortcut(KeyEquivalent(Character("\(n)")), modifiers: .command)
                .disabled(!m.connected || m.outputOn || m.chargeActive)
        }
        Divider()
        Button(m.beepOn ? "Turn Beeper Off" : "Turn Beeper On") { m.setBeep(!m.beepOn) }
            .disabled(!m.connected)
    }

    private func focus(_ field: SetpointField) {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
        m.focusRequest = field
    }
}

/// View › Appearance: Automatic / Light / Dark.
struct AppearanceMenu: View {
    @ObservedObject var m: PSUModel

    var body: some View {
        Picker("Appearance", selection: $m.appearance) {
            ForEach(Appearance.allCases) { Text($0.label).tag($0) }
        }
        Divider()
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
        .commands {
            CommandMenu("Supply") { SupplyMenu(m: Shared.model) }
            CommandGroup(before: .toolbar) { AppearanceMenu(m: Shared.model) }
        }

        MenuBarExtra {
            MenuPanel(m: Shared.model)
        } label: {
            MenuLabel(m: Shared.model)
        }
        .menuBarExtraStyle(.window)
    }
}
