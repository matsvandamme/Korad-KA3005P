// What changes with every reading, kept apart from the rest of the app's state.
//
// The model (PSUModel) publishes only when something really changes: a setpoint, the output,
// a message. The values that change several times a second are published here instead, so
// only the few views that show them are redrawn at that rate, and not the whole window.

import AppKit
import Combine
import SwiftUI

/// Counts readings. Published with every reading: for views that draw the history.
final class ReadingTicks: ObservableObject {
    @Published fileprivate(set) var count = 0
}

/// The latest reading.
final class LiveReadings: ObservableObject {
    struct Reading: Equatable {
        var vout = 0.0
        var iout = 0.0
        var ah = 0.0
        var wh = 0.0

        var power: Double { vout * iout }
    }

    /// Published only when a value differs from the reading before, so a steady output (or one
    /// that is off) redraws nothing.
    @Published private(set) var now = Reading()
    /// Goes up with every reading, and whenever the history is cleared or swapped.
    let ticks = ReadingTicks()

    func set(vout: Double, iout: Double, ah: Double, wh: Double) {
        let reading = Reading(vout: vout, iout: iout, ah: ah, wh: wh)
        if reading != now { now = reading }
        ticks.count &+= 1
    }
}

/// The live readings for one window: passed on only while the window can be seen. A window
/// that is minimised, hidden, covered or on another desktop stops redrawing, and catches up
/// in one step when it shows again.
final class WindowReadings: ObservableObject {
    @Published private(set) var now: LiveReadings.Reading
    let ticks = ReadingTicks()

    private let source: LiveReadings
    private var watch: Set<AnyCancellable> = []
    private var occlusion: NSObjectProtocol?
    private(set) weak var window: NSWindow?
    /// Whether readings are being passed on (the window can be seen, or none is attached yet).
    private(set) var visible = true

    init(_ source: LiveReadings) {
        self.source = source
        now = source.now
        source.$now.sink { [weak self] reading in
            guard let self, self.visible else { return }
            self.now = reading
        }.store(in: &watch)
        source.ticks.$count.sink { [weak self] count in
            guard let self, self.visible else { return }
            self.ticks.count = count
        }.store(in: &watch)
    }

    deinit {
        if let occlusion { NotificationCenter.default.removeObserver(occlusion) }
    }

    /// Follows `window`'s visibility. Until a window is attached, readings are passed on.
    func attach(_ window: NSWindow?) {
        guard window !== self.window else { return }
        if let occlusion { NotificationCenter.default.removeObserver(occlusion) }
        occlusion = nil
        self.window = window
        guard let window else { return }
        occlusion = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification,
                                                           object: window, queue: .main) { [weak self] _ in self?.refresh() }
        refresh()
    }

    private func refresh() {
        let nowVisible = window?.occlusionState.contains(.visible) ?? true
        guard nowVisible != visible else { return }
        visible = nowVisible
        guard visible else { return }
        if now != source.now { now = source.now }
        if ticks.count != source.ticks.count { ticks.count = source.ticks.count }
    }
}

/// A running "h:mm:ss" since `start`, ticking by itself once a second.
struct ElapsedText: View {
    let since: Date

    var body: some View {
        TimelineView(.periodic(from: since, by: 1)) { context in
            Text(hms(max(0, context.date.timeIntervalSince(since))))
        }
    }
}

/// Counts view redraws while KA3005P_COUNT_REDRAWS=1 (see Prefs). Main thread only.
enum Redraws {
    private(set) static var counts: [String: Int] = [:]

    /// Call as `let _ = Redraws.count("Name")` at the top of a view's body.
    static func count(_ view: String) {
        guard Prefs.countRedraws else { return }
        counts[view, default: 0] += 1
    }
}
