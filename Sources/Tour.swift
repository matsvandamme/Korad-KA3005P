// First-run guided tour: dims the window except the feature being shown, explains it in a
// callout, and invites you to try it there (the highlighted area stays clickable).
// It never asks you to switch the output on.

import SwiftUI

/// The main window's tabs, so the tour can switch to the one it's showing.
enum MainTab: Hashable {
    case chart, sequence, charger, memories, safety, log
}

/// Parts of the window the tour can highlight.
enum TourSpot: Hashable {
    case connection, meters, setpoints, quick, protection, soft, output, tabs, appearance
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
    var appearance = Appearance.auto
    var chartWindow = ChartWindow.m5

    init() {}
    init(_ m: PSUModel, _ ui: UIState) {
        (vset, iset, softStart, softEnd) = (m.vset, m.iset, m.softStart, m.softEnd)
        limits = m.limits
        appearance = m.appearance
        chartWindow = ui.chartWindow
    }
}

struct TourStep {
    var spots: [TourSpot] = []
    var tab: MainTab?
    let title: String
    let text: String
    var tryIt: String?
    /// Whether the "Try it" has been done since the step began.
    var done: ((PSUModel, UIState, TourSnapshot) -> Bool)?
}

enum Tour {
    static let steps: [TourStep] = [
        TourStep(title: "Welcome to KA3005P Control",
                 text: "A one-minute tour of the essentials. Each step highlights a part of the app and lets you try it right there. You can skip at any time; the tour is in Settings › Help if you want it again."),
        TourStep(spots: [.connection], title: "Connect",
                 text: "Plug the supply in with its USB cable. The app connects by itself and shows the supply's name with a green dot.",
                 tryIt: "Check that the dot is green. If not, pick \"USB Virtual COM\" in the port menu and click Connect.",
                 done: { m, _, _ in m.connected }),
        TourStep(spots: [.meters], title: "Live readings",
                 text: "The measured voltage and current, about five times a second. The one in control is outlined: blue in constant voltage (CV), red when the supply is limiting the current (CC)."),
        TourStep(spots: [.setpoints, .quick], title: "Set voltage and current",
                 text: "Type a value and press Return or Set; nothing applies while you type. The quick buttons set common values in one click, and M1–M5 recall the supply's memories.",
                 tryIt: "Click a quick voltage, such as 5 V, or type a current and press Return.",
                 done: { m, _, b in m.vset != b.vset || m.iset != b.iset }),
        TourStep(spots: [.protection, .soft], title: "Protection and soft start",
                 text: "OVP and OCP make the supply switch off instead of regulating when the voltage or current is exceeded. Soft start ramps the voltage up gently when the output switches on; soft end ramps it down before switching off.",
                 tryIt: "Tick Soft start or Soft end.",
                 done: { m, _, b in m.softStart != b.softStart || m.softEnd != b.softEnd }),
        TourStep(spots: [.output], title: "Switch the output on and off",
                 text: "Set the current limit first, then click OUTPUT once whatever is connected can take those settings. ⌘. switches it off at once, and \(AppSettings.hotKeyDescription) does so even from another app. (The tour won't ask you to switch it on.)"),
        TourStep(spots: [.tabs], tab: .chart, title: "Charts",
                 text: "Voltage, current and power over time, from the last minute to the whole session. The Log & API tab can also record everything to a CSV file.",
                 tryIt: "Pick a different time range, such as 1 min.",
                 done: { _, ui, b in ui.chartWindow != b.chartWindow }),
        TourStep(spots: [.tabs], tab: .sequence, title: "Sequences",
                 text: "Run a list of steps (volts, amps, seconds, output on or off), typed in or made by the ramp generator. Loop it, and switch the output off at the end if you like."),
        TourStep(spots: [.tabs], tab: .charger, title: "Battery charger",
                 text: "Charge Li-ion/LiPo, LiFePO4 and lead-acid cells. Enter the capacity and a rate, and the currents and time limit are worked out for you. Read the checklist in the tab before your first charge."),
        TourStep(spots: [.tabs], tab: .safety, title: "Safety limits and cut-offs",
                 text: "Soft limits that nothing can exceed, and cut-offs on time, over-current, charge or energy. Edits take effect together when you click Apply changes.",
                 tryIt: "Change any setting and click Apply changes.",
                 done: { m, _, b in m.limits != b.limits && m.limitsDraft == nil }),
        TourStep(spots: [.appearance], title: "Light or dark",
                 text: "Automatic follows macOS; or keep the app light or dark.",
                 tryIt: "Try the light and dark buttons.",
                 done: { m, _, b in m.appearance != b.appearance }),
        TourStep(title: "You're all set",
                 text: "The menu bar shows the readings, warns with ⚠︎ while the supply is current-limiting, and has quick controls. Settings (⌘,) has the menu bar, startup, shortcut and update options, and Help › KA3005P Manual explains everything in detail."),
    ]
}

/// Window UI state shared with the tour: the selected tab, the chart range and the tour step.
final class UIState: ObservableObject {
    @Published var tab = MainTab.chart
    @Published var chartWindow = ChartWindow.m5
    @Published private(set) var tourStep: Int?
    /// Help › Safety Notice (it also shows by itself until it's been accepted).
    @Published var showNotice = false
    private(set) var baseline = TourSnapshot()

    func startTour() { go(0) }

    func go(_ i: Int) {
        guard Tour.steps.indices.contains(i) else { return endTour() }
        baseline = TourSnapshot(Shared.model, self)
        if let tab = Tour.steps[i].tab { self.tab = tab }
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
    let anchors: [TourSpot: Anchor<CGRect>]
    @Environment(\.openWindow) private var openWindow

    private let calloutWidth: CGFloat = 330
    private let calloutHeight: CGFloat = 250

    var body: some View {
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
                            .stroke(Brand.blue, lineWidth: 2)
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
                if !last { Button("Skip tour") { ui.endTour() }.buttonStyle(.borderless).font(.caption) }
            }
            Text(step.title).font(.title3.weight(.semibold))
            Text(step.text).fixedSize(horizontal: false, vertical: true)
            if let tryIt = step.tryIt {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: done ? "checkmark.circle.fill" : "hand.point.right.fill")
                        .foregroundStyle(done ? Color.green : Brand.blue)
                    Text(done ? "Done. " + tryIt : "Try it: " + tryIt)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.callout)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Brand.blue.opacity(0.1)))
            }
            HStack {
                if i > 0 { Button("Back") { ui.go(i - 1) } }
                Spacer()
                if last {
                    Button("Open the manual") {
                        ui.endTour()
                        openWindow(id: "manual")
                    }
                }
                Button(last ? "Finish" : (i == 0 ? "Start the tour" : "Next")) { ui.go(i + 1) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .background(RoundedRectangle(cornerRadius: 14).fill(Brand.card))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.primary.opacity(0.1)))
        .shadow(color: .black.opacity(0.3), radius: 16, y: 6)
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
