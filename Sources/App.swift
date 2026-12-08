import Combine
import SwiftUI
import UserNotifications

/// One model and API server for the whole app (main window, menu bar, HTTP API).
enum Shared {
    static let model = PSUModel()
    static let settings = AppSettings()
    static let ui = UIState()
    static let updater = Updater()
    static let webhooks = Webhooks()
    static let menuState = MenuState(model)
    /// The live readings as the main window sees them: paused while it can't be seen. Held here,
    /// not by a view, so only the views that show readings follow it.
    static let mainReadings = WindowReadings(model.live)
    /// The main window's charts. Their markers and ranges are kept beside the saved history.
    static let mainChart: ChartScene = {
        let file = Prefs.saveHistory ? PSUModel.historyDirectory.appendingPathComponent("notes.json") : nil
        let scene = ChartScene(store: model.store, ticks: mainReadings.ticks,
                               marks: ChartMarks(store: model.store, file: file, dropsOld: true))
        scene.announce = { model.note($0) }
        scene.complain = { model.message = $0 }
        model.onHistoryCleared = { [weak scene] in scene?.marks.removeAll() }
        // Demo mode swaps the readings on the charts; the marks go with them. (This comes
        // before the swap itself.)
        demoWatch = model.$demo.dropFirst().removeDuplicates().sink { [weak scene] in scene?.marks.setDemo($0) }
        return scene
    }()
    private static var demoWatch: AnyCancellable?

    /// SwiftUI's openWindow, captured from a view (the AppDelegate has no environment).
    static var openWindow: OpenWindowAction? {
        didSet { Recordings.openWaiting() }
    }

    static func openMainWindow() {
        openWindow?(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
    static let api: APIServer = {
        let api = APIServer(model: model)
        api.start()
        return api
    }()
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationWillTerminate(_ notification: Notification) {
        Shared.model.flushHistory()
        Shared.mainChart.marks.flush()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        // The app follows the macOS appearance. KA3005P_APPEARANCE=light|dark forces one (screenshots).
        if let a = ProcessInfo.processInfo.environment["KA3005P_APPEARANCE"] {
            NSApp.appearance = NSAppearance(named: a == "dark" ? .darkAqua : .aqua)
        }
        Shared.settings.applyAll()
        // Right-clicking the menu bar item switches the output off at once (left-click opens
        // the panel). MenuBarExtra has no right-click hook, so watch for right-clicks that land
        // in our status item's window.
        NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .rightMouseUp]) { event in
            guard let w = event.window, w.className.contains("StatusBarWindow") else { return event }
            if event.type == .rightMouseDown, Shared.model.connected {
                Shared.model.setOutput(false, soft: false)
            }
            return nil  // swallow both halves so nothing else opens
        }
        Shared.updater.checkOnLaunch()
        _ = Shared.api
    }

    // A log or a recording opened from Finder, dropped on the Dock icon, or picked from the
    // Dock menu's recent items.
    func application(_ application: NSApplication, open urls: [URL]) {
        Recordings.open(urls.filter(\.isFileURL))
    }

    // Keep running in the menu bar when the window is closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // Opening the app again (Finder, Spotlight, the Dock) with no window open shows the main
    // window. Needed in menu-bar-only mode: macOS may hide the menu bar item when space is short.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { Shared.openMainWindow() }
        return true
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let off = NSMenuItem(title: "Turn Output Off Immediately", action: #selector(outputOffNow), keyEquivalent: "")
        off.target = self
        off.isEnabled = Shared.model.connected
        menu.addItem(off)
        return menu
    }

    @objc private func outputOffNow() { Shared.model.setOutput(false, soft: false) }

    // Show banners even while the app is in front.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}

/// What the menus show. The model publishes every reading (~6 a second); a menu that observed
/// it directly was rebuilt each time, which made an open submenu flicker. This only publishes
/// when something the menus display has changed.
final class MenuState: ObservableObject {
    struct Snapshot: Equatable {
        var connected = false, outputOn = false, chargeActive = false
        var ovp = false, ocp = false, softStart = false, softEnd = false
        var logging = false
        var hasReadings = false
        var demo = false, demoLoad = DemoLoad.board
    }

    @Published private(set) var snapshot = Snapshot()
    private var watch: AnyCancellable?

    init(_ m: PSUModel) {
        snapshot = Self.take(m)
        // objectWillChange fires before the change; read the model on the next turn of the run loop.
        watch = m.objectWillChange.receive(on: RunLoop.main).sink { [weak self, weak m] _ in
            guard let self, let m else { return }
            let now = Self.take(m)
            if now != self.snapshot { self.snapshot = now }
        }
    }

    private static func take(_ m: PSUModel) -> Snapshot {
        Snapshot(connected: m.connected, outputOn: m.outputOn,
                 chargeActive: m.chargeActive, ovp: m.ovp, ocp: m.ocp, softStart: m.softStart, softEnd: m.softEnd,
                 logging: m.logging, hasReadings: m.hasReadings,
                 demo: m.demo, demoLoad: m.demoLoad)
    }
}

/// The Supply menu. Switching the output *off* has a shortcut (⌘., the macOS "cancel" key).
/// Switching it on has none, so no slip of the finger can power what's connected.
struct SupplyMenu: View {
    @ObservedObject var menu: MenuState
    private var m: PSUModel { Shared.model }
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(m.outputOn ? "Turn Output Off" : "Turn Output On") { m.setOutput(!m.outputOn) }
            .disabled(!m.connected)
        Button("Turn Output Off Immediately") { m.setOutput(false, soft: false) }  // skips any soft end
            .keyboardShortcut(".", modifiers: .command)
            .disabled(!m.connected)
        Divider()
        Button("Set Voltage…") { focus(.volts) }
            .disabled(!m.connected || m.chargeActive)
        Button("Set Current…") { focus(.amps) }
            .disabled(!m.connected || m.chargeActive)
        Divider()
        // Not a submenu: SwiftUI doesn't disable items inside a submenu in the menu bar, and an
        // unavailable command has to look unavailable.
        ForEach(1...5, id: \.self) { n in
            Button("Recall M\(n)") { m.recall(n) }
                .keyboardShortcut(KeyEquivalent(Character("\(n)")), modifiers: .command)
                .disabled(!m.connected || m.outputOn || m.chargeActive)
        }
        Divider()
        Toggle("Over-Voltage Protection (OVP)", isOn: Binding(get: { m.ovp }, set: { m.setProtection(ovp: $0) }))
            .disabled(!m.connected)
        Toggle("Over-Current Protection (OCP)", isOn: Binding(get: { m.ocp }, set: { m.setProtection(ocp: $0) }))
            .disabled(!m.connected)
        Toggle("Soft Start", isOn: Binding(get: { m.softStart }, set: { m.softStart = $0 }))
        Toggle("Soft End", isOn: Binding(get: { m.softEnd }, set: { m.softEnd = $0 }))
        Divider()
        // A simulated supply, for trying the app without one. Not offered while a real supply
        // is connected.
        Toggle("Demo Mode", isOn: Binding(get: { m.demo }, set: { m.setDemo($0) }))
            .disabled(m.connected && !m.demo)
        if menu.snapshot.demo {
            Picker("Simulated Load", selection: Binding(get: { m.demoLoad }, set: { m.setDemoLoad($0) })) {
                ForEach(DemoLoad.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.inline)
        }
    }

    private func focus(_ field: SetpointField) {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
        m.focusRequest = field
    }
}

/// KA3005P › Check for Updates…, or Update to x.y.z… once the daily check has found one.
struct UpdateMenuItem: View {
    @ObservedObject var updater: Updater

    var body: some View {
        if let r = updater.available {
            Button("Update to \(r.version)…") { updater.offerAvailable() }
        } else {
            Button("Check for Updates…") { updater.check(userInitiated: true) }
        }
    }
}

/// File menu: recordings, logging and clearing the history. Saving and exporting act on the
/// charts of the window in front: the main window's history, or a recording.
struct FileMenu: View {
    @ObservedObject var menu: MenuState
    @FocusedValue(\.chartScene) private var focused
    private var m: PSUModel { Shared.model }
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let scene = focused ?? Shared.mainChart
        let empty = scene.recorded ? scene.store.isEmpty : !menu.snapshot.hasReadings
        Button("Save Recording…") { Recordings.save(scene) }
            .keyboardShortcut("s", modifiers: .command)
            .disabled(empty)
        ExportItem(scene: scene, state: scene.marks.state)
            .disabled(empty)
        Divider()
        Button(m.logging ? "Stop Logging" : "Start Logging") { m.logging ? m.stopLogging() : m.startLogging() }
            .keyboardShortcut("l", modifiers: [.command, .option])
        Button("Show Logs in Finder") {
            try? FileManager.default.createDirectory(at: PSUModel.logDirectory, withIntermediateDirectories: true)
            NSWorkspace.shared.open(PSUModel.logDirectory)
        }
        Divider()
        Button("Clear History…") {
            // Asked for in the main window, over the charts.
            openWindow(id: "main")
            Shared.mainChart.prefs.confirmClear = true
        }
        .disabled(!menu.snapshot.hasReadings)
    }
}

/// File › Open… and Open Recent.
struct OpenMenu: View {
    @ObservedObject var recents: RecentRecordings

    var body: some View {
        Button("Open…") { Recordings.choose() }
            .keyboardShortcut("o", modifiers: .command)
        Menu("Open Recent") {
            ForEach(recents.urls, id: \.self) { url in
                Button(url.lastPathComponent) { Recordings.open([url]) }
            }
            if !recents.urls.isEmpty { Divider() }
            Button("Clear Menu") { recents.clear() }
                .disabled(recents.urls.isEmpty)
        }
    }
}

/// Export Selection…, or Export Visible Range… while nothing is selected.
private struct ExportItem: View {
    let scene: ChartScene
    @ObservedObject var state: MeasureState

    var body: some View {
        Button(state.hasSelection ? "Export Selection…" : "Export Visible Range…") { Recordings.exportStretch(scene) }
            .keyboardShortcut("e", modifiers: [.command, .shift])
    }
}

/// View menu: the two side panes, the tools, and the charts.
struct ViewMenu: View {
    @ObservedObject var menu: MenuState
    @ObservedObject var ui: UIState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(ui.showControls ? "Hide Controls" : "Show Controls") {
            openWindow(id: "main")
            ui.showControls.toggle()
        }
        .keyboardShortcut("s", modifiers: [.command, .control])  // the Mac's Show Sidebar shortcut
        Button(ui.showInspector ? "Hide Tool Panel" : "Show Tool Panel") {
            openWindow(id: "main")
            ui.showInspector.toggle()
        }
        .keyboardShortcut("i", modifiers: [.command, .option])   // the Mac's Show Inspector shortcut
        Divider()
        ForEach(Array(Tool.allCases.enumerated()), id: \.offset) { i, tool in
            Button(tool.title) {
                openWindow(id: "main")
                ui.show(tool)
            }
            .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: [.command, .option])
        }
        Divider()
        ChartMenu(prefs: Shared.mainChart.prefs)
        Divider()
    }
}

/// How the charts look. (Moving through them and measuring are in the Timeline menu.)
struct ChartMenu: View {
    @ObservedObject var prefs: ChartPrefs
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Toggle("Show Power Chart", isOn: $prefs.showPower)
        ForEach(ChartQuantity.allCases) { q in
            Picker("\(q.title) Scale", selection: Binding(get: { prefs.scale(q).mode }, set: { mode in
                guard mode == .fixed else { return prefs.setMode(mode, for: q) }
                // The range is asked for in the main window.
                openWindow(id: "main")
                prefs.editingScale = q
            })) {
                Text("From Zero").tag(YScale.Mode.fromZero)
                Text("Fit to Data").tag(YScale.Mode.fitData)
                Text("Fixed Range…").tag(YScale.Mode.fixed)
            }
        }
    }
}

/// The Timeline menu: moving through the charts and measuring on them, so everything the
/// pointer can do on a chart is also in the menu bar. (The arrow keys and End do the scrolling
/// while the charts have the focus; as menu shortcuts they would be taken from text fields.)
struct TimelineMenu: View {
    /// The charts of the window in front; the main window's when another kind of window is.
    @FocusedValue(\.chartScene) private var focused

    var body: some View {
        let scene = focused ?? Shared.mainChart
        TimelineItems(scene: scene, view: scene.view, state: scene.marks.state, menu: Shared.menuState)
    }
}

private struct TimelineItems: View {
    let scene: ChartScene
    @ObservedObject var view: ChartViewState
    @ObservedObject var state: MeasureState
    @ObservedObject var menu: MenuState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let empty = scene.recorded ? scene.store.isEmpty : !menu.snapshot.hasReadings
        Button("Go Live") { scene.goLive() }
            .disabled(view.live || scene.recorded)
        Button("Scroll Back") { scene.pan(by: -scene.view.span / 4) }
            .disabled(empty)
        Button("Scroll Forward") { scene.pan(by: scene.view.span / 4) }
            .disabled(view.live || empty)
        Divider()
        Button("Zoom In") { scene.zoomStep(in: true) }
            .keyboardShortcut("+", modifiers: .command)
        Button("Zoom Out") { scene.zoomStep(in: false) }
            .keyboardShortcut("-", modifiers: .command)
        Button("Zoom to Fit") { scene.fit() }
        Button("Zoom to Selection") { scene.zoomToSelection() }
            .disabled(!state.hasSelection)
        Divider()
        Button("Jump to Selection") { scene.jumpToSelection() }
            .keyboardShortcut("j", modifiers: .command)  // the Mac's "scroll to the selection"
            .disabled(!state.hasSelection)
        Button("Jump to Time…") {
            // Asked for in the window the charts are in.
            if !scene.recorded { openWindow(id: "main") }
            scene.prefs.askJump = true
        }
        .keyboardShortcut("j", modifiers: [.command, .shift])
        .disabled(empty)
        Divider()
        Toggle("Measure by Dragging", isOn: $state.dragSelects)
        Button("Measure Visible Range") { scene.selectVisible() }
            .disabled(empty)
        Button("Save Selection as Range") {
            scene.marks.saveSelection()
            if !scene.recorded { Shared.ui.show(.measure) }
        }
        .disabled(!state.hasSelection)
        Button("Clear Selection") { scene.marks.select(nil) }
            .disabled(!state.hasSelection)
        Divider()
        Button("Add Marker") { scene.addMarker() }
            .keyboardShortcut("m", modifiers: [.command, .shift])
            .disabled(empty)
        Toggle("Place Marker by Clicking", isOn: $state.placingMarker)
            .disabled(empty)
    }
}

/// Edit menu: the charts' two kinds of copy. (Edit › Copy does the same while the charts have
/// the focus; these work from anywhere.)
struct CopyMenu: View {
    @FocusedValue(\.chartScene) private var focused

    var body: some View {
        let scene = focused ?? Shared.mainChart
        CopyItems(scene: scene, state: scene.marks.state, menu: Shared.menuState)
    }
}

private struct CopyItems: View {
    let scene: ChartScene
    @ObservedObject var state: MeasureState
    @ObservedObject var menu: MenuState

    var body: some View {
        Divider()
        Button("Copy Measurement") { ChartCopy.measurement(scene) }
            .disabled(!state.measured)
        Button("Copy Charts as Image") { ChartCopy.image(scene) }
            .disabled(scene.recorded ? scene.store.isEmpty : !menu.snapshot.hasReadings)
    }
}

/// Help menu: help, the safety notice and the tour.
struct HelpMenu: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("KA3005P Help") { openWindow(id: "manual") }
            .keyboardShortcut("?", modifiers: .command)
        Divider()
        Button("Safety Notice") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
            Shared.ui.showNotice = true
        }
        Button("Take the Tour") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
            Shared.ui.startTour()
        }
        Divider()
        Button("KA3005P on GitHub") { NSWorkspace.shared.open(URL(string: "https://github.com/\(Updater.repo)")!) }
    }
}

@main
struct KA3005PApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ObservedObject private var settings = Shared.settings

    var body: some Scene {
        Window("KA3005P", id: "main") {
            ContentView(m: Shared.model, ui: Shared.ui, settings: Shared.settings)
        }
        .defaultSize(width: 1280, height: 760)
        .windowToolbarStyle(.unified)
        .commands {
            CommandMenu("Supply") { SupplyMenu(menu: Shared.menuState) }
            CommandMenu("Timeline") { TimelineMenu() }
            CommandGroup(after: .pasteboard) { CopyMenu() }
            CommandGroup(before: .toolbar) { ViewMenu(menu: Shared.menuState, ui: Shared.ui) }
            // Where New would be: the app has one supply to show, and opens files instead.
            CommandGroup(replacing: .newItem) {
                OpenMenu(recents: Recordings.recents)
                Divider()
                FileMenu(menu: Shared.menuState)
            }
            // Below Settings…, not in About's group: About stands alone. (after: .appSettings
            // put it above Settings….)
            CommandGroup(before: .systemServices) {
                UpdateMenuItem(updater: Shared.updater)
                Divider()
            }
            CommandGroup(replacing: .help) { HelpMenu() }
        }

        // A recording, or a log, in a window of its own.
        WindowGroup("Recording", id: "recording", for: URL.self) { $url in
            if let url {
                RecordingWindow(url: url)
            } else {
                ContentUnavailableView("No Recording", systemImage: "doc", description: Text("Choose File › Open… to open a recording or a log."))
            }
        }
        .defaultSize(width: 1000, height: 760)
        .windowToolbarStyle(.unified)

        Window("KA3005P Help", id: "manual") {
            ManualView()
        }
        .defaultSize(width: 820, height: 560)

        Settings {
            SettingsView(s: Shared.settings, updater: Shared.updater)
        }

        // MenuBarExtra writes isInserted back even when it hasn't changed, and every write to a
        // @Published property re-runs this body, which loops forever: only pass real changes on.
        MenuBarExtra(isInserted: Binding(get: { settings.showMenuBarItem },
                                         set: { if $0 != settings.showMenuBarItem { settings.showMenuBarItem = $0 } })) {
            MenuPanel(m: Shared.model, updater: Shared.updater)
        } label: {
            MenuLabel(m: Shared.model, s: Shared.settings, live: Shared.model.live)
        }
        .menuBarExtraStyle(.window)
    }
}
