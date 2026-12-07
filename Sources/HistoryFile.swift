// The chart history on disk, so quitting, updating or a crash doesn't empty the charts.
//
// One file per hour of readings in a folder, each a 32-byte header followed by 40-byte
// records (Sample.encode). Readings are appended one by one as they arrive; files older than
// 25 hours are deleted. A crash loses nothing that was written, and at worst leaves half a
// record at the end of the newest file, which is cut off when the file is next used.
// Foundation only, so the tests can compile it alone.

import Foundation

enum HistoryFile {
    static let headerSize = 32
    static let keepHours = 25
    private static let magic: [UInt8] = Array("KA3H".utf8)
    private static let version: UInt32 = 1

    static func hour(of time: Double) -> Int { Int((time / 3600).rounded(.down)) }

    static func url(in directory: URL, hour: Int) -> URL { directory.appendingPathComponent("h-\(hour).ka3h") }

    /// The hour a file holds, from its name; nil for anything that isn't a history file.
    static func hour(of file: URL) -> Int? {
        let name = file.deletingPathExtension().lastPathComponent
        guard file.pathExtension == "ka3h", name.hasPrefix("h-") else { return nil }
        return Int(name.dropFirst(2))
    }

    static var header: Data {
        var d = Data(magic)
        withUnsafeBytes(of: version.littleEndian) { d.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(Sample.recordSize).littleEndian) { d.append(contentsOf: $0) }
        d.append(Data(count: headerSize - d.count))
        return d
    }

    static func isValidHeader(_ d: Data) -> Bool {
        guard d.count >= headerSize, Array(d.prefix(4)) == magic else { return false }
        let fields = d.subdata(in: 4..<12)
        let v = fields.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self)) }
        let size = fields.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)) }
        return v == version && size == UInt32(Sample.recordSize)
    }

    /// The history files in `directory`, oldest first.
    static func files(in directory: URL) -> [(hour: Int, url: URL)] {
        let all = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return all.compactMap { url in hour(of: url).map { ($0, url) } }.sorted { $0.hour < $1.hour }
    }

    /// Deletes files that hold nothing from the last `keepHours` hours before `now`.
    static func prune(_ directory: URL, now: Double) {
        let oldest = hour(of: now) - keepHours
        for file in files(in: directory) where file.hour < oldest { try? FileManager.default.removeItem(at: file.url) }
    }

    /// Reads the readings from `since` up to `now`, oldest first. Whatever can't be read is
    /// left out: a file with a wrong header, half a record at the end of a file, and anything
    /// from the first reading that is out of time order (a clock that was set back) onwards
    /// within that file. Safe to call off the main thread.
    static func load(from directory: URL, since: Double, now: Double) -> ContiguousArray<Sample> {
        var out = ContiguousArray<Sample>()
        let firstHour = hour(of: since)
        for file in files(in: directory) where file.hour >= firstHour {
            guard let data = try? Data(contentsOf: file.url, options: .mappedIfSafe), isValidHeader(data) else { continue }
            let count = (data.count - headerSize) / Sample.recordSize
            out.reserveCapacity(out.count + count)
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                for k in 0..<count {
                    guard let s = Sample(decoding: base + headerSize + k * Sample.recordSize) else { break }
                    if let last = out.last, s.time <= last.time { break }
                    if s.time < since { continue }
                    if s.time > now { break }  // stamped in the future: the clock was changed
                    out.append(s)
                }
            }
        }
        return out
    }

    // MARK: Cut-offs

    /// Cut-offs can't be worked out from the readings (they carry the reason as text), so they
    /// are kept beside them: one line of JSON each.
    static func cutOffsURL(in directory: URL) -> URL { directory.appendingPathComponent("cutoffs.jsonl") }

    static func cutOffLine(time: Double, text: String) -> Data {
        var d = (try? JSONSerialization.data(withJSONObject: ["t": time, "text": text])) ?? Data()
        d.append(0x0A)
        return d
    }

    /// The saved cut-offs from `since` up to `now`, oldest first. Lines that can't be read
    /// (half a line after a crash) are skipped.
    static func loadCutOffs(from directory: URL, since: Double, now: Double) -> [(time: Double, text: String)] {
        guard let data = try? Data(contentsOf: cutOffsURL(in: directory)) else { return [] }
        var out: [(time: Double, text: String)] = []
        for line in data.split(separator: 0x0A) {
            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let t = (obj["t"] as? NSNumber)?.doubleValue, let text = obj["text"] as? String, t >= since, t <= now else { continue }
            out.append((t, text))
        }
        return out.sorted { $0.time < $1.time }
    }
}

/// Appends readings to the history files, on its own queue so that a slow disk never holds up
/// the polling.
final class HistoryWriter {
    private let directory: URL
    private let queue = DispatchQueue(label: "ka3005p.history", qos: .utility)
    private var handle: FileHandle?
    private var hour = Int.min
    private var failed = false
    /// Called once, on the main queue, if the history can't be written (a full disk, a folder
    /// that can't be created). Nothing more is written after that.
    var onFailure: ((String) -> Void)?

    init(directory: URL) {
        self.directory = directory
    }

    func append(_ sample: Sample) {
        queue.async { self.write(sample) }
    }

    /// Makes sure what was appended is on the disk, and waits for that. For quitting and
    /// before an update replaces the app.
    func sync() {
        queue.sync { try? self.handle?.synchronize() }
    }

    /// The same without waiting, for moments worth keeping such as the output switching off.
    func syncSoon() {
        queue.async { try? self.handle?.synchronize() }
    }

    /// Deletes the saved history (Clear), and waits until it is gone.
    func removeAll() {
        queue.sync {
            try? self.handle?.close()
            self.handle = nil
            self.hour = Int.min
            for file in HistoryFile.files(in: self.directory) { try? FileManager.default.removeItem(at: file.url) }
            try? FileManager.default.removeItem(at: HistoryFile.cutOffsURL(in: self.directory))
        }
    }

    /// Saves a cut-off, and drops the saved ones that are older than the readings kept.
    func appendCutOff(time: Double, text: String) {
        queue.async {
            guard !self.failed else { return }
            let fm = FileManager.default
            let url = HistoryFile.cutOffsURL(in: self.directory)
            try? fm.createDirectory(at: self.directory, withIntermediateDirectories: true)
            let kept = HistoryFile.loadCutOffs(from: self.directory, since: time - Double(HistoryFile.keepHours) * 3600, now: time)
            var data = Data()
            for c in kept { data.append(HistoryFile.cutOffLine(time: c.time, text: c.text)) }
            data.append(HistoryFile.cutOffLine(time: time, text: text))
            try? data.write(to: url, options: .atomic)
        }
    }

    private func write(_ sample: Sample) {
        guard !failed else { return }
        do {
            let h = HistoryFile.hour(of: sample.time)
            if h != hour || handle == nil { try open(hour: h, now: sample.time) }
            var record = Data(count: Sample.recordSize)
            record.withUnsafeMutableBytes { sample.encode(to: $0.baseAddress!) }
            try handle?.write(contentsOf: record)
        } catch {
            failed = true
            try? handle?.close()
            handle = nil
            let reason = error.localizedDescription
            DispatchQueue.main.async { self.onFailure?(reason) }
        }
    }

    /// Opens (or starts) the file for `hour`, finishing off the one before it.
    private func open(hour h: Int, now: Double) throws {
        if let old = handle {
            try? old.synchronize()
            try? old.close()
            handle = nil
        }
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = HistoryFile.url(in: directory, hour: h)
        var usable = false
        if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size >= HistoryFile.headerSize,
           let head = try? FileHandle(forReadingFrom: url) {
            usable = HistoryFile.isValidHeader((try? head.read(upToCount: HistoryFile.headerSize)) ?? Data())
            try? head.close()
        }
        if !usable {
            guard fm.createFile(atPath: url.path, contents: HistoryFile.header) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
            }
        }
        let file = try FileHandle(forUpdating: url)
        // Half a record at the end (the app was killed mid-write): cut it off, so that what
        // follows lines up.
        let end = try file.seekToEnd()
        let whole = UInt64(HistoryFile.headerSize) + (end - UInt64(HistoryFile.headerSize)) / UInt64(Sample.recordSize) * UInt64(Sample.recordSize)
        if whole != end {
            try file.truncate(atOffset: whole)
            try file.seek(toOffset: whole)
        }
        handle = file
        hour = h
        HistoryFile.prune(directory, now: now)
    }
}
