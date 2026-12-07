// sources: Sources/Format.swift

import Foundation

@main enum FormatTests {
    static func main() {
        // Fields: a decimal point whatever the region, no trailing zeros.
        equal(Fmt.field(0.5, maxDecimals: 3), "0.5")
        equal(Fmt.field(12, maxDecimals: 2), "12")
        equal(Fmt.field(3.3, maxDecimals: 2), "3.3")
        equal(Fmt.field(1.2345, maxDecimals: 3), "1.234")  // nearest double below 1.2345
        equal(Fmt.field(0.05, maxDecimals: 3), "0.05")
        equal(Fmt.field(0, maxDecimals: 3), "0")
        equal(Fmt.field(100, maxDecimals: 0), "100")
        equal(Fmt.field(-0.0001, maxDecimals: 2), "0")
        equal(Fmt.field(1234567.5, maxDecimals: 1), "1234567.5", "no grouping")

        // Readings with units: the same decimals for the same quantity everywhere.
        equal(Fmt.value(12, .volts), "12.00 V")
        equal(Fmt.value(0.6954, .amps), "0.695 A")
        equal(Fmt.value(8.3433, .watts), "8.34 W")
        equal(Fmt.value(0.02791, .ampHours), "0.0279 Ah")
        equal(Fmt.value(0.1071, .wattHours), "0.1071 Wh")
        equal(Fmt.value(5, .volts, unit: false), "5.00")

        // Scale labels.
        equal(Fmt.axis(0), "0")
        equal(Fmt.axis(0.5), "0.5")
        equal(Fmt.axis(0.005), "0.005")
        equal(Fmt.axis(0.0025), "0.0025")
        equal(Fmt.axis(12.5), "12.5")
        equal(Fmt.axis(150), "150")
        equal(Fmt.axis(30), "30")
        equal(Fmt.axis(0.05), "0.05")
        equal(Fmt.axis(1), "1")

        // Typed input: point or comma.
        equal(Fmt.parse("0.5"), 0.5)
        equal(Fmt.parse("0,5"), 0.5)
        equal(Fmt.parse(" 12 "), 12)
        equal(Fmt.parse("5."), 5)
        equal(Fmt.parse(".5"), 0.5)
        equal(Fmt.parse("3,30"), 3.3)
        for bad in ["", " ", ".", ",", "1,234.5", "1.2.3", "-1", "+1", "1e3", "0x10", "inf", "nan", "12V", "1 2"] {
            check(Fmt.parse(bad) == nil, "\"\(bad)\" should be refused, got \(String(describing: Fmt.parse(bad)))")
        }

        // Lists of quick values: spaces or semicolons between them, a point or comma within.
        equal(Fmt.values("1.8 3.3 5", limit: 30, most: 7), [1.8, 3.3, 5])
        equal(Fmt.values("  12;5 ;  3,3  ", limit: 30, most: 7), [3.3, 5, 12], "sorted, comma decimals")
        equal(Fmt.values("5 5 5", limit: 30, most: 7), [5], "no repeats")
        equal(Fmt.values("0.05  0.1  0.5  1  2  5", limit: 5, most: 6), [0.05, 0.1, 0.5, 1, 2, 5])
        for bad in ["", "   ", "5 x", "31", "0", "-1 5", "1 2 3 4 5 6 7 8", "1e2"] {
            check(Fmt.values(bad, limit: 30, most: 7) == nil, "\"\(bad)\" should be refused")
        }

        // Round trip: what a field shows parses back to the same value.
        for x in [0.0, 0.05, 0.1, 0.5, 1.8, 3.3, 5, 12, 24, 30, 0.001, 4.999] {
            equal(Fmt.parse(Fmt.field(x, maxDecimals: 3)), x, "round trip of \(x)")
        }
        // Joules, from watt-hours.
        for (wh, want) in [(0.0, "0.0 J"), (0.0001, "0.4 J"), (0.0336, "121.0 J"), (1.0, "3600.0 J"), (2.7777, "9999.7 J"), (2.7778, "10.00 kJ"),
                           (10.0, "36.00 kJ"), (2777.0, "9997.20 kJ"), (2778.0, "10.00 MJ"), (3600.0, "12.96 MJ")] {
            equal(Fmt.joules(wattHours: wh), want, "joules for \(wh) Wh:")
        }
        equal(Fmt.energy(wattHours: 0.0336), "0.0336 Wh · 121.0 J")

        finish("FormatTests")
    }
}
