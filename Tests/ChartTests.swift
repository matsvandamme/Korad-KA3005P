// sources: Sources/ChartMath.swift

import Foundation

@main enum ChartTests {
    static func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }

    static func main() {
        // Round steps.
        for (span, want) in [(1.0, 0.5), (5, 2), (6, 2), (12, 5), (30, 10), (0.5, 0.2), (0.01, 0.005), (0.1, 0.05), (150, 50), (3, 1), (4, 1), (8, 2), (20, 5)] {
            check(near(ChartMath.niceStep(span: span), want), "step for \(span): \(ChartMath.niceStep(span: span)), want \(want)")
        }
        equal(ChartMath.niceStep(span: 0), 1)

        // From zero: up to the next round value at or above the highest reading.
        let zero = YScale()
        func fromZero(_ max: Double, _ minimum: Double) -> YAxis { ChartMath.axis(min: 0, max: max, scale: zero, minimumSpan: minimum) }
        var a = fromZero(5, 1)
        check(a.lower == 0 && near(a.upper, 6) && near(a.step, 2), "5 V: \(a)")
        a = fromZero(12, 1)
        check(near(a.upper, 15) && near(a.step, 5), "12 V: \(a)")
        a = fromZero(30, 1)
        check(near(a.upper, 30) && near(a.step, 10), "30 V: \(a)")
        a = fromZero(0, 1)
        check(near(a.upper, 1) && near(a.step, 0.5), "flat at 0 V: \(a)")
        a = fromZero(0, 0.01)
        check(near(a.upper, 0.01) && near(a.step, 0.005), "flat at 0 A: \(a)")
        a = fromZero(0.695, 0.01)
        check(near(a.upper, 0.8) && near(a.step, 0.2), "0.695 A: \(a)")
        equal(fromZero(5, 1).ticks.count, 4, "ticks 0 2 4 6")
        check(zip(fromZero(12, 1).ticks, [0, 5, 10, 15]).allSatisfy { near($0, $1) }, "ticks for 12 V")
        // Every reading from 0 to 31 V fits its scale, with a sensible number of lines.
        for k in 0...3100 {
            let v = Double(k) / 100
            let s = fromZero(v, 1)
            check(s.upper >= v - 1e-9 && s.ticks.count >= 2 && s.ticks.count <= 6, "scale for \(v) V: \(s)")
        }

        // Fit to data: around the readings, never below zero.
        var fit = YScale()
        fit.mode = .fitData
        a = ChartMath.axis(min: 11.9, max: 12.1, scale: fit, minimumSpan: 1)
        check(a.lower <= 11.9 && a.upper >= 12.1 && a.upper - a.lower <= 2 && a.lower > 10, "around 12 V: \(a)")
        a = ChartMath.axis(min: 12, max: 12, scale: fit, minimumSpan: 1)
        check(a.lower < 12 && a.upper > 12 && a.upper - a.lower <= 2, "a flat 12 V: \(a)")
        a = ChartMath.axis(min: 0, max: 0.02, scale: fit, minimumSpan: 0.01)
        check(a.lower == 0 && a.upper >= 0.02, "near zero stays at zero: \(a)")
        a = ChartMath.axis(min: 0, max: 0, scale: fit, minimumSpan: 1)
        check(a.lower == 0 && a.upper >= 1, "nothing but zero: \(a)")
        for (lo, hi) in [(3.3, 12.0), (0.1, 0.5), (4.99, 5.01), (0.0, 30.0), (24.0, 24.5)] {
            let s = ChartMath.axis(min: lo, max: hi, scale: fit, minimumSpan: 0.01)
            check(s.lower <= lo + 1e-9 && s.upper >= hi - 1e-9 && s.lower >= 0 && s.ticks.count >= 2 && s.ticks.count <= 7, "fit \(lo)…\(hi): \(s)")
        }

        // A fixed range is used as given, whatever the readings.
        let fixed = YScale(mode: .fixed, fixedLower: 2, fixedUpper: 4)
        a = ChartMath.axis(min: 0, max: 30, scale: fixed, minimumSpan: 1)
        check(a.lower == 2 && a.upper == 4 && near(a.step, 0.5), "fixed: \(a)")
        check(YAxis(lower: 0, upper: 10, step: 5).contains(YAxis(lower: 0, upper: 6, step: 2)), "6 fits in 10")
        check(!YAxis(lower: 0, upper: 6, step: 2).contains(YAxis(lower: 0, upper: 10, step: 5)), "10 doesn't fit in 6")

        // Time marks, live: counted back from now.
        var t = TimeAxis(start: 1000, end: 1300, live: true)
        equal(t.step, 60)
        equal(t.marks(), [1300, 1240, 1180, 1120, 1060, 1000])
        equal(t.marks().map(t.label), ["now", "−1 min", "−2 min", "−3 min", "−4 min", "−5 min"])
        t = TimeAxis(start: 0, end: 60, live: true)
        equal(t.step, 10)
        equal(t.marks().count, 7)
        equal(t.label(30), "−30 s")
        t = TimeAxis(start: 0, end: 86_400, live: true)
        equal(t.step, 14_400)
        equal(t.label(86_400 - 14_400), "−4 h")
        equal(TimeAxis.ago(5400), "−1 h 30 min")
        equal(TimeAxis.ago(98), "−1 min 38 s")
        equal(TimeAxis.ago(0.2), "now")
        t = TimeAxis(start: 0, end: 10, live: true)
        equal(t.step, 2, "a ten-second view gets a mark every two seconds")
        // Never more than seven marks, at any width from ten seconds to a day.
        var span = 10.0
        while span <= 86_400 {
            let axis = TimeAxis(start: 5000, end: 5000 + span, live: true)
            check(axis.marks().count >= 2 && axis.marks().count <= 7, "\(span) s: \(axis.marks().count) marks")
            span *= 1.07
        }

        // Looking back: round clock times, in local time.
        t = TimeAxis(start: 1010, end: 1310, live: false)
        equal(t.marks(), [1020, 1080, 1140, 1200, 1260], "round minutes")
        // Four-hour marks in a zone one hour ahead of UTC fall on local 00:00, 04:00 …
        t = TimeAxis(start: 0, end: 86_400, live: false)
        let local = t.marks(utcOffset: 3600).map { ($0 + 3600).truncatingRemainder(dividingBy: 14_400) }
        check(local.allSatisfy { near($0, 0) }, "local four-hour marks: \(t.marks(utcOffset: 3600))")
        check(t.marks(utcOffset: 3600).allSatisfy { $0 >= 0 && $0 <= 86_400 }, "inside the view")
        let label = TimeAxis(start: 0, end: 7200, live: false).label(3600)
        check(label.count == 5 && label.hasSuffix(":00"), "hours and two-digit minutes: \(label)")
        // Longer than a day (a recording of a long log): steps of days, labelled with the day.
        for (days, want) in [(2.0, 28_800.0), (3, 86_400), (6, 86_400), (7, 172_800), (30, 604_800), (60, 1_209_600), (150, 2_592_000), (400, 2_592_000)] {
            equal(TimeAxis(start: 0, end: days * 86_400, live: false).step, want, "step for \(days) days:")
        }
        let week = TimeAxis(start: 1_796_000_000, end: 1_796_000_000 + 6 * 86_400, live: false)
        let offset = Double(TimeZone.current.secondsFromGMT(for: Date(timeIntervalSince1970: 1_796_000_000)))
        let days = week.marks(utcOffset: offset)
        check(days.count >= 5 && days.count <= 7, "a mark per day: \(days.count)")
        check(days.allSatisfy { !week.label($0).contains(":") }, "days are labelled with the date: \(days.map(week.label))")
        // Within a day, midnight says which day begins; other marks are clock times.
        let night = TimeAxis(start: days[0] - 7200, end: days[0] + 7200, live: false)
        check(!night.label(days[0]).contains(":"), "midnight is labelled with the date: \(night.label(days[0]))")
        check(night.label(days[0] + 3600).contains(":"), "an hour later with the time: \(night.label(days[0] + 3600))")

        let seconds = TimeAxis(start: 0, end: 60, live: false).label(30)
        check(seconds.count == 8 && seconds.hasSuffix(":30"), "with seconds when zoomed in: \(seconds)")
        check(TimeAxis(start: 5, end: 5, live: true).marks().isEmpty, "an empty view has no marks")
        finish("ChartTests")
    }
}
