// First-run guided tour: dims the window except the feature being shown, explains it in a
// callout, and invites you to try it there (the highlighted area stays clickable).
// It never asks you to switch the output on.

import SwiftUI

/// Parts of the window the tour can highlight.
enum TourSpot: Hashable {
    case meters, setpoints, quick, protection, soft, output, charts, toolPanel
}

struct TourAnchors: PreferenceKey {
    static var defaultValue: [TourSpot: Anchor<CGRect>] = [:]
    static func reduce(value: inout [TourSpot: Anchor<CGRect>], nextValue: () -> [TourSpot: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

extension View {
    func tourSpot(_ spot: TourSpot) -> some View {
        anchorPreference(key: TourAnchors.self, value: .bounds) { [spot: $0] }
    }
}

/// What a step's "Try it" compares against: the state when the step began.
struct TourSnapshot {
    var vset = 0.0, iset = 0.0
    var softStart = false, softEnd = false
    var limits = Limits()
    var chartWindow = ChartWindow.m5

    init() {}
    init(_ m: PSUModel, _ ui: UIState) {
        (vset, iset, softStart, softEnd) = (m.vset, m.iset, m.softStart, m.softEnd)
        limits = m.limits
        chartWindow = ui.chartWindow
    }
}

struct TourStep {
    var spots: [TourSpot] = []
    /// The tool to show in the panel on the right for this step.
    var tool: Tool?
    let title: String
    let text: String
    var tryIt: String?
    /// The "Try it" changes setpoints, so it isn't offered while the output is on.
    var needsOutputOff = false
    /// Shows the "Show in menu bar" switch (Apple: let people decide whether to show it).
    var menuBarChoice = false
    /// Whether the "Try it" has been done since the step began.
    var done: ((PSUModel, UIState, TourSnapshot) -> Bool)?
}

enum Tour {
    static let steps: [TourStep] = [
        TourStep(title: "Welcome to KA3005P",
                 text: "This tour shows the main controls in about a minute. Each step highlights one part of the window, which you can try out. You can skip the tour and take it again later from Help › Take the Tour."),
        TourStep(title: "Connection",
                 text: "The app connects to the supply by itself whenever it's plugged in over USB, and reconnects if the link drops. When it's connected, the supply's name is shown in the toolbar with a green dot. No supply at hand? Try Demo Mode there.",
                 tryIt: "Check that the dot at the top left is green. If it isn't, check the USB cable and that the supply is switched on.",
                 done: { m, _, _ in m.connected }),
        TourStep(spots: [.meters], title: "Readings",
                 text: "The measured output voltage and current, and the power they make, updated about six times a second. The value in control is outlined: blue in constant voltage (CV), red when the supply limits the current (CC)."),
        TourStep(spots: [.setpoints, .quick], title: "Voltage and current",
                 text: "Type a value and press Return or click Set. Values are applied only then, not while you type. The quick buttons set common values, and M1–M5 recall the supply's memories.",
                 tryIt: "Click a quick voltage, such as 5 V.",
                 needsOutputOff: true,
                 done: { m, _, b in m.vset != b.vset || m.iset != b.iset }),
        TourStep(spots: [.protection, .soft], title: "Protection and ramps",
                 text: "OVP and OCP switch the output off when the voltage or current limit is exceeded. Soft start raises the voltage gradually when the output switches on; soft end lowers it before the output switches off.",
                 tryIt: "Select Soft start or Soft end.",
                 done: { m, _, b in m.softStart != b.softStart || m.softEnd != b.softEnd }),
        TourStep(spots: [.output], title: "Output",
                 text: "Set the current limit first, then click OUTPUT to switch the output on. ⌘. switches it off immediately. This tour doesn't switch the output on."),
        TourStep(spots: [.charts], title: "Charts",
                 text: "Voltage, current and power over time, always in view. Drag or swipe to look back, pinch to zoom, and click Go Live in the toolbar to follow the newest readings again. Hover for exact values. Right-click a chart to set its scale.",
                 tryIt: "Choose a different time range in the toolbar, such as 1 min.",
                 done: { _, ui, b in ui.chartWindow != b.chartWindow }),
        TourStep(spots: [.charts, .toolPanel], tool: .measure, title: "Measuring",
                 text: "Hold Shift and drag across a chart to measure a stretch of time: the lowest, average and highest voltage, current and power, and the charge and energy delivered. The panel on the right holds one tool at a time, chosen at its top; the Measure tool shows the measurement in full and can keep it as a named range. Option-click a chart to mark a moment.",
                 tryIt: "Hold Shift and drag across a chart.",
                 done: { _, _, _ in Shared.mainChart.marks.state.hasSelection }),
        TourStep(spots: [.toolPanel], tool: .sequence, title: "Sequences",
                 text: "You can hide the tool panel, and the controls on the left, from the toolbar. A sequence runs a list of steps, each with a voltage, current, duration and output state. Add steps by hand or with the ramp generator."),
        TourStep(spots: [.toolPanel], tool: .charger, title: "Battery charger",
                 text: "Charges Li-ion/LiPo, LiFePO4 and lead-acid batteries. Enter the capacity and a charge rate; the currents and time limit are calculated. Read the checklist in the panel before the first charge."),
        TourStep(spots: [.toolPanel], tool: .safety, title: "Limits and cut-offs",
                 text: "Soft limits cap the voltage and current that can be set. Cut-offs switch the output off after a time, on over-current, or at a charge or energy total. Changes take effect when you click Apply Changes.",
                 tryIt: "Change a setting and click Apply Changes.",
                 done: { m, _, b in m.limits != b.limits && m.limitsDraft == nil }),
        TourStep(title: "Menu bar",
                 text: "KA3005P can show the voltage and current in the menu bar, with quick controls when you click it, and ⚠︎ when the supply limits the current unexpectedly. You can change this later in Settings.",
                 menuBarChoice: true),
        TourStep(title: "Tour complete",
                 text: "File › Save Recording… keeps what the charts hold as a file, which opens again in a window of its own. Settings (⌘,) has the menu bar, startup and update options, your own quick buttons, and the connections to other tools (API, AI assistants, webhook). Help › KA3005P Help (⌘?) describes every feature, and Help › Take the Tour shows this tour again."),
    ]
}

/// Window UI state shared with the tour: the selected tab, the chart range and the tour step.
final class UIState: ObservableObject {
    // Restored at launch ("restore the previous state when your app restarts").
    /// The tool in the panel on the right, and whether each side pane is showing.
    @Published var tool: Tool { didSet { Prefs.store.set(tool.rawValue, forKey: "tool") } }
    @Published var showControls: Bool { didSet { Prefs.store.set(showControls, forKey: "showControls") } }
    @Published var showInspector: Bool { didSet { Prefs.store.set(showInspector, forKey: "showInspector") } }
    @Published var chartWindow: ChartWindow { didSet { Prefs.store.set(chartWindow.rawValue, forKey: "chartWindow") } }

    init() {
        let d = Prefs.store
        // Before 3.0 the window had tabs; the tab that was open then is the tool to start with.
        tool = (d.string(forKey: "tool") ?? d.string(forKey: "tab")).flatMap(Tool.init(rawValue:)) ?? .sequence
        showControls = d.object(forKey: "showControls") as? Bool ?? true
        showInspector = d.object(forKey: "showInspector") as? Bool ?? true
        chartWindow = d.string(forKey: "chartWindow").flatMap(ChartWindow.init(rawValue:)) ?? .m5
    }

    /// Shows a tool, opening the panel if it's hidden.
    func show(_ tool: Tool) {
        self.tool = tool
        if !showInspector { showInspector = true }
    }

    @Published private(set) var tourStep: Int?
    /// Help › Safety Notice (it also shows by itself until it's been accepted).
    @Published var showNotice = false
    private(set) var baseline = TourSnapshot()

    func startTour() { go(0) }

    func go(_ i: Int) {
        guard Tour.steps.indices.contains(i) else { return endTour() }
        baseline = TourSnapshot(Shared.model, self)
        // Open what the step is about.
        let step = Tour.steps[i]
        if let tool = step.tool { show(tool) }
        if !showControls, !Set(step.spots).isDisjoint(with: [.meters, .setpoints, .quick, .protection, .soft, .output]) { showControls = true }
        tourStep = i
    }

    func endTour() {
        tourStep = nil
        Shared.settings.welcomeShown = true
    }
}

// MARK: - Overlay

/// The whole window with a rounded hole over the highlighted area.
struct SpotlightShape: Shape {
    let hole: CGRect?

    func path(in rect: CGRect) -> Path {
        var p = Path(rect)
        if let hole { p.addRoundedRect(in: hole, cornerSize: CGSize(width: 10, height: 10)) }
        return p
    }
}

struct TourOverlay: View {
    @ObservedObject var m: PSUModel
    @ObservedObject var ui: UIState
    /// For the measuring step's "Try it", which is done once something is selected.
    @ObservedObject private var measure = Shared.mainChart.marks.state
    let anchors: [TourSpot: Anchor<CGRect>]
    @ObservedObject private var look = Look.shared
    @Environment(\.openWindow) private var openWindow

    private let calloutWidth: CGFloat = 330
    private let calloutHeight: CGFloat = 250

    var body: some View {
        let _ = Redraws.count("TourOverlay")
        if let i = ui.tourStep {
            let step = Tour.steps[i]
            GeometryReader { proxy in
                let rects = step.spots.compactMap { anchors[$0].map { proxy[$0] } }
                let hole = rects.dropFirst().reduce(rects.first) { $0?.union($1) }?.insetBy(dx: -8, dy: -8)
                let shape = SpotlightShape(hole: hole)
                ZStack(alignment: .topLeading) {
                    // Dims everything but the hole, and swallows clicks outside it; clicks in the
                    // hole reach the app, so the highlighted feature can be tried.
                    shape
                        .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
                        .contentShape(shape, eoFill: true)
                        .onTapGesture {}
                    if let hole {
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(Brand.accent, lineWidth: 2)
                            .frame(width: hole.width, height: hole.height)
                            .offset(x: hole.minX, y: hole.minY)
                            .allowsHitTesting(false)
                    }
                    callout(step, index: i)
                        .frame(width: calloutWidth)
                        .position(position(for: hole, in: proxy.size))
                }
            }
            .transition(.opacity)
        }
    }

    private func callout(_ step: TourStep, index i: Int) -> some View {
        let last = i == Tour.steps.count - 1
        let done = step.done?(m, ui, ui.baseline) ?? false
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("\(i + 1) of \(Tour.steps.count)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if !last {
                    Button("Skip Tour") { ui.endTour() }
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .keyboardShortcut(.cancelAction)  // Esc
                }
            }
            Text(step.title).font(.title3.weight(.semibold))
            Text(step.text).fixedSize(horizontal: false, vertical: true)
            if step.menuBarChoice {
                Toggle("Show KA3005P in the menu bar", isOn: Binding(get: { Shared.settings.showMenuBarItem }, set: { on in
                    Shared.settings.showMenuBarItem = on
                    if !on { Shared.settings.menuBarOnly = false }  // the app would be unreachable
                }))
                .toggleStyle(.switch)
            }
            if step.needsOutputOff, m.outputOn, !done {
                Text("The output is on, so this step doesn't ask you to change a setpoint.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if let tryIt = step.tryIt {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: done ? "checkmark.circle.fill" : "hand.point.right.fill")
                        .foregroundStyle(done ? Color.green : Brand.accent)
                    Text(done ? "Done. " + tryIt : "Try it: " + tryIt)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.callout)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: look.glass ? 12 : 8).fill(Brand.accent.opacity(0.1)))
            }
            HStack {
                if i > 0 { Button("Back") { ui.go(i - 1) } }
                Spacer()
                if last {
                    Button("Open Help") {
                        ui.endTour()
                        openWindow(id: "manual")
                    }
                }
                Button(last ? "Finish" : (i == 0 ? "Start Tour" : "Next")) { ui.go(i + 1) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .glass(look.glass, in: RoundedRectangle(cornerRadius: 20)) {
            $0.background(RoundedRectangle(cornerRadius: 14).fill(Brand.card))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.primary.opacity(0.1)))
                .shadow(color: .black.opacity(0.3), radius: 16, y: 6)
        }
    }

    /// Beside the hole where there's room (right, then left, then below or above), else centred.
    private func position(for hole: CGRect?, in size: CGSize) -> CGPoint {
        let w = calloutWidth, h = calloutHeight, gap: CGFloat = 18
        guard let hole else { return CGPoint(x: size.width / 2, y: size.height / 2) }
        func clampY(_ y: CGFloat) -> CGFloat { min(max(y, h / 2 + 12), size.height - h / 2 - 12) }
        func clampX(_ x: CGFloat) -> CGFloat { min(max(x, w / 2 + 12), size.width - w / 2 - 12) }
        if size.width - hole.maxX >= w + gap + 8 {
            return CGPoint(x: hole.maxX + gap + w / 2, y: clampY(hole.minY + h / 2))
        }
        if hole.minX >= w + gap + 8 {
            return CGPoint(x: hole.minX - gap - w / 2, y: clampY(hole.minY + h / 2))
        }
        if size.height - hole.maxY >= h + 2 * gap {
            return CGPoint(x: clampX(hole.midX), y: hole.maxY + gap + h / 2)
        }
        return CGPoint(x: clampX(hole.midX), y: clampY(hole.minY - gap - h / 2))
    }
}
