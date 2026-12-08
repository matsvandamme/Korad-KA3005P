// What the charts show and how the view moves: following live data, or a fixed stretch of the
// past after a drag, swipe, zoom or step back. Like a logic analyser: "Go Live" returns.
//
// A ChartScene works out one ChartFrame (the points, the scales, the marks) whenever the
// picture changes, and the canvases draw that. While following live data that is once per
// reading; while looking back, nothing is worked out or drawn until the view moves.

import AppKit
import Combine
import SwiftUI

/// The range presets.
enum ChartWindow: String, CaseIterable, Identifiable {
    case m1 = "1 min", m5 = "5 min", m30 = "30 min", h2 = "2 h", all = "All"
    var id: String { rawValue }
    /// "All" is Zoom to Fit: everything so far, then a fixed view.
    var label: String { self == .all ? "Fit" : rawValue }
    var seconds: TimeInterval? {
        switch self {
        case .m1: return 60
        case .m5: return 300
        case .m30: return 1800
        case .h2: return 7200
        case .all: return nil
        }
    }
}

/// The three charts.
enum ChartQuantity: Int, CaseIterable, Identifiable {
    case volts, amps, watts

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .volts: return "Voltage"
        case .amps: return "Current"
        case .watts: return "Power"
        }
    }

    var quantity: Quantity {
        switch self {
        case .volts: return .volts
        case .amps: return .amps
        case .watts: return .watts
        }
    }

    var color: Color {
        switch self {
        case .volts: return Brand.accent
        case .amps: return Brand.current
        case .watts: return Brand.power
        }
    }

    /// A flat trace still gets a scale this high, so its labels and grid don't vanish.
    var minimumSpan: Double {
        switch self {
        case .volts: return 1
        case .amps: return 0.01
        case .watts: return 0.1
        }
    }

    /// The most the supply can put out: the widest a scale ever needs to be.
    var ceiling: Double {
        switch self {
        case .volts: return 31
        case .amps: return 5.1
        case .watts: return 160
        }
    }

    func value(_ p: ChartPoint) -> Double {
        switch self {
        case .volts: return p.v
        case .amps: return p.i
        case .watts: return p.p
        }
    }

    func value(_ s: Sample) -> Double {
        switch self {
        case .volts: return s.v
        case .amps: return s.i
        case .watts: return s.p
        }
    }
}

/// Chart settings that are remembered.
final class ChartPrefs: ObservableObject {
    /// False for a recording's window: it starts from the main window's settings, and what is
    /// changed there stays there.
    private let saved: Bool

    init(saved: Bool = true) { self.saved = saved }

    @Published var showPower = Prefs.store.object(forKey: "showPower") as? Bool ?? true {
        didSet { if saved { Prefs.store.set(showPower, forKey: "showPower") } }
    }
    /// The vertical scale of each chart, in ChartQuantity order.
    @Published var scales: [YScale] = ChartPrefs.loadScales() {
        didSet { if saved, let d = try? JSONEncoder().encode(scales) { Prefs.store.set(d, forKey: "chartScales") } }
    }
    @Published var confirmClear = false
    /// The chart whose fixed range is being edited.
    @Published var editingScale: ChartQuantity?
    /// Timeline › Jump to Time… was chosen.
    @Published var askJump = false

    private static func loadScales() -> [YScale] {
        let saved = Prefs.store.data(forKey: "chartScales").flatMap { try? JSONDecoder().decode([YScale].self, from: $0) } ?? []
        return ChartQuantity.allCases.map { saved.indices.contains($0.rawValue) ? saved[$0.rawValue] : YScale() }
    }

    func scale(_ q: ChartQuantity) -> YScale { scales[q.rawValue] }

    func setMode(_ mode: YScale.Mode, for q: ChartQuantity) {
        guard scales[q.rawValue].mode != mode else { return }
        scales[q.rawValue].mode = mode
    }
}

/// The moment under the pointer, and the chart it is over.
final class ChartHover: ObservableObject {
    @Published var time: Double?
    @Published var chart: ChartQuantity?
}

/// Whether the charts follow live data, and how much time they span. Changes rarely, unlike
/// the frame, so the controls that show it aren't redrawn with every reading.
final class ChartViewState: ObservableObject {
    @Published fileprivate(set) var live = true
    fileprivate init(live: Bool) { self.live = live }
    @Published fileprivate(set) var span: TimeInterval = 300
}

/// Everything a chart canvas needs to draw one picture.
struct ChartFrame {
    var start = 0.0  // seconds since 1970
    var end = 1.0
    var live = true
    var points: [ChartPoint] = []
    /// In ChartQuantity order.
    var axes = [YAxis](repeating: YAxis(), count: ChartQuantity.allCases.count)
    var time = TimeAxis(start: 0, end: 1, live: true)
    var marks: [Double] = []
    var events: [TimelineEvent] = []
    /// The stretches in view during which the supply was limiting the current (CC).
    var limited: [ClosedRange<Double>] = []
    /// The reading at the right edge: the value shown beside each chart's title.
    var latest: Sample?
}

final class ChartScene: ObservableObject {
    /// How little and how much time the charts can span: a day of history, or the whole of a
    /// recording if that is longer.
    var spanRange: ClosedRange<TimeInterval> {
        guard recorded, let first = store.first, let last = store.last else { return 10...86_400 }
        return 10...max(86_400, (last.time - first.time) * 1.05)
    }
    /// Width of the scale labels to the right of each plot, and height of the time labels
    /// under it. The same on every chart, so the plots line up.
    static let labelColumn: CGFloat = 46
    static let timeRow: CGFloat = 18

    let store: SampleStore
    let prefs: ChartPrefs
    /// The selection, the saved ranges and the markers.
    let marks: ChartMarks
    let hover = ChartHover()
    let view: ChartViewState
    /// The charts of a recording that was opened: nothing arrives, there is no "live", and
    /// "now" is the recording's last reading.
    let recorded: Bool
    /// What a picture of the charts is signed with: the app's name, or the recording's.
    var title = "KA3005P"
    @Published private(set) var frame = ChartFrame()

    private var end = Date().timeIntervalSince1970  // right edge while not live
    private var watch: Set<AnyCancellable> = []
    private var generation = -1
    private var storeWasEmpty = true
    /// When each scale first turned out larger than it needs to be (see `axis`).
    private var roomySince = [Double?](repeating: nil, count: ChartQuantity.allCases.count)

    /// Set by the charts as they are laid out, for turning pointer positions into time and
    /// finding the chart under the pointer. `plots` are in the chart stack's coordinates.
    var plotWidth: CGFloat = 600
    var plots = [CGRect](repeating: .zero, count: ChartQuantity.allCases.count)
    private var dragStart: Double?
    /// The end of the selection that stays put while the other is dragged.
    private var selectAnchor: Double?
    /// The marker being dragged, and where it was.
    private var moving: (id: UUID, from: Double)?
    /// The plots, for a picture of the charts (see ChartCopy).
    let plotViews = NSHashTable<PlotView>.weakObjects()
    /// Says that something was done ("Measurement copied"), or that something went wrong,
    /// where the window shows such things.
    var announce: ((String) -> Void)?
    var complain: ((String) -> Void)?

    init(store: SampleStore, ticks: ReadingTicks, prefs: ChartPrefs = ChartPrefs(), marks: ChartMarks? = nil, recorded: Bool = false) {
        self.store = store
        self.prefs = prefs
        self.recorded = recorded
        view = ChartViewState(live: !recorded)
        self.marks = marks ?? ChartMarks(store: store)
        // A reading arrived (while the window can be seen).
        ticks.$count.dropFirst().sink { [weak self] _ in self?.tick() }.store(in: &watch)
        // A scale setting changed. objectWillChange comes before the change: look just after.
        prefs.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.refresh(byUser: true) }.store(in: &watch)
        refresh(byUser: true)
    }

    // MARK: The frame

    private func tick() {
        // Not following live data: new readings fall outside the view, so there is nothing to
        // redraw unless readings were removed or the first ones arrived.
        guard view.live || store.generation != generation || store.isEmpty != storeWasEmpty else { return }
        refresh(byUser: false)
    }

    /// Works out the picture again. `byUser`: the view or a setting was changed, so the scales
    /// should fit at once; otherwise they are slow to shrink (see `axis`).
    func refresh(byUser: Bool) {
        let now = Date().timeIntervalSince1970
        if view.live { end = now }
        let start = end - view.span
        var f = ChartFrame(start: start, end: end, live: view.live)
        f.points = store.points(from: start, to: view.live ? nil : end, slot: SampleStore.slotWidth(forSpan: view.span))
        f.time = TimeAxis(start: start, end: end, live: view.live)
        f.marks = f.time.marks(utcOffset: Double(TimeZone.current.secondsFromGMT(for: Date(timeIntervalSince1970: end))))
        f.events = Array(store.events(from: start, to: end))
        f.limited = limitedStretches(f.events, points: f.points, from: start, to: end)
        f.latest = store.nearest(to: end)
        let fresh = byUser || !view.live || frame.points.isEmpty || store.generation != generation
        for q in ChartQuantity.allCases {
            f.axes[q.rawValue] = axis(q, points: f.points, shown: frame.axes[q.rawValue], fresh: fresh, now: now)
        }
        if store.generation != generation { marks.historyChanged() }
        generation = store.generation
        storeWasEmpty = store.isEmpty
        frame = f
    }

    /// When the supply was limiting the current, from the events in view, the state the view
    /// starts in, and the breaks in the readings: nothing is known about the time in a break,
    /// so a stretch ends where one begins.
    private func limitedStretches(_ events: [TimelineEvent], points: [ChartPoint], from start: Double, to end: Double) -> [ClosedRange<Double>] {
        func limiting(at time: Double) -> Bool {
            guard let s = store.nearest(to: time) else { return false }
            return s.on && s.flags.contains(.cc) && abs(s.time - time) < SampleStore.gapSeconds
        }
        // What can start or end a stretch, in time order: events, and the two sides of a break.
        enum Change { case event(TimelineEvent.Kind), breakBegins, breakEnds }
        var changes: [(time: Double, what: Change)] = events.map { ($0.time, .event($0.kind)) }
        for (k, p) in points.enumerated() where k > 0 && p.gapBefore {
            changes.append((points[k - 1].t.timeIntervalSince1970, .breakBegins))
            changes.append((p.t.timeIntervalSince1970, .breakEnds))
        }
        changes.sort { $0.time < $1.time }

        var out: [ClosedRange<Double>] = []
        var since: Double? = limiting(at: start) ? start : nil
        func close(at time: Double) {
            if let s = since, time > s { out.append(s...time) }
            since = nil
        }
        for change in changes {
            switch change.what {
            case .event(.currentLimit):
                if since == nil { since = change.time }
            case .event(.outputOn), .breakEnds:
                // It may have come on straight into the limit, which isn't an event of its own;
                // after a break the state is as found.
                if since == nil, limiting(at: change.time + 0.2) { since = change.time }
            case .event(.voltageHeld), .event(.outputOff), .event(.cutOff), .breakBegins:
                close(at: change.time)
            }
        }
        if since != nil { close(at: min(end, store.last?.time ?? end)) }
        return out
    }

    /// The vertical scale for one chart. While following live data, a scale grows at once but
    /// shrinks only after it has been larger than needed for a few seconds: otherwise it would
    /// jump every time a peak scrolls out of view.
    private func axis(_ q: ChartQuantity, points: [ChartPoint], shown: YAxis, fresh: Bool, now: Double) -> YAxis {
        var lo = Double.infinity, hi = -Double.infinity
        for p in points {
            let x = q.value(p)
            lo = min(lo, x)
            hi = max(hi, x)
        }
        if points.isEmpty { (lo, hi) = (0, 0) }
        let scale = prefs.scale(q)
        let needed = ChartMath.axis(min: lo, max: hi, scale: scale, minimumSpan: q.minimumSpan)
        let k = q.rawValue
        if fresh || scale.mode == .fixed || needed == shown || !shown.contains(needed) {
            roomySince[k] = nil
            return needed
        }
        if let since = roomySince[k] {
            if now - since >= 3 {
                roomySince[k] = nil
                return needed
            }
        } else {
            roomySince[k] = now
        }
        return shown
    }

    // MARK: Moving the view

    /// The latest moment there can be anything to show.
    private var now: Double { recorded ? store.last?.time ?? 0 : Date().timeIntervalSince1970 }
    private var visibleEnd: Double { view.live ? now : end }

    /// Back to following the newest readings; in a recording, to its end.
    func goLive() {
        guard !recorded else { return setEnd(now) }
        guard !view.live else { return }
        view.live = true
        refresh(byUser: true)
    }

    /// Moves the view so its right edge is at `e`; reaching now switches back to live (a
    /// recording just stops at its end).
    private func setEnd(_ e: Double) {
        let now = self.now
        if recorded {
            let oldest = (store.first?.time ?? now) + view.span * 0.1
            end = min(max(e, min(oldest, now)), now)
        } else if e >= now {
            if !view.live { view.live = true }
        } else {
            // Don't scroll past the oldest reading (keep at least a tenth of the view on data).
            let oldest = (store.first?.time ?? now) + view.span * 0.1
            end = max(e, min(oldest, now))
            if view.live { view.live = false }
        }
        refresh(byUser: true)
    }

    func pan(by seconds: TimeInterval) { setEnd(visibleEnd + seconds) }

    /// A preset: the width in seconds. The view keeps following, or keeps its right edge.
    func setSpan(_ seconds: TimeInterval) {
        view.span = seconds.clamped(to: spanRange)
        refresh(byUser: true)
    }

    /// Zooms around `anchor` (the moment under the pointer); following live data, the right
    /// edge stays at now.
    func zoom(by factor: Double, around anchor: Double?) {
        let newSpan = (view.span * factor).clamped(to: spanRange)
        guard newSpan != view.span else { return }
        guard !view.live, let anchor else {
            view.span = newSpan
            refresh(byUser: true)
            return
        }
        let fromRight = (visibleEnd - anchor) / view.span
        view.span = newSpan
        setEnd(anchor + fromRight * newSpan)
    }

    /// A step in or out from the menu: around the moment under the pointer, or the middle of
    /// the view.
    func zoomStep(in closer: Bool) {
        zoom(by: closer ? 0.5 : 2, around: hover.time ?? visibleEnd - view.span / 2)
    }

    /// Everything recorded so far, as a fixed view.
    func fit() {
        let now = self.now
        view.span = max(recorded ? 10 : 60, now - (store.first?.time ?? now)).clamped(to: spanRange)
        end = now
        if view.live { view.live = false }
        refresh(byUser: true)
    }

    // MARK: The pointer

    /// The moment at `x` in a plot (all plots share their horizontal layout).
    func time(atX x: CGFloat) -> Double {
        let f = Double(x / max(plotWidth, 1)).clamped(to: 0...1)
        return visibleEnd - view.span * (1 - f)
    }

    func chart(atY y: CGFloat) -> ChartQuantity? {
        ChartQuantity.allCases.first { plots[$0.rawValue].minY <= y && y <= plots[$0.rawValue].maxY && plots[$0.rawValue].height > 0 }
    }

    func hoverMoved(to p: CGPoint) {
        guard dragStart == nil, selectAnchor == nil, moving == nil, p.x >= 0, p.x <= plotWidth, let chart = chart(atY: p.y) else { return hoverEnded() }
        let t = time(atX: p.x)
        if hover.chart != chart { hover.chart = chart }
        if hover.time != t { hover.time = t }
    }

    func hoverEnded() {
        if hover.time != nil { hover.time = nil }
        if hover.chart != nil { hover.chart = nil }
    }

    /// A drag moves through time; all charts follow.
    func dragBegan() {
        dragStart = visibleEnd
        hoverEnded()
    }

    func dragMoved(by dx: CGFloat) {
        guard let dragStart else { return }
        setEnd(dragStart - Double(dx / max(plotWidth, 1)) * view.span)
    }

    func dragEnded() { dragStart = nil }

    // MARK: Measuring

    enum Edge { case start, end }

    /// Where a moment is in a plot; outside 0...plotWidth when it isn't in view.
    func x(of time: Double) -> CGFloat {
        CGFloat((time - (visibleEnd - view.span)) / view.span) * plotWidth
    }

    /// Stops following live data, leaving the picture as it is: what's being measured
    /// shouldn't move under the pointer.
    private func hold() {
        guard view.live else { return }
        end = now
        view.live = false
        refresh(byUser: true)
    }

    /// The edge of the selection within reach of the pointer at `x`, for dragging it.
    func edge(atX x: CGFloat) -> Edge? {
        guard let s = marks.selection else { return nil }
        let toStart = abs(self.x(of: s.lowerBound) - x), toEnd = abs(self.x(of: s.upperBound) - x)
        guard min(toStart, toEnd) <= 4 else { return nil }
        return toStart < toEnd ? .start : .end
    }

    /// A drag that selects a stretch began at `x`.
    func selectBegan(atX x: CGFloat) {
        hold()
        selectAnchor = time(atX: x)
        hoverEnded()
    }

    /// A drag began on an edge of the selection: the other edge stays where it is.
    func adjustBegan(_ edge: Edge) {
        guard let s = marks.selection else { return }
        hold()
        selectAnchor = edge == .start ? s.upperBound : s.lowerBound
        hoverEnded()
    }

    func selectMoved(toX x: CGFloat) {
        guard let anchor = selectAnchor else { return }
        let t = time(atX: x)
        marks.select(min(anchor, t)...max(anchor, t))
    }

    func selectEnded() {
        selectAnchor = nil
        // Too narrow to have been meant.
        if let s = marks.selection, x(of: s.upperBound) - x(of: s.lowerBound) < 2 { marks.select(nil) }
    }

    /// Measures everything in view.
    func selectVisible() {
        guard let first = store.first, let last = store.last else { return }
        hold()
        let from = max(frame.start, first.time), to = min(frame.end, last.time)
        if to > from { marks.select(from...to) }
    }

    /// Makes the selection fill the view, with a little room either side.
    func zoomToSelection() {
        guard let s = marks.selection else { return }
        let length = s.upperBound - s.lowerBound
        view.span = (length * 1.1).clamped(to: spanRange)
        setEnd((s.lowerBound + s.upperBound) / 2 + view.span / 2)
    }

    /// Puts a moment in the middle of the view.
    func jump(to time: Double) { setEnd(time + view.span / 2) }

    /// Brings the selection into view, zooming out only if it doesn't fit.
    func jumpToSelection() {
        guard let s = marks.selection else { return }
        if s.upperBound - s.lowerBound > view.span * 0.9 { return zoomToSelection() }
        jump(to: (s.lowerBound + s.upperBound) / 2)
    }

    /// Selects a saved range and brings it into view.
    func show(_ range: SavedRange) {
        marks.select(range.span)
        let visible = (visibleEnd - view.span)...visibleEnd
        if view.live || !visible.contains(range.start) || !visible.contains(range.end) { jumpToSelection() }
    }

    /// A marker at the moment under the pointer, or at the right edge of the view (now, while
    /// following live data) when the pointer is elsewhere.
    @discardableResult
    func addMarker(at time: Double? = nil) -> Marker? {
        guard !store.isEmpty else { return nil }  // nothing to mark
        return marks.addMarker(at: min(time ?? hover.time ?? visibleEnd, now))
    }

    /// A drag began on a marker: it follows the pointer to another moment.
    func moveBegan(_ marker: Marker) {
        hold()
        moving = (marker.id, marker.time)
        hoverEnded()
    }

    func moveMoved(toX x: CGFloat) {
        guard let moving else { return }
        marks.moveMarker(moving.id, to: time(atX: x))
    }

    func moveEnded() {
        if let moving { marks.markerMoved(moving.id, from: moving.from) }
        moving = nil
    }

    /// The marker within reach of the pointer at `x`.
    func marker(atX x: CGFloat) -> Marker? {
        marks.notes.markers.min { abs(self.x(of: $0.time) - x) < abs(self.x(of: $1.time) - x) }
            .flatMap { abs(self.x(of: $0.time) - x) <= 4 ? $0 : nil }
    }
}
