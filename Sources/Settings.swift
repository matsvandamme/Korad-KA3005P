// App preferences (menu bar, startup, global hotkey, updates) and the Settings window.

import Carbon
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
    private let d = UserDefaults.standard

    @Published var menuLabel: MenuLabelMode { didSet { d.set(menuLabel.rawValue, forKey: "menuLabel") } }
    @Published var showMenuBarItem: Bool { didSet { d.set(showMenuBarItem, forKey: "showMenuBarItem") } }
    /// No Dock icon: the app lives in the menu bar. Needs the menu bar item, or it would be unreachable.
    @Published var menuBarOnly: Bool {
        didSet {
            d.set(menuBarOnly, forKey: "menuBarOnly")
            applyActivationPolicy()
        }
    }
    @Published var hotKeyOn: Bool {
        didSet {
            d.set(hotKeyOn, forKey: "hotKey")
            applyHotKey()
        }
    }
    @Published var checkForUpdates: Bool { didSet { d.set(checkForUpdates, forKey: "checkForUpdates") } }
    @Published var welcomeShown: Bool { didSet { d.set(welcomeShown, forKey: "welcomeShown") } }
    /// The safety notice has been acknowledged (shown before anything else until it is).
    @Published var noticeAccepted: Bool { didSet { d.set(noticeAccepted, forKey: "safetyNoticeAccepted") } }
    @Published var loginItemStatus = ""

    private var hotKey: GlobalHotKey?

    init() {
        menuLabel = d.string(forKey: "menuLabel").flatMap(MenuLabelMode.init(rawValue:)) ?? .voltsAmps
        showMenuBarItem = d.object(forKey: "showMenuBarItem") as? Bool ?? true
        menuBarOnly = d.bool(forKey: "menuBarOnly")
        hotKeyOn = d.object(forKey: "hotKey") as? Bool ?? true
        checkForUpdates = d.object(forKey: "checkForUpdates") as? Bool ?? true
        welcomeShown = d.bool(forKey: "welcomeShown")
        noticeAccepted = d.bool(forKey: "safetyNoticeAccepted")
        refreshLoginItem()
    }

    /// Called once the app has launched (didSet doesn't run for the values set in init).
    func applyAll() {
        applyActivationPolicy()
        applyHotKey()
    }

    func applyActivationPolicy() {
        NSApp.setActivationPolicy(menuBarOnly && showMenuBarItem ? .accessory : .regular)
    }

    // MARK: Global hotkey

    static let hotKeyDescription = "⌃⌥⌘."

    private func applyHotKey() {
        if hotKeyOn, hotKey == nil {
            // ⌃⌥⌘. — works while another app is in front; no Accessibility permission needed.
            hotKey = GlobalHotKey(keyCode: UInt32(kVK_ANSI_Period), modifiers: UInt32(controlKey | optionKey | cmdKey)) {
                let m = Shared.model
                guard m.connected else { return }
                m.setOutput(false, soft: false)
            }
        } else if !hotKeyOn {
            hotKey = nil
        }
    }

    // MARK: Launch at login

    var launchAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            loginItemStatus = "Couldn't change it: \(error.localizedDescription)"
            objectWillChange.send()
            return
        }
        refreshLoginItem()
    }

    func refreshLoginItem() {
        switch SMAppService.mainApp.status {
        case .requiresApproval: loginItemStatus = "Waiting for your approval in System Settings › General › Login Items."
        case .notFound: loginItemStatus = ""
        default: loginItemStatus = ""
        }
        objectWillChange.send()
    }
}

/// A system-wide keyboard shortcut (Carbon hotkey: no Accessibility permission needed).
final class GlobalHotKey {
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void

    init?(keyCode: UInt32, modifiers: UInt32, action: @escaping () -> Void) {
        self.action = action
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, _, user in
            guard let user else { return noErr }
            let hk = Unmanaged<GlobalHotKey>.fromOpaque(user).takeUnretainedValue()
            DispatchQueue.main.async { hk.action() }
            return noErr
        }, 1, &type, me, &handler)
        let id = EventHotKeyID(signature: OSType(0x4B41_4F46), id: 1)  // "KAOF"
        let registered = RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &ref)
        guard installed == noErr, registered == noErr else { return nil }
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
    }
}

// MARK: - Settings window

struct SettingsView: View {
    @ObservedObject var m: PSUModel
    @ObservedObject var s: AppSettings
    @ObservedObject var updater: Updater
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Appearance", selection: $m.appearance) {
                    ForEach(Appearance.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            }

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
                Text("A ⚠︎ appears in the menu bar while the supply is current-limiting or after a cut-off. Charging and sequences show their progress there. Menu bar only needs the menu bar item: it's how you open the window.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Launch at login", isOn: Binding(get: { s.launchAtLogin }, set: { s.setLaunchAtLogin($0) }))
                if !s.loginItemStatus.isEmpty {
                    Text(s.loginItemStatus).font(.caption).foregroundStyle(.orange)
                }
                Toggle("Output off from any app with \(AppSettings.hotKeyDescription)", isOn: $s.hotKeyOn)
            } header: {
                Text("Startup and shortcuts")
            } footer: {
                Text("\(AppSettings.hotKeyDescription) switches the output off at once, even while another app is in front.")
                    .font(.caption).foregroundStyle(.secondary)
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

            Section("Help") {
                HStack {
                    Button("Open Help") { openWindow(id: "manual") }
                    Button("Take the Tour") {
                        openWindow(id: "main")
                        NSApp.activate(ignoringOtherApps: true)
                        Shared.ui.startTour()
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
        .tint(Brand.blue)
    }
}
