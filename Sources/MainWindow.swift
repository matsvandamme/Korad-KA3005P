// The main window: the controls on the left, the charts in the middle, one tool at a time in
// a panel on the right, and a toolbar for what you reach for most. Either side can be hidden;
// the charts are always there.

import SwiftUI

/// What the panel on the right can show.
enum Tool: String, CaseIterable, Identifiable {
    case measure, sequence, charger, memories, safety

    var id: String { rawValue }

    var title: String {
        switch self {
        case .measure: return "Measure"
        case .sequence: return "Sequence"
        case .charger: return "Charger"
        case .memories: return "Memories"
        case .safety: return "Safety"
        }
    }
}

struct ContentView: View {
    @ObservedObject var m: PSUModel
    @ObservedObject var ui: UIState
    @ObservedObject var settings: AppSettings
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.undoManager) private var undoManager
    /// The live readings for this window; they pause while the window can't be seen. Not
    /// observed here: this view passes them on to the few views that show readings.
    private let readings = Shared.mainReadings

    static let controlsWidth: CGFloat = 370

    var body: some View {
        let _ = Redraws.count("ContentView")
        HStack(spacing: 0) {
            if ui.showControls {
                VStack(alignment: .leading, spacing: 0) {
                    ScrollView { ControlPanel(m: m, readings: readings).padding(16) }
                    VMATLockup(height: 14)
                        .opacity(0.6)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .accessibilityHidden(true)
                }
                .frame(width: Self.controlsWidth)
                .background(Brand.canvas)
                Divider()
            }
            ChartPane(m: m, scene: Shared.mainChart, prefs: Shared.mainChart.prefs)
                .frame(minWidth: 460)
        }
        .frame(minHeight: 640)
        .inspector(isPresented: $ui.showInspector) {
            ToolPanel(m: m, ui: ui, readings: readings)
                .inspectorColumnWidth(min: 360, ideal: 400, max: 560)
        }
        .toolbar { MainToolbar(m: m, ui: ui, scene: Shared.mainChart) }
        .modifier(NoTitleInToolbar())
        .background(WindowReader { Shared.mainReadings.attach($0) })
        .overlayPreferenceValue(TourAnchors.self) { anchors in
            TourOverlay(m: m, ui: ui, anchors: anchors)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: ui.tourStep)
        .onAppear {
            Shared.openWindow = openWindow
            m.undoManager = undoManager
            Shared.mainChart.marks.undoManager = undoManager
            // KA3005P_TOUR_STEP=n opens the tour at step n (screenshots, testing).
            if let n = ProcessInfo.processInfo.environment["KA3005P_TOUR_STEP"].flatMap(Int.init) {
                ui.go(n)
            } else if settings.noticeAccepted, !settings.welcomeShown, ui.tourStep == nil {
                ui.startTour()
            }
        }
        .focusedSceneValue(\.chartScene, Shared.mainChart)
        .onChange(of: undoManager) { _, new in
            m.undoManager = new
            Shared.mainChart.marks.undoManager = new
        }
        // The safety notice comes first; the tour follows once it's accepted.
        .sheet(isPresented: Binding(get: { !settings.noticeAccepted || ui.showNotice },
                                    set: { if !$0 { ui.showNotice = false } })) {
            SafetyNoticeView(s: settings) {
                ui.showNotice = false
                if !settings.welcomeShown, ui.tourStep == nil { ui.startTour() }
            }
            .interactiveDismissDisabled(!settings.noticeAccepted)
        }
        .tint(Brand.accent)
    }
}

// MARK: - Toolbar

/// The toolbar says what's connected; the app's name beside that adds nothing. (The window
/// keeps its title for the Window menu and Mission Control. Before macOS 15 it stays visible.)
private struct NoTitleInToolbar: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.toolbar(removing: .title)
        } else {
            content
        }
    }
}

struct MainToolbar: ToolbarContent {
    let m: PSUModel
    let ui: UIState
    let scene: ChartScene

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) { ControlsToggle(ui: ui) }
        ToolbarItem(placement: .navigation) { ConnectionStatus(m: m) }
        ToolbarItemGroup(placement: .principal) {
            RangePicker(scene: scene, view: scene.view) { [ui] in ui.chartWindow = $0 }
            LiveButtons(scene: scene, view: scene.view)
            MainMeasureButtons(scene: scene, menu: Shared.menuState)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            LoggingItem(m: m)
            OutputToolbarButton(m: m)
            ToolPanelToggle(ui: ui)
        }
    }
}

private struct ControlsToggle: View {
    @ObservedObject var ui: UIState

    var body: some View {
        Button { ui.showControls.toggle() } label: { Label("Controls", systemImage: "sidebar.leading") }
            .help(ui.showControls ? "Hide the controls" : "Show the controls")
    }
}

private struct ToolPanelToggle: View {
    @ObservedObject var ui: UIState

    var body: some View {
        Button { ui.showInspector.toggle() } label: { Label("Tools", systemImage: "sidebar.trailing") }
            .help(ui.showInspector ? "Hide the tool panel" : "Show the tool panel: Measure, Sequence, Charger, Memories, Safety")
    }
}

/// Whether the supply is connected, and demo mode's controls.
struct ConnectionStatus: View {
    @ObservedObject var m: PSUModel

    var body: some View {
        let _ = Redraws.count("ConnectionStatus")
        HStack(spacing: 8) {
            Circle()
                .fill(m.connected ? Color.green : (m.connecting ? Color.orange : Color.secondary))
                .frame(width: 9, height: 9)
                .accessibilityHidden(true)
            Text(m.idn ?? (m.connecting ? "Connecting…" : (m.supplyFound ? "Not connected" : "Looking for the supply…")))
                .font(.callout.weight(.medium))
                .lineLimit(1)
            if m.demo {
                Menu {
                    Picker("Simulated Load", selection: Binding(get: { m.demoLoad }, set: { m.setDemoLoad($0) })) {
                        ForEach(DemoLoad.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.inline)
                    Divider()
                    Button(m.supplyFound ? "Connect to the Supply" : "Exit Demo Mode") { m.setDemo(false) }
                } label: {
                    Label("Demo", systemImage: "theatermasks")
                        .labelStyle(.titleAndIcon)
                        .font(.caption.weight(.semibold))
                }
                .menuStyle(.button)
                .fixedSize()
                .help("A simulated supply: nothing real is being controlled. Click to choose what it's connected to, or to leave demo mode.")
                .accessibilityLabel("Demo mode, simulated supply")
            } else if !m.connected, !m.connecting, !m.supplyFound {
                Button("Try Demo Mode") { m.setDemo(true) }
                    .help("Try the app with a simulated supply")
            }
        }
        .padding(.horizontal, 6)
        // Connecting is automatic; this only says where, or what went wrong.
        .help(tip)
        .accessibilityElement(children: .contain)
    }

    private var tip: String {
        if m.demo { return "Simulated supply" }
        if !m.connected, let error = m.error { return error }
        guard m.supplyFound else { return "Connect the supply over USB and switch it on" }
        let port = m.selectedPort.replacingOccurrences(of: "/dev/cu.", with: "")
        return [m.portDevices[m.selectedPort]?.name, port].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Go Live and Zoom to Fit, beside the range presets.
private struct LiveButtons: View {
    let scene: ChartScene
    @ObservedObject var view: ChartViewState

    var body: some View {
        Button { scene.goLive() } label: { Label("Go Live", systemImage: "forward.end.fill") }
            .disabled(view.live)
            .help(view.live ? "The charts are following the newest readings" : "Follow the newest readings again (End, or double-click a chart)")
        Button { scene.fit() } label: { Label("Zoom to Fit", systemImage: "arrow.left.and.right") }
            .help("Show everything recorded so far")
    }
}

/// The Measure tool and Add Marker, available once there are readings.
private struct MainMeasureButtons: View {
    let scene: ChartScene
    @ObservedObject var menu: MenuState

    var body: some View {
        MeasureButtons(state: scene.marks.state, enabled: menu.snapshot.hasReadings)
    }
}

/// The Measure tool and Add Marker.
struct MeasureButtons: View {
    @ObservedObject var state: MeasureState
    let enabled: Bool

    var body: some View {
        Toggle(isOn: $state.dragSelects) { Label("Measure", systemImage: "ruler") }
            .help(state.dragSelects ? "Dragging on a chart selects a stretch to measure. Click to go back to dragging through time."
                                    : "Measure: drag on a chart to select a stretch, instead of moving through time (or hold Shift and drag)")
        Toggle(isOn: $state.placingMarker) { Label("Add Marker", systemImage: "flag") }
            .disabled(!enabled)
            .help(state.placingMarker ? "Click a chart to put the marker there. Click here again, or press Esc, for no marker."
                                      : "Add a marker: click here, then click a chart at the moment to mark")
    }
}

/// Shown while a log is being written; click to stop.
private struct LoggingItem: View {
    @ObservedObject var m: PSUModel

    var body: some View {
        if m.logging {
            Button { m.stopLogging() } label: {
                Label("Logging", systemImage: "record.circle").labelStyle(.titleAndIcon).foregroundStyle(.red)
            }
            .help("Logging to \(m.logURL?.lastPathComponent ?? "a file"). Click to stop.")
        }
    }
}

/// The output switch, always within reach, also with the controls hidden.
private struct OutputToolbarButton: View {
    @ObservedObject var m: PSUModel

    var body: some View {
        Button { m.setOutput(!m.outputOn) } label: {
            Label(m.outputOn ? "Output On" : "Output Off", systemImage: "power")
                .labelStyle(.titleAndIcon)
                .foregroundStyle(m.outputOn ? Color.green : Color.primary)
        }
        .disabled(!m.connected)
        .help(m.outputOn ? "Switch the output off (⌘. switches it off at once)" : "Switch the output on")
    }
}

// MARK: - Tool panel

struct ToolPanel: View {
    @ObservedObject var m: PSUModel
    @ObservedObject var ui: UIState
    let readings: WindowReadings

    var body: some View {
        let _ = Redraws.count("ToolPanel")
        VStack(spacing: 0) {
            Picker("Tool", selection: $ui.tool) {
                ForEach(Tool.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            Divider()
            Group {
                switch ui.tool {
                case .measure: MeasurePanel(scene: Shared.mainChart, marks: Shared.mainChart.marks, empty: !m.hasReadings)
                case .sequence: SequenceTab(m: m).padding(12)
                case .charger: ChargerTab(m: m, readings: readings)
                // The others scroll by themselves (a form, or a list of steps); this one is a
                // plain column, taller than a small window.
                case .memories: ScrollView { MemoryTab(m: m).padding(12) }
                case .safety: SafetyTab(m: m)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .tourSpot(.toolPanel)
    }
}

// MARK: - Status line

extension View {
    /// The band a status line sits on: tinted with its colour, or in the glass look a floating
    /// capsule of glass with the chart margins around it.
    @ViewBuilder
    func statusBar(_ color: Color, glass: Bool) -> some View {
        if glass {
            padding(.horizontal, 14)
                .padding(.vertical, 8)
                .glass(true, in: Capsule(), tint: color == .secondary ? nil : color.opacity(0.2)) { $0 }
                .padding([.horizontal, .bottom], 12)
        } else {
            padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(color.opacity(0.10))
        }
    }
}

/// Under the charts: the last cut-off, a warning, or word that something was done. Warnings
/// stay until dismissed; "done" messages go away by themselves. A symbol tells them apart as
/// well as the colour.
struct StatusLine: View {
    @ObservedObject var m: PSUModel
    @ObservedObject private var look = Look.shared

    var body: some View {
        if let trip = m.lastTrip {
            line("exclamationmark.triangle.fill", .red, "Output switched off: \(trip)", dismiss: "Clear") { m.lastTrip = nil }
        } else if let notice = m.notice {
            switch notice.kind {
            case .done: line("checkmark.circle.fill", .green, notice.text, dismiss: nil) {}
            case .warning: line("exclamationmark.circle.fill", .orange, notice.text, dismiss: "Dismiss") { m.notice = nil }
            }
        } else if !m.connected, !m.demo, let error = m.error {
            line("bolt.horizontal.circle", .secondary, error, dismiss: nil) {}
        }
    }

    private func line(_ symbol: String, _ color: Color, _ text: String, dismiss: String?, _ action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(color)
            Text(text).font(.callout).lineLimit(2).textSelection(.enabled)
            Spacer(minLength: 8)
            if let dismiss {
                Button(dismiss, action: action).controlSize(.small)
            }
        }
        .statusBar(color, glass: look.glass)
        .accessibilityElement(children: .combine)
    }
}
