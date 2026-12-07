// sources: Sources/Sample.swift Sources/CSV.swift

import Foundation

@main enum CSVTests {
    /// The export as it was written up to 2.9.4, to check the new writer gives the same file.
    static func reference(_ samples: [Sample]) -> String {
        guard let first = samples.first else { return "" }
        var csv = "time,elapsed_s,volts,amps,watts\n"
        for s in samples {
            csv += String(format: "%@,%.3f,%.2f,%.3f,%.3f\n",
                          ISO8601DateFormatter.string(from: s.t, timeZone: .current, formatOptions: [.withInternetDateTime, .withFractionalSeconds]),
                          s.t.timeIntervalSince(first.t), s.v, s.i, s.p)
        }
        return csv
    }

    static func samples(_ n: Int) -> [Sample] {
        let t0 = Date(timeIntervalSince1970: 1_796_600_000.123)
        return (0..<n).map { k in
            Sample(t: t0.addingTimeInterval(Double(k) * 0.15), v: Double(k % 3000) / 100, i: Double(k % 5000) / 1000, mode: "CV")
        }
    }

    static func main() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("ka3005p-csvtests-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let hidden = { try fm.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".tmp") } }

        // Same bytes as the old export, across the chunk boundary (4096 rows).
        for n in [1, 2, 4095, 4096, 4097, 10_000] {
            let url = dir.appendingPathComponent("h\(n).csv")
            let data = samples(n)
            try HistoryCSV.write(data, to: url)
            let got = try String(contentsOf: url, encoding: .utf8)
            check(got == reference(data), "\(n) rows: the file differs from the 2.9.4 format")
            equal(got.split(separator: "\n").count, n + 1, "\(n) rows plus header")
        }
        equal(try hidden().count, 0, "temporary files left behind")

        // An existing file is replaced.
        let url = dir.appendingPathComponent("replace.csv")
        try "old".write(to: url, atomically: true, encoding: .utf8)
        try HistoryCSV.write(samples(3), to: url)
        check(try String(contentsOf: url, encoding: .utf8).hasPrefix("time,"), "existing file replaced")

        // Nothing to write: no file.
        let empty = dir.appendingPathComponent("empty.csv")
        try HistoryCSV.write([], to: empty)
        check(!fm.fileExists(atPath: empty.path), "an empty history writes no file")

        // A folder that can't be written to: an error, and nothing left behind.
        let locked = dir.appendingPathComponent("locked")
        try fm.createDirectory(at: locked, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        var threw = false
        do { try HistoryCSV.write(samples(3), to: locked.appendingPathComponent("x.csv")) } catch { threw = true }
        check(threw, "an unwritable folder gives an error")
        equal(try fm.contentsOfDirectory(atPath: locked.path).count, 0, "files left in the unwritable folder")
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)

        // A full day of readings is fast enough off the main thread.
        let day = samples(600_000)
        let big = dir.appendingPathComponent("day.csv")
        let t = Date()
        try HistoryCSV.write(day, to: big)
        let took = Date().timeIntervalSince(t)
        let size = (try fm.attributesOfItem(atPath: big.path)[.size] as? Int) ?? 0
        print(String(format: "  600,000 rows: %.2f s, %.1f MB", took, Double(size) / 1e6))
        check(took < 10, "600,000 rows took \(took) s")
        finish("CSVTests")
    }
}
