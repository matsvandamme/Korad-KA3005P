// The arithmetic behind the charts: where the scale marks go and what they say. Foundation
// only, so the tests can compile it alone.

import Foundation

/// How a chart's vertical scale is chosen.
struct YScale: Codable, Equatable {
    enum Mode: String, Codable, CaseIterable {
        /// From zero up to the highest value in view.
        case fromZero
        /// Around the values in view, with a little room above and below.
        case fitData
        /// A range you set.
        case fixed
    }

    var mode = Mode.fromZero
    var fixedLower = 0.0
    var fixedUpper = 1.0
}

/// A vertical scale: its ends and the values that get a grid line and a label.
struct YAxis: Equatable {
    var lower = 0.0
    var upper = 1.0
    var step = 0.5
    var ticks: [Double] { stride(from: 0, through: (upper - lower) / step + 1e-9, by: 1).map { lower + $0 * step } }

    /// True if `other` fits inside this scale: nothing to grow for.
    func contains(_ other: YAxis) -> Bool { other.lower >= lower - 1e-12 && other.upper <= upper + 1e-12 }
}

enum ChartMath {
    /// A round step (1, 2 or 5 times a power of ten) that divides `span` into at most
    /// `intervals` parts.
    static func niceStep(span: Double, intervals: Int = 4) -> Double {
        guard span > 0, span.isFinite else { return 1 }
        let raw = span / Double(max(intervals, 1))
        let magnitude = pow(10, floor(log10(raw)))
        let n = raw / magnitude
        // The small allowances keep 0.5 / 5 from landing just above 1 and picking a step of 2.
        return (n <= 1 + 1e-9 ? 1 : (n <= 2 + 1e-9 ? 2 : (n <= 5 + 1e-9 ? 5 : 10))) * magnitude
    }

    /// The scale for values from `min` to `max` (the lowest and highest in view; equal or
    /// reversed if there are none). `minimumSpan` keeps a flat trace from getting a scale of
    /// zero height: 1 V, 0.01 A, 0.1 W.
    static func axis(min: Double, max: Double, scale: YScale, minimumSpan: Double) -> YAxis {
        switch scale.mode {
        case .fixed:
            let lower = Swift.min(scale.fixedLower, scale.fixedUpper)
            let upper = Swift.max(Swift.max(scale.fixedLower, scale.fixedUpper), lower + minimumSpan / 100)
            return YAxis(lower: lower, upper: upper, step: niceStep(span: upper - lower))
        case .fromZero:
            let top = Swift.max(max, minimumSpan)
            let step = niceStep(span: top)
            return YAxis(lower: 0, upper: (top / step - 1e-9).rounded(.up) * step, step: step)
        case .fitData:
            let lo = Swift.min(min, max), hi = Swift.max(min, max)
            // A flat trace sits in the middle of the minimum span.
            let span = Swift.max(hi - lo, minimumSpan)
            let middle = (lo + hi) / 2
            let pad = span * 0.08
            let step = niceStep(span: span + 2 * pad)
            var lower = ((middle - span / 2 - pad) / step + 1e-9).rounded(.down) * step
            var upper = ((middle + span / 2 + pad) / step - 1e-9).rounded(.up) * step
            if lower < 0 {  // readings are never negative
                upper -= lower
                lower = 0
            }
            return YAxis(lower: lower, upper: upper, step: step)
        }
    }
}

/// The time scale of the charts. Live, it ends at now with marks counted back from it ("now",
/// "−10 s", "−1 min" …); looking back, it shows clock times at round steps. The step is the
/// smallest that gives at most six intervals, so the marks never squeeze together.
struct TimeAxis: Equatable {
    let start: Double  // seconds since 1970
    let end: Double
    let live: Bool
    let step: Double

    /// Up to 30 days: a log can run for weeks, and opens as a recording.
    static let steps: [Double] = [1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200, 14_400, 28_800, 86_400,
                                  172_800, 604_800, 1_209_600, 2_592_000]

    init(start: Double, end: Double, live: Bool) {
        self.start = start
        self.end = end
        self.live = live
        let span = end - start
        step = Self.steps.first { span / $0 <= 6 } ?? Self.steps[Self.steps.count - 1]
    }

    /// The marked moments. `utcOffset`: the time zone's offset in seconds, so that clock-time
    /// marks fall on round local times (midnight, 04:00 …), not round UTC times.
    func marks(utcOffset: Double = 0) -> [Double] {
        guard end > start else { return [] }
        if live {
            return stride(from: 0, through: (end - start) / step + 1e-6, by: 1).map { end - $0 * step }
        }
        let first = ((start + utcOffset) / step - 1e-9).rounded(.up) * step - utcOffset
        return Array(stride(from: first, through: end + 1e-6, by: step))
    }

    func label(_ time: Double) -> String {
        if live { return Self.ago(end - time) }
        let date = Date(timeIntervalSince1970: time)
        if step < 60 { return date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits)) }
        // Midnight says which day begins, and so does every mark once they are days apart.
        let clock = Calendar.current.dateComponents([.hour, .minute], from: date)
        if step >= 86_400 || (clock.hour == 0 && clock.minute == 0) { return date.formatted(.dateTime.day().month(.abbreviated)) }
        return date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    }

    /// "now", "−10 s", "−5 min", "−2 h", "−1 h 30 min".
    static func ago(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        switch s {
        case ...0: return "now"
        case ..<60: return "−\(s) s"
        case ..<3600: return s % 60 == 0 ? "−\(s / 60) min" : "−\(s / 60) min \(s % 60) s"
        default: return s % 3600 == 0 ? "−\(s / 3600) h" : "−\(s / 3600) h \(s % 3600 / 60) min"
        }
    }
}
