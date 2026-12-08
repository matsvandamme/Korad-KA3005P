// sources: Sources/Format.swift Sources/Sample.swift Sources/SampleStore.swift Sources/Measure.swift Sources/CSV.swift Sources/RecordingFile.swift

import Foundation

@main enum MeasureTests {
    static func main() {
        // Durations.
        for (seconds, want) in [(0.0, "0.0 s"), (0.64, "0.6 s"), (12.44, "12.4 s"), (59.9, "59.9 s"), (59.96, "1 min"), (60, "1 min"),
                                (125.2, "2 min 5 s"), (3599.4, "59 min 59 s"), (3599.6, "1 h"), (3600, "1 h"), (4350, "1 h 13 min"),
                                (86_400, "24 h"), (-3, "0.0 s")] {
            equal(Fmt.duration(seconds), want, "duration of \(seconds):")
        }

        // Names count up from the highest number in use; other names are left alone.
        equal(Notes.nextName("Marker", among: []), "Marker 1")
        equal(Notes.nextName("Marker", among: ["Marker 1", "Marker 2"]), "Marker 3")
        equal(Notes.nextName("Marker", among: ["Marker 7", "Load on", "Marker x", "Marker 2", "Markers 9"]), "Marker 8")
        equal(Notes.nextName("Range", among: ["Marker 4"]), "Range 1")

        // Markers stay in time order, wherever they are added.
        var notes = Notes()
        check(notes.isEmpty, "new notes are empty")
        let b = notes.addMarker(at: 200)!, a = notes.addMarker(at: 100)!, c = notes.addMarker(at: 300, name: "Load on")!
        equal(notes.markers.map(\.time), [100, 200, 300], "markers in time order:")
        equal(notes.markers.map(\.name), ["Marker 2", "Marker 1", "Load on"], "names as given:")
        check(Set([a.id, b.id, c.id]).count == 3, "each marker has its own id")

        // Removing gives the marker back, so it can be put back where it was (undo).
        let removed = notes.removeMarker(b.id)
        equal(removed, b, "removed marker:")
        equal(notes.markers.map(\.time), [100, 300])
        check(notes.removeMarker(b.id) == nil, "removing twice does nothing")
        notes.insert(b)
        equal(notes.markers.map(\.id), [a.id, b.id, c.id], "put back in its place:")
        // A freed number isn't handed out again while a higher one is in use.
        notes.removeMarker(b.id)
        equal(notes.addMarker(at: 50)?.name, "Marker 3")

        // Moving a marker keeps its name and id, and the list in time order.
        var moved = Notes()
        let first = moved.addMarker(at: 10)!, second = moved.addMarker(at: 20)!
        moved.move(marker: first.id, to: 30)
        equal(moved.markers.map(\.id), [second.id, first.id], "moved past the other:")
        equal(moved.markers.map(\.time), [20, 30])
        equal(moved.markers.last?.name, "Marker 1", "it keeps its name:")
        moved.move(marker: first.id, to: 10)
        equal(moved.markers.map(\.id), [first.id, second.id], "and back:")
        moved.move(marker: UUID(), to: 5)
        equal(moved.markers.count, 2, "moving a marker that isn't there does nothing")

        // Ranges: in order of where they start; an empty stretch isn't one.
        let r2 = notes.addRange(500...600)!, r1 = notes.addRange(400...450)!
        equal(notes.ranges.map(\.name), ["Range 2", "Range 1"])
        equal(notes.ranges.map(\.start), [400, 500])
        check(notes.addRange(700...700) == nil, "an empty range is refused")
        equal(r1.span, 400...450)
        notes.rename(range: r2.id, to: "Inrush")
        notes.rename(marker: c.id, to: "Load connected")
        equal(notes.ranges.last?.name, "Inrush")
        equal(notes.markers.last?.name, "Load connected")

        // What lies wholly before a moment goes; a range that reaches past it stays.
        check(!notes.prune(before: 10), "nothing to prune")
        check(notes.prune(before: 420), "pruned")
        equal(notes.markers.map(\.time), [], "markers before 420 are gone:")
        equal(notes.ranges.map(\.name), ["Range 2", "Inrush"], "a range that ends after 420 stays:")
        check(notes.prune(before: 451), "pruned again")
        equal(notes.ranges.map(\.name), ["Inrush"])

        // A limit on how many there can be.
        var many = Notes()
        for k in 0..<Notes.most { check(many.addMarker(at: Double(k)) != nil, "marker \(k) fits") }
        check(many.addMarker(at: 9999) == nil, "one more than the limit is refused")
        equal(many.markers.count, Notes.most)

        // On disk: comes back the same; an empty set removes the file; a broken file is no notes.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ka3005p-measure-\(ProcessInfo.processInfo.processIdentifier)")
        let file = folder.appendingPathComponent("deep/notes.json")
        defer { try? FileManager.default.removeItem(at: folder) }
        notes.addMarker(at: 900, name: "Naïve “quotes”, tabs\tand\nnewlines")
        do {
            try notes.save(to: file)
            equal(Notes.load(from: file), notes, "saved and loaded:")
            try Notes().save(to: file)
            check(!FileManager.default.fileExists(atPath: file.path), "saving nothing removes the file")
            try Notes().save(to: file)  // and doing so again is fine
            try Data("{ not json".utf8).write(to: file)
            equal(Notes.load(from: file), Notes(), "a broken file:")
            // A file written in another order is put in time order.
            try Data(#"{"markers":[{"id":"00000000-0000-0000-0000-000000000002","time":20,"name":"b"},{"id":"00000000-0000-0000-0000-000000000001","time":10,"name":"a"}],"ranges":[]}"#.utf8).write(to: file)
            equal(Notes.load(from: file).markers.map(\.name), ["a", "b"], "sorted on loading:")
        } catch {
            check(false, "saving failed: \(error)")
        }
        equal(Notes.load(from: folder.appendingPathComponent("missing.json")), Notes(), "a missing file:")

        // A measurement over known readings: 10 s at 5 V, 1 A, one reading every 0.5 s.
        let store = SampleStore()
        var ah = 0.0, wh = 0.0
        for k in 0...40 {
            let t = 1_000_000 + Double(k) * 0.5
            let v = k < 20 ? 5.0 : 10.0, i = 1.0
            if k > 0 { ah += i * 0.5 / 3600; wh += v * i * 0.5 / 3600 }
            store.append(Sample(t: Date(timeIntervalSince1970: t), v: v, i: i, vset: v, iset: 1, on: true, cc: false, ah: ah, wh: wh))
        }
        guard let whole = store.stats(from: 1_000_000, to: 1_000_020) else { return check(false, "no stats") }
        check(abs(whole.duration - 20) < 1e-6, "duration \(whole.duration)")
        equal(whole.volts.min, 5); equal(whole.volts.max, 10)
        check(abs(whole.volts.mean - 7.5) < 0.2, "mean volts \(whole.volts.mean)")
        check(abs(whole.ampHours - 20.0 / 3600) < 1e-9, "charge \(whole.ampHours)")
        check(abs(whole.wattHours - (5.0 * 10 + 10 * 10) / 3600) < 0.01, "energy \(whole.wattHours)")
        // Half of it: only the 5 V part.
        guard let half = store.stats(from: 1_000_000, to: 1_000_009) else { return check(false, "no stats") }
        equal(half.volts.max, 5); equal(half.count, 19)
        check(abs(half.duration - 9) < 1e-6, "duration \(half.duration)")
        check(store.stats(from: 5, to: 6) == nil, "a stretch without readings has no measurement")

        // The text for the Clipboard: a table with tabs, a decimal point whatever the region.
        let report = MeasureText.report(whole, name: "Inrush")
        let lines = report.split(separator: "\n").map(String.init)
        equal(lines.first, "Inrush")
        check(lines.contains("Duration\t20.0 s"), "duration line in:\n\(report)")
        check(lines.contains("\tMin\tAverage\tMax\tPeak-to-peak"), "header line in:\n\(report)")
        check(lines.contains { $0.hasPrefix("Voltage (V)\t5.00\t") && $0.hasSuffix("\t10.00\t5.00") }, "voltage line in:\n\(report)")
        check(lines.contains("Current (A)\t1.000\t1.000\t1.000\t0.000"), "current line in:\n\(report)")
        check(lines.contains("Charge\t0.0056 Ah"), "charge line in:\n\(report)")
        check(lines.contains { $0.hasPrefix("Energy\t0.04") && $0.hasSuffix(" J") && $0.split(separator: "\t").count == 3 }, "energy line, in Wh and J, in:\n\(report)")
        check(lines.contains("Readings\t41"), "count line in:\n\(report)")
        check(report.hasSuffix("\n"), "ends with a newline")
        check(!report.contains("break"), "no breaks to mention")
        equal(MeasureText.report(whole).split(separator: "\n").first.map(String.init), "Measurement")

        // A break in the readings is said, and its time isn't counted.
        store.append(Sample(t: Date(timeIntervalSince1970: 1_000_100), v: 10, i: 1, vset: 10, iset: 1, on: true, cc: false, ah: ah, wh: wh))
        store.append(Sample(t: Date(timeIntervalSince1970: 1_000_100.5), v: 10, i: 1, vset: 10, iset: 1, on: true, cc: false, ah: ah, wh: wh))
        guard let broken = store.stats(from: 1_000_000, to: 1_000_101) else { return check(false, "no stats") }
        equal(broken.gaps, 1)
        check(abs(broken.duration - 20.5) < 1e-6, "duration without the break: \(broken.duration)")
        check(MeasureText.breaks(broken)?.contains("a break") == true, "one break is mentioned")
        check(MeasureText.report(broken).contains("isn't counted"), "and in the report")
        check(MeasureText.breaks(whole) == nil, "no breaks, nothing said")
        var two = broken
        two.gaps = 2
        check(MeasureText.breaks(two)?.contains("2 breaks") == true, "two breaks are counted")

        // A recording: the readings as CSV, the notes beside it.
        let recording = folder.appendingPathComponent("bench run.csv")
        equal(RecordingFile.notesURL(for: recording).lastPathComponent, "bench run.notes.json")
        equal(RecordingFile.notesURL(for: URL(fileURLWithPath: "/tmp/a.b.CSV")).lastPathComponent, "a.b.notes.json")
        var kept = Notes()
        kept.addMarker(at: 1_000_005, name: "Load on")
        kept.addMarker(at: 1_000_050)
        kept.addRange(1_000_002...1_000_008, name: "Inrush")
        kept.addRange(1_000_015...1_000_030)
        kept.cutOffs = [CutOffNote(time: 1_000_019, text: "Timer"), CutOffNote(time: 1_000_300, text: "Later")]
        do {
            let readings = store.copy(store.range(from: 1_000_000, to: 1_000_020))
            // Only what falls in the stretch that is saved goes with it.
            let part = kept.clipped(to: 1_000_000...1_000_020)
            equal(part.markers.map(\.name), ["Load on"], "markers in the stretch:")
            equal(part.ranges.map(\.name), ["Inrush"], "ranges wholly in the stretch:")
            equal(part.cutOffs, [CutOffNote(time: 1_000_019, text: "Timer")], "cut-offs in the stretch:")
            try RecordingFile.write(readings, notes: part, to: recording)
            let back = try RecordingFile.read(recording)
            equal(back.samples.count, readings.count, "readings read back:")
            equal(back.notes, part, "notes read back:")
            check(abs((back.samples.last?.wh ?? 0) - (readings.last?.wh ?? -1)) < 1e-6, "energy total read back")
            // Saved again with nothing to note: no stale notes file is left beside it.
            try RecordingFile.write(readings, notes: Notes(), to: recording)
            check(!FileManager.default.fileExists(atPath: RecordingFile.notesURL(for: recording).path), "no notes, no notes file")
            equal(try RecordingFile.read(recording).notes, Notes(), "and none are read")
            // Notes with only an empty list of cut-offs count as nothing.
            var none = Notes()
            none.cutOffs = []
            check(none.isEmpty, "an empty list of cut-offs is nothing to keep")
            // A notes file from before recordings (no cut-offs in it) still reads.
            try Data(#"{"markers":[{"id":"00000000-0000-0000-0000-000000000001","time":10,"name":"a"}],"ranges":[]}"#.utf8).write(to: file)
            let old = Notes.load(from: file)
            equal(old.markers.count, 1, "an older notes file:")
            check(old.cutOffs == nil, "has no cut-offs")
        } catch {
            check(false, "recording failed: \(error)")
        }
        check(RecordingFile.name(for: Date(timeIntervalSince1970: 1_796_600_000)).hasPrefix("KA3005P 2026-12-0"), "a name with the date: \(RecordingFile.name(for: Date(timeIntervalSince1970: 1_796_600_000)))")
        check(!RecordingFile.name(for: Date(), suffix: " selection").contains(":"), "no colons in a file name")

        // Clock times: today without the day, another day with it.
        let now = Date()
        let today = MeasureText.clock(now.timeIntervalSince1970, now: now)
        let earlier = MeasureText.clock(now.timeIntervalSince1970 - 3 * 86_400, now: now)
        check(!today.contains(","), "today has no day: \(today)")
        check(earlier.contains(",") && earlier.hasSuffix(today), "another day has one: \(earlier)")

        finish("MeasureTests")
    }
}
