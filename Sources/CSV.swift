// Readings as CSV: one format for the log, exports and recordings, and a reader that also
// takes the shorter exports of 2.9 and earlier. Foundation only, so the tests can compile it
// alone.

import Foundation

enum HistoryCSV {
    struct ReadError: LocalizedError {
        let errorDescription: String?
    }

    /// Timestamps for CSV rows. Make one and reuse it: making one per row was most of the cost.
    static func timeFormatter() -> ISO8601DateFormatter {
        let f = ISO8601DateFormatter()
        f.timeZone = .current
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }

    /// `joules` is `watt_hours` again in the other unit (× 3600), for whoever reads the file;
    /// the app itself reads the watt-hours.
    static let header = "time,elapsed_s,set_v,set_a,volts,amps,watts,mode,amp_hours,watt_hours,joules\n"

    /// `start`: the moment `elapsed_s` counts from, in seconds since 1970.
    static func row(_ s: Sample, since start: Double, time: ISO8601DateFormatter) -> String {
        String(format: "%@,%.3f,%.2f,%.3f,%.2f,%.3f,%.3f,%@,%.6f,%.6f,%.3f\n",
               time.string(from: s.t), s.time - start, s.vset, s.iset, s.v, s.i, s.p, s.mode, s.ah, s.wh, s.wh * 3600)
    }

    /// Writes the readings to a temporary file beside `url` and swaps it in, so a failed export
    /// never leaves half a file under the chosen name. Safe to call off the main thread.
    static func write<C: Collection>(_ samples: C, to url: URL) throws where C.Element == Sample {
        guard let first = samples.first else { return }
        let fm = FileManager.default
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        guard fm.createFile(atPath: temp.path, contents: nil) else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: temp.path])
        }
        do {
            let h = try FileHandle(forWritingTo: temp)
            defer { try? h.close() }
            let time = timeFormatter()
            var chunk = header
            for (n, s) in samples.enumerated() {
                chunk += row(s, since: first.time, time: time)
                if n % 4096 == 4095 {
                    try h.write(contentsOf: Data(chunk.utf8))
                    chunk.removeAll(keepingCapacity: true)
                }
            }
            try h.write(contentsOf: Data(chunk.utf8))
            try h.synchronize()
            if fm.fileExists(atPath: url.path) {
                _ = try fm.replaceItemAt(url, withItemAt: temp)
            } else {
                try fm.moveItem(at: temp, to: url)
            }
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
    }

    static func read(_ url: URL) throws -> ContiguousArray<Sample> {
        try parse(String(decoding: try Data(contentsOf: url, options: .mappedIfSafe), as: UTF8.self))
    }

    /// Reads a log, an export or a recording. Columns are found by name, so the five-column
    /// exports of 2.9 and earlier (time, elapsed_s, volts, amps, watts) are read too; what a
    /// file doesn't have is worked out (mode from the values, Ah and Wh by adding up). A row
    /// that can't be read, such as a last line cut short by a crash, is skipped.
    static func parse(_ text: String) throws -> ContiguousArray<Sample> {
        var lines = text.split(whereSeparator: { $0 == "\n" || $0 == "\r\n" || $0 == "\r" })[...]
        guard let head = lines.popFirst() else { throw ReadError(errorDescription: "The file is empty.") }
        let names = head.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        func column(_ name: String) -> Int? { names.firstIndex(of: name) }
        guard let cTime = column("time"), let cVolts = column("volts"), let cAmps = column("amps") else {
            throw ReadError(errorDescription: "This isn't a KA3005P recording or log: it has no time, volts and amps columns.")
        }
        let cElapsed = column("elapsed_s"), cSetV = column("set_v"), cSetA = column("set_a")
        let cMode = column("mode"), cAh = column("amp_hours"), cWh = column("watt_hours")
        let width = names.count

        let iso = timeFormatter()
        let plain = ISO8601DateFormatter()  // timestamps without fractional seconds
        func date(_ s: Substring) -> Double? {
            let s = String(s)
            return (iso.date(from: s) ?? plain.date(from: s))?.timeIntervalSince1970
        }

        var out = ContiguousArray<Sample>()
        out.reserveCapacity(lines.count)
        // Reading a date is slow; with an elapsed_s column only the first row's is needed.
        var base: (time: Double, elapsed: Double)?
        var ah = 0.0, wh = 0.0
        for line in lines {
            let f = line.split(separator: ",", omittingEmptySubsequences: false)
            guard f.count >= width, let v = Double(f[cVolts]), let a = Double(f[cAmps]) else { continue }
            let time: Double
            if let cElapsed, let e = Double(f[cElapsed]) {
                if base == nil, let t = date(f[cTime]) { base = (t, e) }
                guard let base else { continue }
                time = base.time + (e - base.elapsed)
            } else if let t = date(f[cTime]) {
                time = t
            } else {
                continue
            }
            if let last = out.last, time <= last.time { continue }  // out of order: not a reading we can place
            let mode = cMode.map { f[$0] }
            let on = mode.map { $0 != "OFF" } ?? (v > 0 || a > 0)
            let dt = out.last.map { time - $0.time }
            if let cAh, let cWh, let x = Double(f[cAh]), let y = Double(f[cWh]) {
                (ah, wh) = (x, y)
            } else if let dt, dt < 5, on, out.last?.on == true {
                // The rule the app uses for its running totals.
                ah += a * dt / 3600
                wh += v * a * dt / 3600
            }
            var s = Sample(t: Date(timeIntervalSince1970: time), v: v, i: a,
                           vset: cSetV.flatMap { Double(f[$0]) } ?? 0, iset: cSetA.flatMap { Double(f[$0]) } ?? 0,
                           on: on, cc: mode == "CC", ah: ah, wh: wh)
            if dt.map({ $0 >= SampleStore.gapSeconds }) ?? true { s.flags.insert(.gapBefore) }
            out.append(s)
        }
        guard !out.isEmpty else { throw ReadError(errorDescription: "The file has no readings.") }
        return out
    }
}
