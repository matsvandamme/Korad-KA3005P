// A recording on disk: a CSV file with the log's columns (so a log is a recording too), and
// beside it, when there is something to keep, a small file with its markers, ranges and
// cut-offs. Foundation only, so the tests can compile this without the app.

import Foundation

enum RecordingFile {
    /// "bench.csv" keeps its notes in "bench.notes.json".
    static func notesURL(for recording: URL) -> URL {
        recording.deletingPathExtension().appendingPathExtension("notes.json")
    }

    /// Writes the readings, and the notes beside them (or removes a notes file left there by
    /// an earlier recording of the same name, if there is nothing to note).
    static func write<C: Collection>(_ samples: C, notes: Notes, to url: URL) throws where C.Element == Sample {
        try HistoryCSV.write(samples, to: url)
        try notes.save(to: notesURL(for: url))
    }

    static func read(_ url: URL) throws -> (samples: ContiguousArray<Sample>, notes: Notes) {
        (try HistoryCSV.read(url), Notes.load(from: notesURL(for: url)))
    }

    /// A name for a new recording: "KA3005P 2026-12-08 14.02.05". No colons (Finder shows them
    /// as slashes), and it sorts by time.
    static func name(for date: Date, suffix: String = "") -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return "KA3005P \(f.string(from: date))\(suffix)"
    }
}
