// One reading as kept in the chart history. Foundation only, so the tests can compile it alone.

import Foundation

struct Sample {
    let t: Date
    let v: Double
    let i: Double
    // For the chart's hover readout: mode and running totals at that moment.
    var mode = ""  // "CV", "CC" or "OFF"
    var ah = 0.0
    var wh = 0.0
    var p: Double { v * i }
}
