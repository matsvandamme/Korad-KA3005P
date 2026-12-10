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

    // The quick voltage and current buttons: yours to choose.
    static let defaultQuickVolts = [1.8, 3.3, 5.0, 9.0, 12.0, 24.0, 30.0]
    static let defaultQuickAmps = [0.05, 0.1, 0.5, 1.0, 2.0, 5.0]
    /// As many as fit the control panel in one row.
    static let maxQuickVolts = 7
    static let maxQuickAmps = 6
    @Published var quickVolts: [Double] { didSet { d.set(quickVolts, forKey: "quickVolts") } }
    @Published var quickAmps: [Double] { didSet { d.set(quickAmps, forKey: "quickAmps") } }

    init() {
        quickVolts = (d.array(forKey: "quickVolts") as? [Double]).flatMap { $0.isEmpty ? nil : $0 } ?? Self.defaultQuickVolts
        quickAmps = (d.array(forKey: "quickAmps") as? [Double]).flatMap { $0.isEmpty ? nil : $0 } ?? Self.defaultQuickAmps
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

/// Settings, one pane per subject, as the standard Mac settings window has them.
struct SettingsView: View {
    @ObservedObject var s: AppSettings
    @ObservedObject var updater: Updater

    var body: some View {
        TabView {
            GeneralPane(s: s).tabItem { Label("General", systemImage: "gearshape") }
            MenuBarPane(s: s).tabItem { Label("Menu Bar", systemImage: "menubar.rectangle") }
            NotificationsPane(m: Shared.model).tabItem { Label("Notifications", systemImage: "bell") }
            IntegrationsPane(m: Shared.model).tabItem { Label("Integrations", systemImage: "puzzlepiece.extension") }
            UpdatesPane(s: s, updater: updater).tabItem { Label("Updates", systemImage: "arrow.down.circle") }
        }
        .frame(width: 560)
        .tint(Brand.accent)
        // The login item can be changed in System Settings while this window is closed.
        .onAppear { s.refreshLoginItem() }
    }
}

private extension View {
    /// A pane sized to its content, so the window is as tall as it needs to be and no more.
    func settingsPane() -> some View {
        formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct GeneralPane: View {
    @ObservedObject var s: AppSettings
    @ObservedObject private var look = Look.shared

    var body: some View {
        Form {
            if Look.available {
                Section {
                    Toggle("Glass look", isOn: $look.preferred)
                } header: {
                    Text("Appearance")
                } footer: {
                    Text("Liquid Glass on the buttons, the readouts and the labels over the charts. Off: the look of version 3.2.")
                        .font(.caption).foregroundStyle(.secondary)
                }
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
                QuickValuesField(title: "Voltages", unit: "V", values: $s.quickVolts, limit: KA3005P.maxVolts,
                                 most: AppSettings.maxQuickVolts, decimals: 2)
                QuickValuesField(title: "Currents", unit: "A", values: $s.quickAmps, limit: KA3005P.maxAmps,
                                 most: AppSettings.maxQuickAmps, decimals: 3)
                HStack {
                    Spacer()
                    Button("Use the Defaults") {
                        s.quickVolts = AppSettings.defaultQuickVolts
                        s.quickAmps = AppSettings.defaultQuickAmps
                    }
                    .disabled(s.quickVolts == AppSettings.defaultQuickVolts && s.quickAmps == AppSettings.defaultQuickAmps)
                }
            } header: {
                Text("Quick buttons")
            } footer: {
                Text("The values of the quick voltage and current buttons, separated by spaces. Press Return to apply. Up to \(AppSettings.maxQuickVolts) voltages (at most \(Fmt.field(KA3005P.maxVolts, maxDecimals: 0)) V) and \(AppSettings.maxQuickAmps) currents (at most \(Fmt.field(KA3005P.maxAmps, maxDecimals: 0)) A). A button above your soft limit is shown but disabled.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .settingsPane()
    }
}

/// What's being typed into a quick-values field; nil while it shows the values in effect.
private final class QuickValuesDraft: ObservableObject {
    @Published var text: String?
}

/// A list of quick values, typed as numbers separated by spaces. Applied on Return; red while
/// it can't be read.
private struct QuickValuesField: View {
    let title: String
    let unit: String
    let values: Binding<[Double]>
    let limit: Double
    let most: Int
    let decimals: Int
    @StateObject private var draft = QuickValuesDraft()

    var body: some View {
        let shown = values.wrappedValue.map { Fmt.field($0, maxDecimals: decimals) }.joined(separator: "  ")
        let parsed = draft.text.flatMap { Fmt.values($0, limit: limit, most: most) }
        LabeledContent(title) {
            HStack(spacing: 4) {
                TextField("", text: Binding(get: { draft.text ?? shown }, set: { draft.text = $0 }))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 250)
                    .foregroundStyle(draft.text != nil && parsed == nil ? Color.red : Color.primary)
                    .accessibilityLabel("Quick \(title.lowercased()), in \(unit == "V" ? "volts" : "amps")")
                    .onSubmit {
                        if let parsed { values.wrappedValue = parsed }
                        if parsed != nil || draft.text == nil { draft.text = nil }
                    }
                    .onExitCommand { draft.text = nil }
                Text(unit).foregroundStyle(.secondary)
            }
        }
    }
}

private struct MenuBarPane: View {
    @ObservedObject var s: AppSettings

    var body: some View {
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
            } footer: {
                Text("A ⚠︎ appears in the menu bar while the supply is current-limiting (except during a charge) or after a cut-off. Charging and sequences show their progress there. Right-click the menu bar item to switch the output off at once. Menu bar only needs the menu bar item: it's how you open the window.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .settingsPane()
    }
}

private struct NotificationsPane: View {
    @ObservedObject var m: PSUModel

    var body: some View {
        Form {
            Section {
                Toggle("Show a notification", isOn: $m.notificationsOn)
            } header: {
                Text("On this Mac")
            } footer: {
                Text("For cut-offs, current limiting (CC), the output switching off unexpectedly, the end of a sequence or charge, and a lost USB connection. macOS asks for permission the first time; you can change it in System Settings › Notifications.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            WebhookSettings(w: Shared.webhooks)
        }
        .settingsPane()
    }
}

private struct IntegrationsPane: View {
    @ObservedObject var m: PSUModel

    var body: some View {
        Form {
            Section {
                MCPSetupView()
            } header: {
                Text("AI assistants (MCP)")
            } footer: {
                Text("Restart the assistant after adding it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Address") {
                    Text(m.apiStatus).font(.callout.monospaced()).textSelection(.enabled)
                }
                Text("""
                GET  /status               readings, setpoints, output, totals
                GET  /history?seconds=60   recent samples
                GET  /stats?seconds=60     min, max, mean, mAh, Wh
                POST /set             {"volts": 5, "amps": 0.5}
                POST /output          {"on": true}
                POST /protection      {"ovp": true, "ocp": false}
                POST /recall          {"slot": 1}
                POST /save            {"slot": 1}
                GET  /memories             M1–M5 as last read
                POST /memories/read   (output off)
                POST /memory          {"slot": 5, "volts": 5, "amps": 0.5}
                POST /sequence/run    {"steps": [{"volts": 5, "amps": 0.5, "seconds": 10}]}
                POST /sequence/stop   {"output_off": true}
                POST /charge/start    {"chemistry": "li-ion", "cells": 1, "amps": 0.5}
                POST /charge/stop
                """)
                .font(.caption.monospaced())
                .textSelection(.enabled)
            } header: {
                Text("Local API")
            } footer: {
                Text("Only reachable from this Mac. POSTs need Content-Type: application/json; browser requests are refused. Soft limits apply. The README lists every option. The command-line tool ka3005p.py uses this API while the app is running.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .settingsPane()
    }
}

private struct UpdatesPane: View {
    @ObservedObject var s: AppSettings
    @ObservedObject var updater: Updater

    var body: some View {
        Form {
            Section {
                Toggle("Check for updates automatically", isOn: $s.checkForUpdates)
                HStack {
                    Button("Check Now") { updater.check(userInitiated: true) }
                        .disabled(updater.busy)
                    if updater.busy { ProgressView().controlSize(.small) }
                    Spacer()
                    Text(updater.statusLine).font(.caption).foregroundStyle(.secondary)
                }
            } footer: {
                Text("Checks the GitHub releases of matsvandamme/Korad-KA3005P at most once a day. Updates are installed only with your OK and never while the output is on. The app isn't signed by Apple, so an update is checked for its bundle ID and version only.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .settingsPane()
    }
}
