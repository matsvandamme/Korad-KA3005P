// The chart history: every reading of the last 24 hours, in time order, with the queries the
// charts, the statistics and the exports need. Foundation only, so the tests can compile it
// alone. Not thread-safe: the app uses it on the main thread and hands copies to other threads.

import Foundation

/// A point on the charts: the average of the readings in one time slot.
struct ChartPoint: Equatable {
    let t: Date
    let v: Double
    let i: Double
    let p: Double
    /// No readings between this point and the one before it (a disconnection, the app not
    /// running): the line should break here, not run straight across.
    var gapBefore = false
}

/// Minimum, maximum and averages of one quantity over a stretch of time.
struct QuantityStats: Equatable {
    var min = 0.0
    var max = 0.0
    /// Averaged over time, not per reading, so unevenly spaced readings don't skew it.
    var mean = 0.0
    var rms = 0.0
    var peakToPeak: Double { max - min }
}

/// What `SampleStore.stats` returns for a stretch of time.
struct RangeStats: Equatable {
    var start = 0.0  // first and last reading used, seconds since 1970
    var end = 0.0
    var count = 0
    /// Time covered by readings: `end - start` less any gaps.
    var duration = 0.0
    var volts = QuantityStats()
    var amps = QuantityStats()
    var watts = QuantityStats()
    /// Charge and energy delivered in the stretch, by the app's own running totals.
    var ampHours = 0.0
    var wattHours = 0.0
    /// Breaks in the readings inside the stretch.
    var gaps = 0
}

/// Something that happened at a moment in the history, marked on the charts.
struct TimelineEvent: Equatable {
    enum Kind: Equatable {
        case outputOn, outputOff
        /// The supply started limiting the current (CC), or went back to holding the voltage (CV).
        case currentLimit, voltageHeld
        /// The app switched the output off: a cut-off or a limit. `text` says which.
        case cutOff
    }

    var time: Double
    var kind: Kind
    var text: String?
}

final class SampleStore {
    /// Readings older than this are dropped.
    static let maxAge: TimeInterval = 24 * 3600
    /// Two readings this far apart or more have a gap between them (they normally come about
    /// 0.15 s apart, 0.3 s during a ramp).
    static let gapSeconds = 2.0
    /// Slot widths the charts use, in seconds. A fixed ladder, so the line keeps the same points
    /// while you zoom a little, and every width is a whole number of cached slots.
    static let slotLadder: [Double] = [0.5, 1, 2, 5, 10, 15, 30, 60, 90, 120, 150, 180, 300]

    private(set) var samples = ContiguousArray<Sample>()
    /// Sums per slot on the clock grid at three widths, kept up to date as readings arrive, so a
    /// chart of any span reads a few thousand slots instead of every reading in view.
    private var levels = [Level(width: 0.5), Level(width: 5), Level(width: 30)]
    private var lastTrim = 0.0
    /// Output on/off and CV/CC changes worked out from the readings, and the cut-offs the app
    /// reports, in time order.
    private(set) var events: [TimelineEvent] = []
    private var cutOffs: [TimelineEvent] = []
    private var tracker = EventTracker()
    /// Goes up when readings are removed or replaced (not when one is added), so a chart that
    /// isn't following live data knows its picture is out of date.
    private(set) var generation = 0

    var count: Int { samples.count }
    var isEmpty: Bool { samples.isEmpty }
    var first: Sample? { samples.first }
    var last: Sample? { samples.last }

    /// The slot width for a chart `span` seconds wide: about 600 points across, at least 0.5 s.
    static func slotWidth(forSpan span: TimeInterval) -> Double {
        slotLadder.first { $0 >= span / 600 } ?? slotLadder[slotLadder.count - 1]
    }

    // MARK: Changing

    /// Adds a reading and returns it as stored (with its break flag set, if it follows one).
    /// Readings must come in time order; see below for a clock that jumps back.
    @discardableResult
    func append(_ new: Sample) -> Sample {
        var s = new
        if let last = samples.last {
            if s.time <= last.time {
                if last.time - s.time < 5 {
                    // The clock was nudged back (a network time correction): keep the order.
                    s.time = last.time + 0.001
                } else {
                    // The clock was set back: readings stamped later than now can't stay.
                    removeAll(from: index(atOrAfter: s.time))
                    s.flags.insert(.gapBefore)
                }
            } else if s.time - last.time >= Self.gapSeconds {
                s.flags.insert(.gapBefore)
            }
        } else {
            s.flags.insert(.gapBefore)
        }
        samples.append(s)
        for k in levels.indices { levels[k].add(s) }
        if let event = tracker.see(s) { events.append(event) }
        // Dropping the oldest readings moves the whole array, so do it in batches.
        if s.time - lastTrim > 600 {
            lastTrim = s.time
            trim(olderThan: s.time - Self.maxAge)
        }
        return s
    }

    /// Puts earlier readings (the saved history, read in while the first live readings were
    /// already arriving) in front of what's here. Any that aren't older than the first reading
    /// here are left out.
    func prepend(_ older: ContiguousArray<Sample>) {
        var merged = older
        if let first = samples.first?.time {
            var keep = merged.count
            while keep > 0, merged[keep - 1].time >= first { keep -= 1 }
            merged.removeSubrange(keep...)
        }
        guard !merged.isEmpty else { return }
        merged.append(contentsOf: samples)
        samples = merged
        rebuildLevels()
    }

    func removeAll() {
        samples.removeAll()
        for k in levels.indices { levels[k].removeAll() }
        events.removeAll()
        cutOffs.removeAll()
        tracker = EventTracker()
        generation &+= 1
    }

    /// Marks a cut-off (or another reason the app switched the output off) on the timeline.
    func addCutOff(at time: Double, text: String) {
        let event = TimelineEvent(time: time, kind: .cutOff, text: text)
        cutOffs.append(event)
        events.insert(event, at: events.firstIndex { $0.time > time } ?? events.count)
    }

    /// The events from `start` to `end`.
    func events(from start: Double, to end: Double) -> ArraySlice<TimelineEvent> {
        var lo = 0, hi = events.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if events[mid].time < start { lo = mid + 1 } else { hi = mid }
        }
        var stop = lo
        while stop < events.count, events[stop].time <= end { stop += 1 }
        return events[lo..<stop]
    }

    /// Replaces everything (demo mode's swap, a recording that was opened).
    func replaceAll(_ new: ContiguousArray<Sample>) {
        samples = new
        cutOffs.removeAll()
        rebuildLevels()
    }

    private func removeAll(from index: Int) {
        guard index < samples.count else { return }
        samples.removeSubrange(index...)
        rebuildLevels()
    }

    private func trim(olderThan time: Double) {
        let n = index(atOrAfter: time)
        guard n > 0 else { return }
        samples.removeFirst(n)
        // The oldest reading left starts the history: nothing comes before it.
        if !samples.isEmpty { samples[0].flags.insert(.gapBefore) }
        let oldest = samples.first?.time ?? time
        for k in levels.indices { levels[k].trim(before: oldest) }
        events.removeAll { $0.time < oldest }
        cutOffs.removeAll { $0.time < oldest }
        generation &+= 1
    }

    private func rebuildLevels() {
        for k in levels.indices {
            levels[k].removeAll()
            for s in samples { levels[k].add(s) }
        }
        tracker = EventTracker()
        events = samples.compactMap { tracker.see($0) }
        let last = samples.last?.time ?? 0
        cutOffs.removeAll { $0.time > last }
        for event in cutOffs { events.insert(event, at: events.firstIndex { $0.time > event.time } ?? events.count) }
        generation &+= 1
    }

    /// Follows the output and the CV/CC mode from reading to reading. A change counts once it
    /// shows on two readings in a row (the status is one raw byte, and a single odd one mustn't
    /// leave a mark), and is dated at the first of the two. After a break in the readings the
    /// state is taken as found: when it changed isn't known.
    private struct EventTracker {
        var known = false
        var on = false, cc = false
        var pendingOn: Double?, pendingCC: Double?

        mutating func see(_ s: Sample) -> TimelineEvent? {
            let nowOn = s.on, nowCC = s.on && s.flags.contains(.cc)
            if !known || s.flags.contains(.gapBefore) {
                known = true
                (on, cc, pendingOn, pendingCC) = (nowOn, nowCC, nil, nil)
                return nil
            }
            if nowOn != on {
                if let since = pendingOn {
                    (on, pendingOn, pendingCC) = (nowOn, nil, nil)
                    cc = nowCC  // the mode it came on in (or none, once off) isn't a change of its own
                    return TimelineEvent(time: since, kind: nowOn ? .outputOn : .outputOff)
                }
                pendingOn = s.time
                return nil
            }
            pendingOn = nil
            if nowCC != cc {
                if let since = pendingCC {
                    (cc, pendingCC) = (nowCC, nil)
                    return TimelineEvent(time: since, kind: nowCC ? .currentLimit : .voltageHeld)
                }
                pendingCC = s.time
                return nil
            }
            pendingCC = nil
            return nil
        }
    }

    // MARK: Looking up

    /// Index of the first reading at or after `time` (count if there is none).
    func index(atOrAfter time: Double) -> Int {
        var lo = 0, hi = samples.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if samples[mid].time < time { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// The readings from `start` to `end` inclusive (nil: open-ended).
    func range(from start: Double?, to end: Double?) -> Range<Int> {
        let lo = start.map { index(atOrAfter: $0) } ?? 0
        var hi = samples.count
        if let end {
            hi = index(atOrAfter: end)
            if hi < samples.count, samples[hi].time == end { hi += 1 }
        }
        return lo < hi ? lo..<hi : lo..<lo
    }

    /// The reading closest in time to `time`.
    func nearest(to time: Double) -> Sample? {
        guard !samples.isEmpty else { return nil }
        let k = min(index(atOrAfter: time), samples.count - 1)
        if k > 0, time - samples[k - 1].time < samples[k].time - time { return samples[k - 1] }
        return samples[k]
    }

    /// A copy of some readings, for work off the main thread (export, statistics on a long range).
    func copy(_ range: Range<Int>) -> ContiguousArray<Sample> { ContiguousArray(samples[range]) }

    // MARK: Chart points

    /// The chart line between two moments (nil: open-ended): readings averaged per slot on the
    /// clock grid, with one slot either side so the line runs to the edges. `slot` is taken from
    /// `slotLadder` (the next width up if it isn't on it). Power is averaged per reading, not
    /// computed from the averaged volts and amps.
    func points(from start: Double?, to end: Double?, slot requested: Double) -> [ChartPoint] {
        guard let firstTime = samples.first?.time, let lastTime = samples.last?.time else { return [] }
        let slot = Self.slotLadder.first { $0 >= requested - 1e-9 } ?? Self.slotLadder[Self.slotLadder.count - 1]
        // The widest cached level that divides the slot.
        let level = levels.last { $0.width <= slot && abs((slot / $0.width).rounded() * $0.width - slot) < 1e-9 } ?? levels[0]
        let per = Int((slot / level.width).rounded())
        let from = max(start ?? firstTime, firstTime) - slot
        let to = min(end ?? lastTime, lastTime) + slot
        guard from <= to else { return [] }
        let firstSlot = Int((from / slot).rounded(.down)), lastSlot = Int((to / slot).rounded(.down))
        var out: [ChartPoint] = []
        out.reserveCapacity(max(0, lastSlot - firstSlot + 1))
        for k in firstSlot...lastSlot {
            guard let sum = level.sum(slots: (k * per)..<((k + 1) * per)) else { continue }
            let n = Double(sum.n)
            out.append(ChartPoint(t: Date(timeIntervalSince1970: sum.time / n), v: sum.v / n, i: sum.i / n, p: sum.p / n,
                                  gapBefore: sum.gap))
        }
        return out
    }

    /// About `points` readings between two moments, keeping each bucket's highest-current
    /// reading so short spikes stay visible. What the API's /history returns.
    func peaks(from start: Double?, to end: Double?, points: Int) -> [Sample] {
        // One reading either side, so a line through them runs to the edges.
        var r = range(from: start, to: end)
        r = max(r.lowerBound - 1, 0)..<min(r.upperBound + 1, samples.count)
        guard !r.isEmpty else { return [] }
        guard r.count > points else { return Array(samples[r]) }
        let bucket = Int((Double(r.count) / Double(points)).rounded(.up))
        var out: [Sample] = []
        out.reserveCapacity(points + 1)
        var i = r.lowerBound
        while i < r.upperBound {
            let stop = min(i + bucket, r.upperBound)
            var best = samples[i]
            for k in (i + 1)..<stop where samples[k].i > best.i { best = samples[k] }
            out.append(best)
            i = stop
        }
        return out
    }

    // MARK: Statistics

    /// Statistics over the readings from `start` to `end` (nil: open-ended); nil if there are none.
    func stats(from start: Double?, to end: Double?) -> RangeStats? {
        Self.stats(samples[range(from: start, to: end)])
    }

    /// Statistics over readings in time order. Each reading counts for the time since the one
    /// before it (as the app's Ah and Wh totals do); the time across a gap doesn't count.
    static func stats<C: RandomAccessCollection>(_ readings: C) -> RangeStats? where C.Element == Sample {
        guard let first = readings.first, let last = readings.last else { return nil }
        var r = RangeStats(start: first.time, end: last.time, count: readings.count)
        var v = Running(first.v), i = Running(first.i), p = Running(first.p)
        var previous = first
        for s in readings.dropFirst() {
            let dt = s.time - previous.time
            if s.flags.contains(.gapBefore) || dt >= SampleStore.gapSeconds {
                r.gaps += 1
            } else {
                r.duration += dt
                v.add(s.v, dt); i.add(s.i, dt); p.add(s.p, dt)
            }
            v.see(s.v); i.see(s.i); p.see(s.p)
            // The running totals only go up, except where they were reset.
            if s.flags.contains(.totalsReset) || s.ah < previous.ah {
                r.ampHours += s.ah
                r.wattHours += s.wh
            } else {
                r.ampHours += s.ah - previous.ah
                r.wattHours += s.wh - previous.wh
            }
            previous = s
        }
        r.volts = v.result; r.amps = i.result; r.watts = p.result
        return r
    }

    /// Time-weighted sums for one quantity.
    private struct Running {
        var lo: Double, hi: Double
        var sum = 0.0, squares = 0.0, time = 0.0
        let only: Double

        init(_ x: Double) { lo = x; hi = x; only = x }

        mutating func see(_ x: Double) { lo = Swift.min(lo, x); hi = Swift.max(hi, x) }

        mutating func add(_ x: Double, _ dt: Double) {
            sum += x * dt
            squares += x * x * dt
            time += dt
        }

        var result: QuantityStats {
            // A single reading (or only gaps between them): no time to weigh by.
            guard time > 0 else { return QuantityStats(min: lo, max: hi, mean: only, rms: abs(only)) }
            return QuantityStats(min: lo, max: hi, mean: sum / time, rms: (squares / time).squareRoot())
        }
    }

    // MARK: Slot cache

    private struct Level {
        struct Slot {
            var n: Int32 = 0
            var gap = false
            var offset = 0.0  // sum of (time - slot start), so averaging keeps its precision
            var v = 0.0
            var i = 0.0
            var p = 0.0
        }

        let width: Double
        /// The slot number (time / width, rounded down) of `slots[0]`.
        private(set) var base = 0
        private(set) var slots = ContiguousArray<Slot>()

        init(width: Double) { self.width = width }

        mutating func removeAll() { slots.removeAll() }

        mutating func add(_ s: Sample) {
            let k = Int((s.time / width).rounded(.down))
            if slots.isEmpty { base = k }
            guard k >= base else { return }
            // A break in the readings leaves empty slots, so a slot is found by its number.
            if k - base >= slots.count { slots.append(contentsOf: repeatElement(Slot(), count: k - base - slots.count + 1)) }
            slots[k - base].n += 1
            slots[k - base].offset += s.time - Double(k) * width
            slots[k - base].v += s.v
            slots[k - base].i += s.i
            slots[k - base].p += s.p
            if s.flags.contains(.gapBefore) { slots[k - base].gap = true }
        }

        mutating func trim(before time: Double) {
            let k = Int((time / width).rounded(.down))
            let n = min(max(k - base, 0), slots.count)
            guard n > 0 else { return }
            slots.removeFirst(n)
            base += n
            // What's left of the first slot may still hold readings that were just dropped; the
            // difference is at most one slot at the far left edge of a day-old chart.
        }

        /// The readings in slot numbers `range` taken together, or nil if there are none.
        func sum(slots range: Range<Int>) -> (n: Int, time: Double, v: Double, i: Double, p: Double, gap: Bool)? {
            let lo = max(range.lowerBound - base, 0), hi = min(range.upperBound - base, slots.count)
            guard lo < hi else { return nil }
            var n = 0, time = 0.0, v = 0.0, i = 0.0, p = 0.0, gap = false
            for k in lo..<hi where slots[k].n > 0 {
                let slot = slots[k]
                if slot.gap { gap = true }  // a break just before, or (rarely) inside, this point
                n += Int(slot.n)
                time += Double(slot.n) * Double(k + base) * width + slot.offset
                v += slot.v
                i += slot.i
                p += slot.p
            }
            return n > 0 ? (n, time, v, i, p, gap) : nil
        }
    }
}
