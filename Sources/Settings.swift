// App preferences (menu bar, startup, updates) and the Settings window.

import ServiceManagement
import SwiftUI

/// What the menu bar item shows while the output is on.
enum MenuLabelMode: String, CaseIterable, Identifiable {
    case voltsAmps, watts, volts, icon

    var id: String { rawValue }
    var label: String {
        switch self {
        case .voltsAmps: return "Volts and amps"
        case .watts: return "Watts"
        case .volts: return "Volts"
        case .icon: return "Icon only"
        }
    }
}

final class AppSettings: ObservableObject {
    private let d = Prefs.store

    @Published var menuLabel: MenuLabelMode { didSet { d.set(menuLabel.rawValue, forKey: "menuLabel") } }
    @Published var showMenuBarItem: Bool { didSet { d.set(showMenuBarItem, forKey: "showMenuBarItem") } }
    /// No Dock icon: the app lives in the menu bar. Needs the menu bar item, or it would be unreachable.
    @Published var menuBarOnly: Bool {
        didSet {
            d.set(menuBarOnly, forKey: "menuBarOnly")
            applyActivationPolicy()
        }
    }
    @Published var checkForUpdates: Bool { didSet { d.set(checkForUpdates, forKey: "checkForUpdates") } }
    @Published var welcomeShown: Bool { didSet { d.set(welcomeShown, forKey: "welcomeShown") } }
    /// The safety notice has been acknowledged (shown before anything else until it is).
    @Published var noticeAccepted: Bool { didSet { d.set(noticeAccepted, forKey: "safetyNoticeAccepted") } }
    @Published var loginItemStatus = ""

    init() {
        menuLabel = d.string(forKey: "menuLabel").flatMap(MenuLabelMode.init(rawValue:)) ?? .voltsAmps
        showMenuBarItem = d.object(forKey: "showMenuBarItem") as? Bool ?? true
        menuBarOnly = d.bool(forKey: "menuBarOnly")
        checkForUpdates = d.object(forKey: "checkForUpdates") as? Bool ?? true
        welcomeShown = d.bool(forKey: "welcomeShown")
        noticeAccepted = d.bool(forKey: "safetyNoticeAccepted")
        refreshLoginItem()
    }

    /// Called once the app has launched (didSet doesn't run for the values set in init).
    func applyAll() {
        applyActivationPolicy()
    }

    func applyActivationPolicy() {
        NSApp.setActivationPolicy(menuBarOnly && showMenuBarItem ? .accessory : .regular)
    }

    // MARK: Launch at login

    /// Cached: asking the system for the status on every redraw of Settings is a round trip
    /// to a system service each time.
    @Published private(set) var launchAtLogin = false

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            loginItemStatus = "Couldn't change it: \(error.localizedDescription)"
            return
        }
        refreshLoginItem()
    }

    func refreshLoginItem() {
        let status = SMAppService.mainApp.status
        launchAtLogin = status == .enabled
        loginItemStatus = status == .requiresApproval ? "Waiting for your approval in System Settings › General › Login Items." : ""
    }
}

// MARK: - Settings window

struct SettingsView: View {
    @ObservedObject var s: AppSettings
    @ObservedObject var updater: Updater
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let _ = Redraws.count("SettingsView")
        Form {
            Section {
                Toggle("Show in the menu bar", isOn: Binding(get: { s.showMenuBarItem }, set: { on in
                    s.showMenuBarItem = on
                    if !on { s.menuBarOnly = false }  // otherwise nothing would be left to open the app from
                }))
                Picker("While the output is on, show", selection: $s.menuLabel) {
                    ForEach(MenuLabelMode.allCases) { Text($0.label).tag($0) }
                }
                .disabled(!s.showMenuBarItem)
                Toggle("Menu bar only (no Dock icon)", isOn: $s.menuBarOnly)
                    .disabled(!s.showMenuBarItem)
            } header: {
                Text("Menu bar")
            } footer: {
                Text("A ⚠︎ appears in the menu bar while the supply is current-limiting (except during a charge) or after a cut-off. Charging and sequences show their progress there. Menu bar only needs the menu bar item: it's how you open the window.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Launch at login", isOn: Binding(get: { s.launchAtLogin }, set: { s.setLaunchAtLogin($0) }))
                if !s.loginItemStatus.isEmpty {
                    Text(s.loginItemStatus).font(.caption).foregroundStyle(.orange)
                }
            } header: {
                Text("Startup")
            }

            Section {
                Toggle("Check for updates automatically", isOn: $s.checkForUpdates)
                HStack {
                    Button("Check Now") { updater.check(userInitiated: true) }
                        .disabled(updater.busy)
                    if updater.busy { ProgressView().controlSize(.small) }
                    Spacer()
                    Text(updater.statusLine).font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("Updates")
            } footer: {
                Text("Checks the GitHub releases of matsvandamme/Korad-KA3005P at most once a day. Updates are installed only with your OK and never while the output is on. The app isn't signed by Apple, so an update is checked for its bundle ID and version only.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            WebhookSettings(w: Shared.webhooks)
        }
        .formStyle(.grouped)
        // The window is sized to fit everything, so there's nothing to scroll: without this a
        // grouped Form still shows a scroll bar when one is set to always show (with a mouse).
        .scrollDisabled(true)
        .scrollIndicators(.never)
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
        .tint(Brand.accent)
        // The login item can be changed in System Settings while this window is closed.
        .onAppear { s.refreshLoginItem() }
    }
}
