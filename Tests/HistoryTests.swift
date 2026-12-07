// sources: Sources/Sample.swift Sources/SampleStore.swift Sources/HistoryFile.swift

import Foundation

extension FileHandle {
    func apply(_ body: (FileHandle) throws -> Void) rethrows { try body(self) }
}

@main enum HistoryTests {
    static let t0 = 1_796_601_000.0  // not on an hour boundary

    static func sample(_ k: Int, step: Double = 0.15, from: Double = t0) -> Sample {
        Sample(t: Date(timeIntervalSince1970: from + Double(k) * step), v: Double(k % 3000) / 100, i: Double(k % 5000) / 1000,
               vset: 12.34, iset: 1.234, on: k % 7 != 0, cc: k % 3 == 0, ah: Double(k) * 1e-5, wh: Double(k) * 2e-5,
               flags: k % 1000 == 0 ? .gapBefore : (k % 1500 == 1 ? .totalsReset : []))
    }

    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ka3005p-historytests-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        func folder(_ name: String) -> URL { root.appendingPathComponent(name) }

        // A record keeps everything, in 40 bytes.
        equal(Sample.recordSize, 40)
        for k in [0, 1, 7, 21, 1000, 1501, 4999, 123_456] {
            let s = sample(k)
            var bytes = [UInt8](repeating: 0xAA, count: Sample.recordSize)
            bytes.withUnsafeMutableBytes { s.encode(to: $0.baseAddress!) }
            let back = bytes.withUnsafeBytes { Sample(decoding: $0.baseAddress!) }
            check(back == s, "record \(k) read back differently")
            check(bytes[33...].allSatisfy { $0 == 0 }, "spare bytes are zero")
        }
        // Bytes that can't be a reading are refused.
        check([UInt8](repeating: 0xFF, count: 40).withUnsafeBytes { Sample(decoding: $0.baseAddress!) } == nil, "all ones isn't a reading")
        check([UInt8](repeating: 0, count: 40).withUnsafeBytes { Sample(decoding: $0.baseAddress!) } == nil, "all zeros isn't a reading")

        // Written and read back, across an hour boundary: one file per hour.
        var dir = folder("basic")
        var writer = HistoryWriter(directory: dir)
        let n = 30_000  // 75 minutes
        for k in 0..<n { writer.append(sample(k)) }
        writer.sync()
        let end = t0 + Double(n) * 0.15
        equal(HistoryFile.files(in: dir).count, HistoryFile.hour(of: end) - HistoryFile.hour(of: t0) + 1, "one file per hour touched")
        check(HistoryFile.files(in: dir).count >= 2, "75 minutes span at least two hours")
        var back = HistoryFile.load(from: dir, since: t0 - 1, now: end)
        equal(back.count, n)
        check(zip(back, (0..<n).map { sample($0) }).allSatisfy { $0 == $1 }, "readings read back differently")
        // Only what's asked for: from a moment on, and nothing stamped after now.
        equal(HistoryFile.load(from: dir, since: t0 + 3000, now: end).first?.time, sample(20_000).time, "from a moment on")
        equal(HistoryFile.load(from: dir, since: t0 - 1, now: t0 + 1500).count, 10_001, "nothing from the future")

        // A second writer (the app started again) carries on in the same file.
        writer = HistoryWriter(directory: dir)
        for k in n..<(n + 100) { writer.append(sample(k)) }
        writer.sync()
        equal(HistoryFile.load(from: dir, since: t0 - 1, now: end + 100).count, n + 100, "appended after a restart")

        // Killed in the middle of a record: the half record is ignored when reading, and cut
        // off when writing carries on.
        dir = folder("torn")
        writer = HistoryWriter(directory: dir)
        for k in 0..<500 { writer.append(sample(k)) }
        writer.sync()
        let file = HistoryFile.files(in: dir)[0].url
        let h = try FileHandle(forWritingTo: file)
        try h.seekToEnd()
        try h.write(contentsOf: Data([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13]))
        try h.close()
        equal(HistoryFile.load(from: dir, since: t0 - 1, now: t0 + 1000).count, 500, "half a record is ignored")
        writer = HistoryWriter(directory: dir)
        for k in 500..<600 { writer.append(sample(k)) }
        writer.sync()
        back = HistoryFile.load(from: dir, since: t0 - 1, now: t0 + 1000)
        equal(back.count, 600, "writing carried on after the cut")
        check(back.last == sample(599), "the last reading is whole")
        let size = (try fm.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        equal(size, HistoryFile.headerSize + 600 * Sample.recordSize, "file size is whole records")

        // The clock set back: reading that file stops where time runs backwards.
        dir = folder("clock")
        writer = HistoryWriter(directory: dir)
        for k in 0..<100 { writer.append(sample(k)) }
        for k in 0..<50 { writer.append(sample(k, from: t0 - 5)) }
        writer.sync()
        equal(HistoryFile.load(from: dir, since: t0 - 100, now: t0 + 1000).count, 100, "stops where time runs backwards")

        // Files that aren't ours, or are damaged, are skipped.
        dir = folder("junk")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: dir.appendingPathComponent("notes.txt"))
        try Data(repeating: 7, count: 400).write(to: HistoryFile.url(in: dir, hour: HistoryFile.hour(of: t0)))
        equal(HistoryFile.load(from: dir, since: t0 - 1, now: t0 + 1000).count, 0, "a damaged file gives nothing")
        writer = HistoryWriter(directory: dir)
        for k in 0..<10 { writer.append(sample(k)) }
        writer.sync()
        equal(HistoryFile.load(from: dir, since: t0 - 1, now: t0 + 1000).count, 10, "a damaged file is started afresh")
        check(fm.fileExists(atPath: dir.appendingPathComponent("notes.txt").path), "other files are left alone")

        // 30 hours of readings, one a minute: only the last 25 hours' files are kept.
        dir = folder("prune")
        writer = HistoryWriter(directory: dir)
        for k in 0..<(30 * 60) { writer.append(sample(k, step: 60)) }
        writer.sync()
        let last = t0 + Double(30 * 60 - 1) * 60
        let hours = HistoryFile.files(in: dir).map(\.hour)
        check(hours.count <= HistoryFile.keepHours + 1 && hours.count >= HistoryFile.keepHours, "\(hours.count) files kept")
        check((hours.first ?? 0) >= HistoryFile.hour(of: last) - HistoryFile.keepHours, "nothing older than 25 hours")
        back = HistoryFile.load(from: dir, since: last - 24 * 3600, now: last)
        check(back.count == 24 * 60 + 1, "the last 24 hours: \(back.count) readings")

        // Cut-offs are kept beside the readings, and the ones older than 25 hours dropped.
        writer.appendCutOff(time: last - 30 * 3600, text: "old")
        writer.appendCutOff(time: last - 3600, text: "Timer: 10 min")
        writer.appendCutOff(time: last - 60, text: "Current \"over\" 1 A, é")
        writer.sync()
        try FileHandle(forWritingTo: HistoryFile.cutOffsURL(in: dir)).apply { h in
            try h.seekToEnd()
            try h.write(contentsOf: Data("{\"t\": 12".utf8))  // half a line, as after a crash
            try h.close()
        }
        let cuts = HistoryFile.loadCutOffs(from: dir, since: last - 24 * 3600, now: last)
        equal(cuts.map(\.text), ["Timer: 10 min", "Current \"over\" 1 A, é"], "cut-offs read back")
        check(abs(cuts[0].time - (last - 3600)) < 1e-6, "with their times")

        // Clear deletes the files; writing afterwards starts again.
        writer.removeAll()
        check(!fm.fileExists(atPath: HistoryFile.cutOffsURL(in: dir).path), "cut-offs cleared too")
        equal(HistoryFile.files(in: dir).count, 0, "cleared")
        writer.append(sample(0))
        writer.sync()
        equal(HistoryFile.load(from: dir, since: t0 - 1, now: t0 + 10).count, 1, "written after a clear")

        // A folder that can't be written: reported once, and nothing crashes.
        let locked = folder("locked")
        try fm.createDirectory(at: locked, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        writer = HistoryWriter(directory: locked.appendingPathComponent("history"))
        var failures: [String] = []
        writer.onFailure = { failures.append($0) }
        for k in 0..<50 { writer.append(sample(k)) }
        writer.sync()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))  // the report comes on the main queue
        equal(failures.count, 1, "one report: \(failures)")
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)

        // The store: saved history goes in front of the readings that came in meanwhile.
        let store = SampleStore()
        for k in 1000..<1100 { store.append(sample(k)) }
        store.prepend(ContiguousArray((0..<1050).map { sample($0) }))  // overlaps the live ones by 50
        equal(store.count, 1100, "merged without the overlap")
        check(zip(store.samples, store.samples.dropFirst()).allSatisfy { $0.time < $1.time }, "in time order")
        equal(store.first?.time, sample(0).time)
        check(!store.points(from: nil, to: nil, slot: 0.5).isEmpty && store.stats(from: nil, to: nil)?.count == 1100, "queries see all of it")
        let empty = SampleStore()
        empty.prepend(ContiguousArray((0..<10).map { sample($0) }))
        equal(empty.count, 10, "into an empty store")

        // A full day: time to write it reading by reading, and to read it back.
        dir = folder("day")
        writer = HistoryWriter(directory: dir)
        let day = 576_000
        var t = Date()
        for k in 0..<day { writer.append(sample(k)) }
        writer.sync()
        let wrote = Date().timeIntervalSince(t)
        t = Date()
        back = HistoryFile.load(from: dir, since: t0 - 1, now: t0 + Double(day) * 0.15 + 1)
        let read = Date().timeIntervalSince(t)
        t = Date()
        let big = SampleStore()
        big.prepend(back)
        let built = Date().timeIntervalSince(t)
        let bytes = HistoryFile.files(in: dir).reduce(0) { $0 + ((try? fm.attributesOfItem(atPath: $1.url.path)[.size] as? Int) ?? 0) }
        print(String(format: "  a day (%d readings, %.1f MB in %d files): %.1f µs per reading written, read in %.0f ms, put in the store in %.0f ms",
                     back.count, Double(bytes) / 1e6, HistoryFile.files(in: dir).count, wrote / Double(day) * 1e6, read * 1000, built * 1000))
        equal(back.count, day)
        check(read < 2 && built < 1, "loading a day takes too long")
        finish("HistoryTests")
    }
}
