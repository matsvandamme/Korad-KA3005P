// Numbers in the interface always use a decimal point, whatever the Mac's region, like the
// supply's own display. (String(format:) without a locale already does; .formatted() doesn't.)
// Dates and clock times stay regional. Foundation only, so the tests can compile this alone.

import Foundation

/// The quantities the app shows, each always with the same number of decimals: the supply
/// reports hundredths of a volt and thousandths of an amp.
enum Quantity {
    case volts, amps, watts, ampHours, wattHours

    var unit: String {
        switch self {
        case .volts: return "V"
        case .amps: return "A"
        case .watts: return "W"
        case .ampHours: return "Ah"
        case .wattHours: return "Wh"
        }
    }

    var decimals: Int {
        switch self {
        case .volts, .watts: return 2
        case .amps: return 3
        case .ampHours, .wattHours: return 4
        }
    }
}

enum Fmt {
    /// A reading with its unit: "12.00 V", "0.695 A", "8.34 W", "0.0279 Ah".
    static func value(_ x: Double, _ q: Quantity, unit: Bool = true) -> String {
        let number = String(format: "%.*f", q.decimals, x)
        return unit ? number + " " + q.unit : number
    }

    /// A value for a text field: up to `maxDecimals` decimals, no trailing zeros ("0.5", "12").
    static func field(_ x: Double, maxDecimals: Int) -> String {
        var s = String(format: "%.*f", max(0, maxDecimals), x)
        if s.contains(".") {
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
        }
        return s == "-0" ? "0" : s
    }

    /// A scale label: about `digits` significant digits, no trailing zeros ("0.005", "12.5", "150").
    static func axis(_ x: Double, digits: Int = 3) -> String {
        guard x != 0, x.isFinite else { return "0" }
        let magnitude = Int(floor(log10(abs(x))))
        return field(x, maxDecimals: min(max(digits - 1 - magnitude, 0), 6))
    }

    /// Energy in joules, from watt-hours (1 Wh is 3600 J): "121.0 J", "12.35 kJ", "13.00 MJ".
    /// Unlike the other quantities this one changes its unit as it grows: a second at a few
    /// milliamps and a day at full power are seven orders of magnitude apart.
    static func joules(wattHours: Double) -> String {
        let j = wattHours * 3600
        if abs(j) < 9999.95 { return String(format: "%.1f J", j) }
        if abs(j) < 9_999_995 { return String(format: "%.2f kJ", j / 1000) }
        return String(format: "%.2f MJ", j / 1_000_000)
    }

    /// Energy both ways: "0.0336 Wh · 121.0 J".
    static func energy(wattHours: Double) -> String {
        value(wattHours, .wattHours) + " · " + joules(wattHours: wattHours)
    }

    /// A measured length of time: "0.6 s", "12.4 s", "2 min 5 s", "1 h 12 min".
    static func duration(_ seconds: Double) -> String {
        let s = max(seconds, 0)
        if s < 59.95 { return String(format: "%.1f s", s) }
        let whole = Int(s.rounded())
        if whole < 3600 { return whole % 60 == 0 ? "\(whole / 60) min" : "\(whole / 60) min \(whole % 60) s" }
        let minutes = Int((s / 60).rounded())
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }

    /// A list typed as "1.8 3.3 5": spaces or semicolons between the values, each of which may
    /// use a point or a comma. Nil if a value can't be read, isn't above 0 and at most `limit`,
    /// or there are none or more than `most`. The result is sorted, without repeats.
    static func values(_ text: String, limit: Double, most: Int) -> [Double]? {
        var out: [Double] = []
        for part in text.split(whereSeparator: { $0 == " " || $0 == ";" || $0 == "\t" }) {
            guard let v = parse(String(part)), v > 0, v <= limit else { return nil }
            if !out.contains(v) { out.append(v) }
        }
        guard !out.isEmpty, out.count <= most else { return nil }
        return out.sorted()
    }

    /// Typed input: digits with at most one decimal point or comma ("0,5" and "0.5" are both a
    /// half). No sign, exponent or thousands separators: "1,234.5" is refused, not guessed at.
    static func parse(_ text: String) -> Double? {
        let s = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        var digits = 0, points = 0
        for c in s.unicodeScalars {
            switch c {
            case "0"..."9": digits += 1
            case ".": points += 1
            default: return nil
            }
        }
        guard digits > 0, points <= 1 else { return nil }
        return Double(s)
    }
}
