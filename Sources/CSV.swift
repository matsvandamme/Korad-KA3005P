// Writing readings as CSV. Foundation only, so the tests can compile it alone.

import Foundation

enum HistoryCSV {
    /// Timestamps for CSV rows. Make one and reuse it: making one per row was most of the cost.
    static func timeFormatter() -> ISO8601DateFormatter {
        let f = ISO8601DateFormatter()
        f.timeZone = .current
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }

    static let header = "time,elapsed_s,volts,amps,watts\n"

    static func row(_ s: Sample, since start: Date, time: ISO8601DateFormatter) -> String {
        String(format: "%@,%.3f,%.2f,%.3f,%.3f\n", time.string(from: s.t), s.t.timeIntervalSince(start), s.v, s.i, s.p)
    }

    /// Writes the readings to a temporary file beside `url` and swaps it in, so a failed export
    /// never leaves half a file under the chosen name. Safe to call off the main thread.
    static func write(_ samples: [Sample], to url: URL) throws {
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
                chunk += row(s, since: first.t, time: time)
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
}
