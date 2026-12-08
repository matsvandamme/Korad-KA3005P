// Measuring on the timeline: named moments (markers) and named stretches (ranges), the file
// they are kept in, and the words for a measurement. Foundation only, so the tests can
// compile this with the sample store alone.

import Foundation

/// A named moment on the timeline.
struct Marker: Codable, Equatable, Identifiable {
    var id = UUID()
    var time: Double  // seconds since 1970
    var name: String
}

/// A named stretch of the timeline, kept so its measurement can be looked at again.
struct SavedRange: Codable, Equatable, Identifiable {
    var id = UUID()
    var start: Double
    var end: Double
    var name: String

    var span: ClosedRange<Double> { start...end }
}

/// A cut-off as a recording's file keeps it: when the app switched the output off, and why.
struct CutOffNote: Codable, Equatable {
    var time: Double
    var text: String
}

/// The markers and ranges of one history, or of one recording.
struct Notes: Codable, Equatable {
    /// In time order.
    private(set) var markers: [Marker] = []
    /// In order of where they start.
    private(set) var ranges: [SavedRange] = []
    /// Only in a recording's file: the saved history keeps its cut-offs elsewhere. (Optional,
    /// so files written before recordings existed still read.)
    var cutOffs: [CutOffNote]?

    /// More than anyone places by hand; a limit so a stuck key or a script can't fill the charts.
    static let most = 200

    var isEmpty: Bool { markers.isEmpty && ranges.isEmpty && (cutOffs ?? []).isEmpty }

    /// What falls in a stretch of time, for saving that stretch as a recording: the markers in
    /// it, and the ranges that lie wholly inside it.
    func clipped(to span: ClosedRange<Double>) -> Notes {
        var out = Notes()
        out.markers = markers.filter { span.contains($0.time) }
        out.ranges = ranges.filter { span.contains($0.start) && span.contains($0.end) }
        out.cutOffs = cutOffs.map { $0.filter { span.contains($0.time) } }
        return out
    }

    /// Adds a marker, named "Marker 3" (one more than the highest number in use) unless a name
    /// is given. Nil when there are too many already.
    @discardableResult
    mutating func addMarker(at time: Double, name: String? = nil) -> Marker? {
        guard markers.count < Self.most else { return nil }
        let marker = Marker(time: time, name: name ?? Self.nextName("Marker", among: markers.map(\.name)))
        insert(marker)
        return marker
    }

    @discardableResult
    mutating func addRange(_ span: ClosedRange<Double>, name: String? = nil) -> SavedRange? {
        guard ranges.count < Self.most, span.upperBound > span.lowerBound else { return nil }
        let range = SavedRange(start: span.lowerBound, end: span.upperBound, name: name ?? Self.nextName("Range", among: ranges.map(\.name)))
        insert(range)
        return range
    }

    /// Puts a marker (back) in its place in time.
    mutating func insert(_ marker: Marker) {
        markers.insert(marker, at: markers.firstIndex { $0.time > marker.time } ?? markers.count)
    }

    mutating func insert(_ range: SavedRange) {
        ranges.insert(range, at: ranges.firstIndex { $0.start > range.start } ?? ranges.count)
    }

    @discardableResult
    mutating func removeMarker(_ id: UUID) -> Marker? {
        guard let k = markers.firstIndex(where: { $0.id == id }) else { return nil }
        return markers.remove(at: k)
    }

    @discardableResult
    mutating func removeRange(_ id: UUID) -> SavedRange? {
        guard let k = ranges.firstIndex(where: { $0.id == id }) else { return nil }
        return ranges.remove(at: k)
    }

    /// Moves a marker to another moment, keeping the list in time order.
    mutating func move(marker id: UUID, to time: Double) {
        guard var marker = removeMarker(id) else { return }
        marker.time = time
        insert(marker)
    }

    mutating func rename(marker id: UUID, to name: String) {
        if let k = markers.firstIndex(where: { $0.id == id }) { markers[k].name = name }
    }

    mutating func rename(range id: UUID, to name: String) {
        if let k = ranges.firstIndex(where: { $0.id == id }) { ranges[k].name = name }
    }

    /// Drops what lies wholly before `time` (readings that old are gone). True if anything went.
    @discardableResult
    mutating func prune(before time: Double) -> Bool {
        let before = (markers.count, ranges.count)
        markers.removeAll { $0.time < time }
        ranges.removeAll { $0.end < time }
        return before != (markers.count, ranges.count)
    }

    /// "Marker 3" when "Marker 1" and "Marker 2" are in use; numbers that were freed aren't
    /// handed out again while a higher one exists, so a name never moves to another moment.
    static func nextName(_ prefix: String, among names: [String]) -> String {
        let used = names.compactMap { name -> Int? in
            guard name.hasPrefix(prefix + " ") else { return nil }
            return Int(name.dropFirst(prefix.count + 1))
        }
        return "\(prefix) \((used.max() ?? 0) + 1)"
    }

    // MARK: On disk

    static func load(from url: URL) -> Notes {
        guard let data = try? Data(contentsOf: url), var notes = try? JSONDecoder().decode(Notes.self, from: data) else { return Notes() }
        // Whatever wrote the file: keep the order the rest of the app counts on.
        notes.markers.sort { $0.time < $1.time }
        notes.ranges.sort { $0.start < $1.start }
        return notes
    }

    /// Writes the file, or removes it when there is nothing to keep.
    func save(to url: URL) throws {
        if isEmpty {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            return
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

/// The words for a measurement.
enum MeasureText {
    /// A moment as a clock time with seconds; with the day when it isn't today.
    static func clock(_ time: Double, now: Date = Date()) -> String {
        let date = Date(timeIntervalSince1970: time)
        let clock = date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
        if Calendar.current.isDate(date, inSameDayAs: now) { return clock }
        return date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) + ", " + clock
    }

    /// What's said about breaks in the readings inside a measured stretch; nil if there are none.
    static func breaks(_ s: RangeStats) -> String? {
        guard s.gaps > 0 else { return nil }
        return s.gaps == 1 ? "Includes a break in the readings; the time without readings isn't counted."
                           : "Includes \(s.gaps) breaks in the readings; the time without readings isn't counted."
    }

    /// A measurement as text for the Clipboard: tabs between the columns, so it reads as it is
    /// and pastes into a spreadsheet as a table.
    static func report(_ s: RangeStats, name: String? = nil) -> String {
        func row(_ title: String, _ q: QuantityStats, _ unit: Quantity) -> String {
            [title, Fmt.value(q.min, unit, unit: false), Fmt.value(q.mean, unit, unit: false), Fmt.value(q.max, unit, unit: false),
             Fmt.value(q.peakToPeak, unit, unit: false)].joined(separator: "\t")
        }
        let date = Date.FormatStyle(date: .abbreviated, time: .standard)
        var lines = [
            name ?? "Measurement",
            "From\t" + Date(timeIntervalSince1970: s.start).formatted(date),
            "To\t" + Date(timeIntervalSince1970: s.end).formatted(date),
            "Duration\t" + Fmt.duration(s.duration),
            "\tMin\tAverage\tMax\tPeak-to-peak",
            row("Voltage (V)", s.volts, .volts),
            row("Current (A)", s.amps, .amps),
            row("Power (W)", s.watts, .watts),
            "Charge\t" + Fmt.value(s.ampHours, .ampHours),
            "Energy\t" + Fmt.value(s.wattHours, .wattHours) + "\t" + Fmt.joules(wattHours: s.wattHours),
            "Readings\t\(s.count)",
        ]
        if let note = breaks(s) { lines.append(note) }
        return lines.joined(separator: "\n") + "\n"
    }
}
