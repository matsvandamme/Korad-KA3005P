// sources: Sources/Sample.swift Sources/SampleStore.swift

import Foundation

@main enum StoreTests {
    static let t0 = 1_796_600_000.0

    /// A deterministic pseudo-random stream.
    struct Rng {
        var state: UInt64 = 42
        mutating func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(1 << 53)
        }
    }

    /// Readings like the app's: about 0.15 s apart with jitter, steps and bursts, and a few breaks.
    static func readings(_ n: Int, breaks: Set<Int> = []) -> [Sample] {
        var rng = Rng()
        var t = t0, ah = 0.0, wh = 0.0
        var out: [Sample] = []
        for k in 0..<n {
            let dt = breaks.contains(k) ? 40 + rng.next() * 100 : 0.14 + rng.next() * 0.02
            t += dt
            let on = (k / 900) % 5 != 4
            let v = on ? [3.3, 5, 9, 12][(k / 700) % 4] + (rng.next() < 0.1 ? 0.01 : 0) : 0
            let i = on ? ((k % 27 < 4 ? 0.48 : 0.12) + rng.next() * 0.004).rounded(toPlaces: 3) : 0
            if on, out.last?.on == true, dt < 5 { ah += i * dt / 3600; wh += v * i * dt / 3600 }
            out.append(Sample(t: Date(timeIntervalSince1970: t), v: v, i: i, vset: 12, iset: 1, on: on, cc: k % 27 < 4, ah: ah, wh: wh))
        }
        return out
    }

    /// The straightforward way to make chart points: group every reading by its slot number.
    static func reference(_ samples: ContiguousArray<Sample>, from: Double?, to: Double?, slot: Double) -> [ChartPoint] {
        guard let first = samples.first, let last = samples.last else { return [] }
        let lo = Int(((max(from ?? first.time, first.time) - slot) / slot).rounded(.down))
        let hi = Int(((min(to ?? last.time, last.time) + slot) / slot).rounded(.down))
        var groups: [Int: [Sample]] = [:]
        for s in samples { groups[Int((s.time / slot).rounded(.down)), default: []].append(s) }
        return groups.keys.sorted().filter { $0 >= lo && $0 <= hi }.map { k in
            let g = groups[k]!, n = Double(g.count)
            return ChartPoint(t: Date(timeIntervalSince1970: g.map(\.time).reduce(0, +) / n), v: g.map(\.v).reduce(0, +) / n,
                              i: g.map(\.i).reduce(0, +) / n, p: g.map(\.p).reduce(0, +) / n,
                              gapBefore: g.contains { $0.flags.contains(.gapBefore) })
        }
    }

    static func close(_ a: [ChartPoint], _ b: [ChartPoint]) -> String? {
        guard a.count == b.count else { return "\(a.count) points, want \(b.count)" }
        for (x, y) in zip(a, b) {
            if abs(x.t.timeIntervalSince(y.t)) > 1e-5 || abs(x.v - y.v) > 1e-9 || abs(x.i - y.i) > 1e-9 || abs(x.p - y.p) > 1e-9
                || x.gapBefore != y.gapBefore { return "point at \(y.t.timeIntervalSince1970 - t0): \(x) want \(y)" }
        }
        return nil
    }

    static func main() {
        // A reading is 40 bytes and keeps the supply's values exactly.
        equal(MemoryLayout<Sample>.stride, 40, "bytes per reading")
        let s = Sample(t: Date(timeIntervalSince1970: t0), v: 12.35, i: 0.695, vset: 30, iset: 5.1, on: true, cc: true, ah: 1.5, wh: 2.5)
        equal(s.v, 12.35); equal(s.i, 0.695); equal(s.vset, 30); equal(s.iset, 5.1); equal(s.mode, "CC")
        equal(s.p, 12.35 * 0.695); equal(s.time, t0)
        equal(Sample(t: Date(), v: 5, i: 1, on: false, cc: true).mode, "OFF")
        equal(Sample(t: Date(), v: 5, i: 1, on: true).mode, "CV")
        for k in 0...3100 { check(Sample(t: Date(), v: Double(k) / 100, i: 0, on: true).v == Double(String(format: "%.2f", Double(k) / 100))!, "volts \(k)") }
        for k in 0...5100 { check(Sample(t: Date(), v: 0, i: Double(k) / 1000, on: true).i == Double(String(format: "%.3f", Double(k) / 1000))!, "amps \(k)") }

        // Slot widths: about 600 points across, from a fixed ladder.
        equal(SampleStore.slotWidth(forSpan: 60), 0.5)
        equal(SampleStore.slotWidth(forSpan: 300), 0.5)
        equal(SampleStore.slotWidth(forSpan: 1800), 5)
        equal(SampleStore.slotWidth(forSpan: 7200), 15)
        equal(SampleStore.slotWidth(forSpan: 86_400), 150)
        equal(SampleStore.slotWidth(forSpan: 10), 0.5)

        // Chart points equal the straightforward grouping, at every slot width and for views
        // that start or end anywhere, across breaks in the readings.
        let data = readings(40_000, breaks: [5_000, 5_001, 17_777, 30_000])
        let store = SampleStore()
        for r in data { store.append(r) }
        equal(store.count, data.count)
        let end = store.last!.time
        for slot in SampleStore.slotLadder {
            for (from, to) in [(nil, nil), (end - 60, nil), (end - 3000, end - 1200), (t0 + 700.3, t0 + 912.7), (t0 - 500, t0 + 30), (end - 1, end + 500)] as [(Double?, Double?)] {
                let got = store.points(from: from, to: to, slot: slot)
                if let problem = close(got, reference(store.samples, from: from, to: to, slot: slot)) {
                    check(false, "slot \(slot), \(String(describing: from)) to \(String(describing: to)): \(problem)")
                } else {
                    check(true, "")
                }
            }
        }
        check(store.points(from: end + 1000, to: end + 2000, slot: 0.5).isEmpty, "nothing after the last reading")
        // A width that isn't on the ladder uses the next one up.
        check(close(store.points(from: nil, to: nil, slot: 7), reference(store.samples, from: nil, to: nil, slot: 10)) == nil, "off-ladder width")

        // Breaks: flagged on the reading after each, and on the chart point that holds it.
        let flagged = store.samples.indices.filter { store.samples[$0].flags.contains(.gapBefore) }
        equal(flagged, [0, 5_000, 5_001, 17_777, 30_000], "gap flags")
        equal(store.points(from: nil, to: nil, slot: 0.5).filter(\.gapBefore).count, 5, "gap points")

        // The line keeps its shape as readings arrive: points already drawn don't change.
        let live = SampleStore()
        var before: [Double: ChartPoint] = [:]
        var changed = 0, compared = 0
        for (k, r) in readings(6_000).enumerated() {
            live.append(r)
            guard k > 4_000, k % 3 == 0 else { continue }
            let pts = live.points(from: live.last!.time - 300, to: nil, slot: 0.5)
            var now: [Double: ChartPoint] = [:]
            for p in pts.dropLast() { now[(p.t.timeIntervalSince1970 / 0.5).rounded(.down)] = p }  // all but the slot still filling
            for (key, p) in now { if let q = before[key] { compared += 1; if q != p { changed += 1 } } }
            before = now
        }
        check(compared > 100_000 && changed == 0, "\(changed) of \(compared) drawn points changed")

        // Looking up.
        equal(store.index(atOrAfter: t0 - 1), 0)
        equal(store.index(atOrAfter: end + 1), store.count)
        let mid = store.samples[12_345]
        equal(store.index(atOrAfter: mid.time), 12_345)
        equal(store.nearest(to: mid.time + 0.01)?.time, mid.time)
        equal(store.nearest(to: t0 - 100)?.time, store.first?.time)
        equal(store.nearest(to: end + 100)?.time, end)
        equal(store.range(from: mid.time, to: store.samples[12_350].time), 12_345..<12_351, "inclusive range")
        check(store.range(from: end + 1, to: end + 2).isEmpty, "empty range")

        // /history's thinning: the highest-current reading of each bucket, as before.
        let peaks = store.peaks(from: end - 600, to: nil, points: 500)
        check(peaks.count <= 501 && peaks.count >= 400, "about 500 peaks: \(peaks.count)")
        let r = store.range(from: end - 600, to: nil)
        let slice = Array(store.samples[(r.lowerBound - 1)..<r.upperBound])
        let bucket = Int((Double(slice.count) / 500).rounded(.up))
        var want: [Sample] = []
        var i = 0
        while i < slice.count { want.append(slice[i..<min(i + bucket, slice.count)].max { $0.i < $1.i }!); i += bucket }
        check(peaks == want, "peaks as 2.10 picked them")
        equal(store.peaks(from: end - 5, to: nil, points: 500).count, store.range(from: end - 5, to: nil).count + 1, "a short window isn't thinned")

        // Statistics.
        let flat = SampleStore()
        for k in 0..<100 { flat.append(Sample(t: Date(timeIntervalSince1970: t0 + Double(k) * 0.15), v: 5, i: 0.5, on: true, ah: Double(k) * 0.5 * 0.15 / 3600, wh: Double(k) * 2.5 * 0.15 / 3600)) }
        var st = flat.stats(from: nil, to: nil)!
        equal(st.count, 100); equal(st.gaps, 0)
        check(abs(st.duration - 99 * 0.15) < 1e-6, "duration \(st.duration)")
        check(abs(st.volts.mean - 5) < 1e-12 && st.volts.min == 5 && st.volts.max == 5 && abs(st.volts.rms - 5) < 1e-12, "flat volts \(st.volts)")
        check(abs(st.watts.mean - 2.5) < 1e-12, "flat watts")
        check(abs(st.ampHours - 99 * 0.5 * 0.15 / 3600) < 1e-12 && abs(st.wattHours - 99 * 2.5 * 0.15 / 3600) < 1e-12, "flat totals")
        // A ramp 0 → 10 V over 100 s: mean 5 (each reading counts for the time before it, so a
        // touch above), rms 10/√3.
        let ramp = SampleStore()
        for k in 0...1000 { ramp.append(Sample(t: Date(timeIntervalSince1970: t0 + Double(k) * 0.1), v: Double(k) / 100, i: 1, on: true)) }
        st = ramp.stats(from: nil, to: nil)!
        check(abs(st.volts.mean - 5.005) < 1e-9, "ramp mean \(st.volts.mean)")
        check(abs(st.volts.rms - 10 / 3.0.squareRoot()) < 0.01, "ramp rms \(st.volts.rms)")
        equal(st.volts.min, 0); equal(st.volts.max, 10); equal(st.volts.peakToPeak, 10)
        check(abs(st.watts.mean - st.volts.mean) < 1e-9, "watts follow volts at 1 A")
        // Unevenly spaced readings are weighed by time: 1 V for 1 s, then 3 V for 9 s.
        let uneven = SampleStore()
        for (t, v) in [(0.0, 1.0), (1, 1), (1.5, 3), (1.9, 3), (1.95, 3), (1.99, 3), (1.999, 3)] {
            uneven.append(Sample(t: Date(timeIntervalSince1970: t0 + t), v: v, i: 0, on: true))
        }
        st = uneven.stats(from: nil, to: nil)!
        // (Times this large resolve to about a quarter of a microsecond, hence the tolerance.)
        check(abs(st.volts.mean - (1 * 1 + 3 * 0.999) / 1.999) < 1e-6, "time-weighted mean \(st.volts.mean)")
        // On the app-like data: the totals over any stretch are the difference of the running
        // totals, gaps are counted and their time left out.
        st = store.stats(from: nil, to: nil)!
        check(abs(st.ampHours - store.last!.ah) < 1e-9 && abs(st.wattHours - store.last!.wh) < 1e-9, "totals \(st.ampHours) vs \(store.last!.ah)")
        equal(st.gaps, 4)
        check(st.duration < st.end - st.start - 4 * 40 && st.duration > 40_000 * 0.14 * 0.99, "duration without gaps: \(st.duration)")
        let a = store.samples[2_000], b = store.samples[4_000]
        st = store.stats(from: a.time, to: b.time)!
        equal(st.count, 2_001); equal(st.gaps, 0)
        check(abs(st.ampHours - (b.ah - a.ah)) < 1e-12, "a stretch's Ah")
        check(st.amps.min >= 0 && st.amps.max <= 0.49 && st.amps.mean > st.amps.min && st.amps.mean < st.amps.max, "amps \(st.amps)")
        // A reset in the middle: what ran up before plus what ran up after.
        let reset = SampleStore()
        for k in 0..<10 { reset.append(Sample(t: Date(timeIntervalSince1970: t0 + Double(k)), v: 1, i: 1, on: true, ah: Double(k < 5 ? k : k - 5) * 0.1, flags: k == 5 ? .totalsReset : [])) }
        check(abs(reset.stats(from: nil, to: nil)!.ampHours - 0.8) < 1e-12, "across a reset: \(reset.stats(from: nil, to: nil)!.ampHours)")
        check(store.stats(from: end + 1, to: nil) == nil, "no readings, no statistics")
        st = flat.stats(from: t0, to: t0)!
        equal(st.count, 1); equal(st.volts.mean, 5); equal(st.duration, 0)

        // The clock: a small step back keeps the order; set back by more, later readings go.
        let clock = SampleStore()
        for k in 0..<100 { clock.append(Sample(t: Date(timeIntervalSince1970: t0 + Double(k)), v: 1, i: 0, on: true)) }
        clock.append(Sample(t: Date(timeIntervalSince1970: t0 + 98.5), v: 2, i: 0, on: true))
        equal(clock.count, 101)
        check(clock.last!.time > t0 + 99 && clock.last!.time < t0 + 99.01, "nudged after the last reading")
        clock.append(Sample(t: Date(timeIntervalSince1970: t0 + 50.5), v: 3, i: 0, on: true))
        equal(clock.count, 52, "readings stamped after the new time are dropped")
        check(clock.last!.flags.contains(.gapBefore), "a break is marked there")
        check(zip(clock.samples, clock.samples.dropFirst()).allSatisfy { $0.time < $1.time }, "still in order")
        check(close(clock.points(from: nil, to: nil, slot: 5), reference(clock.samples, from: nil, to: nil, slot: 5)) == nil, "points after the clock change")

        // Replacing and clearing.
        clock.replaceAll(ContiguousArray(data.prefix(1000)))
        equal(clock.count, 1000)
        check(close(clock.points(from: nil, to: nil, slot: 1), reference(clock.samples, from: nil, to: nil, slot: 1)) == nil, "points after replaceAll")
        clock.removeAll()
        check(clock.isEmpty && clock.points(from: nil, to: nil, slot: 0.5).isEmpty && clock.stats(from: nil, to: nil) == nil, "empty after removeAll")

        // Events: output on and off and the start of current limiting, each once the change shows
        // on two readings in a row and dated at the first of them.
        let ev = SampleStore()
        var et = t0
        func feed(_ on: Bool, _ cc: Bool, _ n: Int = 1, gap: Double = 0.15) {
            for _ in 0..<n { et += gap; ev.append(Sample(t: Date(timeIntervalSince1970: et), v: on ? 5 : 0, i: on ? 0.5 : 0, on: on, cc: cc)) }
        }
        feed(false, false, 5)
        let onAt = et + 0.15
        feed(true, false, 5)
        feed(true, true, 1)   // a single odd reading: not a change
        feed(true, false, 3)
        let ccAt = et + 0.15
        feed(true, true, 4)
        let cvAt = et + 0.15
        feed(true, false, 4)
        feed(false, false, 1) // a single off reading: not a change
        feed(true, false, 3)
        let offAt = et + 0.15
        feed(false, false, 4)
        equal(ev.events.map(\.kind), [.outputOn, .currentLimit, .voltageHeld, .outputOff], "event kinds")
        check(zip(ev.events.map(\.time), [onAt, ccAt, cvAt, offAt]).allSatisfy { abs($0 - $1) < 1e-6 }, "event times \(ev.events.map { $0.time - t0 })")
        // Coming on already limiting is one event, and going off from CC is too.
        feed(true, true, 3)
        feed(false, false, 3)
        equal(ev.events.suffix(2).map(\.kind), [.outputOn, .outputOff], "on in CC, then off")
        // After a break the state is taken as found: no event for a change nobody saw.
        let count = ev.events.count
        feed(true, false, 1, gap: 60)
        feed(true, false, 3)
        equal(ev.events.count, count, "no event across a break")
        // A cut-off the app reports sits in time order, and events can be asked for by time.
        ev.addCutOff(at: ccAt + 0.01, text: "Timer")
        equal(ev.events.map(\.kind).prefix(3), [.outputOn, .currentLimit, .cutOff], "cut-off in order")
        equal(ev.events(from: ccAt - 0.01, to: cvAt + 0.01).map(\.kind), [.currentLimit, .cutOff, .voltageHeld], "events in a range")
        check(ev.events(from: et + 100, to: et + 200).isEmpty, "none later")
        // Rebuilt the same from the readings (as when a recording is opened); cleared with them.
        let kinds = ev.events.map(\.kind), generation = ev.generation
        ev.replaceAll(ev.samples)
        equal(ev.events.map(\.kind), kinds.filter { $0 != .cutOff }, "events rebuilt from the readings")
        check(ev.generation != generation, "replacing readings is noticed")
        ev.removeAll()
        check(ev.events.isEmpty, "no events without readings")

        // 26 hours of readings: only the last 24 hours (and a bit, trimmed in batches) are kept,
        // and the chart points are still right.
        let long = SampleStore()
        var appendTime = 0.0
        let total = Int(26 * 3600 / 0.15)
        var rng = Rng()
        var t = t0
        let start = Date()
        for k in 0..<total {
            t += 0.15
            long.append(Sample(t: Date(timeIntervalSince1970: t), v: [3.3, 5, 9, 12][(k / 4000) % 4], i: 0.1 + rng.next() * 0.4, on: true))
        }
        appendTime = Date().timeIntervalSince(start)
        let kept = long.last!.time - long.first!.time
        check(kept >= 24 * 3600 - 1 && kept <= 24 * 3600 + 601, "kept \(kept / 3600) h")
        check(long.first!.flags.contains(.gapBefore), "the oldest reading starts the history")
        let dayEnd = long.last!.time
        // Away from the very oldest slot (which may be part-trimmed), points match the reference.
        for (span, slot) in [(300.0, 0.5), (7200, 15), (80_000, 150)] {
            let got = long.points(from: dayEnd - span, to: nil, slot: slot)
            check(close(got, reference(long.samples, from: dayEnd - span, to: nil, slot: slot)) == nil, "day store, \(span) s view")
        }
        var q = Date()
        var n = 0
        for _ in 0..<200 { n += long.points(from: nil, to: nil, slot: 150).count }
        let fullView = Date().timeIntervalSince(q) / 200
        q = Date()
        for _ in 0..<200 { n += long.points(from: dayEnd - 300, to: nil, slot: 0.5).count }
        let liveView = Date().timeIntervalSince(q) / 200
        q = Date()
        let dayStats = long.stats(from: nil, to: nil)!
        let statsTime = Date().timeIntervalSince(q)
        print(String(format: "  %d readings kept (%.0f MB); append %.0f ns each; points: 24 h view %.3f ms, 5 min view %.3f ms; statistics over the day %.1f ms",
                     long.count, Double(long.count * 40) / 1e6, appendTime / Double(total) * 1e9, fullView * 1000, liveView * 1000, statsTime * 1000))
        check(fullView < 0.002 && liveView < 0.002, "a chart query takes too long")
        check(dayStats.count == long.count && n > 0, "day statistics")
        finish("StoreTests")
    }
}

extension Double {
    func rounded(toPlaces n: Int) -> Double {
        let m = pow(10, Double(n))
        return (self * m).rounded() / m
    }
}
