// sources: Sources/Sample.swift Sources/SampleStore.swift Sources/CSV.swift

import Foundation

@main enum CSVTests {
    static func samples(_ n: Int, step: Double = 0.15) -> ContiguousArray<Sample> {
        let t0 = Date(timeIntervalSince1970: 1_796_600_000.123)
        var ah = 0.0, wh = 0.0
        return ContiguousArray((0..<n).map { k in
            let v = Double(k % 3000) / 100, i = Double(k % 5000) / 1000
            let on = k % 500 >= 20
            if on, k % 500 > 20 { ah += i * step / 3600; wh += v * i * step / 3600 }
            var s = Sample(t: t0.addingTimeInterval(Double(k) * step), v: on ? v : 0, i: on ? i : 0, vset: 12, iset: 1.5,
                           on: on, cc: k % 7 == 0, ah: ah, wh: wh)
            if k == 0 { s.flags.insert(.gapBefore) }
            return s
        })
    }

    static func same(_ a: Sample, _ b: Sample) -> Bool {
        abs(a.time - b.time) < 0.0011 && a.v == b.v && a.i == b.i && a.vset == b.vset && a.iset == b.iset
            && a.mode == b.mode && abs(a.ah - b.ah) < 1e-6 && abs(a.wh - b.wh) < 1e-6
            && a.flags.contains(.gapBefore) == b.flags.contains(.gapBefore)
    }

    static func main() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("ka3005p-csvtests-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        // A row, as the log has always written it.
        let time = HistoryCSV.timeFormatter()
        let one = Sample(t: Date(timeIntervalSince1970: 1_796_600_000.5), v: 12.35, i: 0.695, vset: 12.35, iset: 1, on: true, cc: false, ah: 0.001234, wh: 0.015)
        let row = HistoryCSV.row(one, since: 1_796_599_990.5, time: time)
        check(row.hasSuffix(",10.000,12.35,1.000,12.35,0.695,8.583,CV,0.001234,0.015000,54.000\n"), "row: \(row)")
        check(row.hasPrefix(time.string(from: one.t) + ","), "row starts with the timestamp")
        equal(HistoryCSV.header.split(separator: ",").count, 11, "columns")
        check(HistoryCSV.header.hasSuffix(",amp_hours,watt_hours,joules\n"), "joules is the last column, after those that were there before")

        // Written and read back: the same readings, across the writer's chunk boundary.
        for n in [1, 2, 4095, 4096, 4097, 10_000] {
            let url = dir.appendingPathComponent("h\(n).csv")
            let data = samples(n)
            try HistoryCSV.write(data, to: url)
            let text = try String(contentsOf: url, encoding: .utf8)
            equal(text.split(separator: "\n").count, n + 1, "\(n) rows plus header")
            let back = try HistoryCSV.read(url)
            equal(back.count, n, "rows read back")
            check(zip(data, back).allSatisfy(same), "\(n) rows: read back differently")
        }
        equal(try fm.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".tmp") }.count, 0, "temporary files left behind")

        // An existing file is replaced; an empty history writes no file.
        let url = dir.appendingPathComponent("replace.csv")
        try "old".write(to: url, atomically: true, encoding: .utf8)
        try HistoryCSV.write(samples(3), to: url)
        check(try String(contentsOf: url, encoding: .utf8).hasPrefix("time,"), "existing file replaced")
        let empty = dir.appendingPathComponent("empty.csv")
        try HistoryCSV.write(ContiguousArray<Sample>(), to: empty)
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

        // The five-column export of 2.9 and earlier: mode and totals are worked out.
        let old = """
        time,elapsed_s,volts,amps,watts
        2026-12-07T10:00:00.000+01:00,0.000,0.00,0.000,0.000
        2026-12-07T10:00:01.000+01:00,1.000,5.00,0.500,2.500
        2026-12-07T10:00:02.000+01:00,2.000,5.00,0.500,2.500
        2026-12-07T10:00:03.000+01:00,3.000,5.00,0.500,2.500
        2026-12-07T10:00:13.000+01:00,13.000,5.00,0.500,2.500
        """
        let o = try HistoryCSV.parse(old)
        equal(o.count, 5)
        equal(o.map(\.mode), ["OFF", "CV", "CV", "CV", "CV"])
        check(abs(o[3].ah - 2 * 0.5 / 3600) < 1e-12, "Ah added up while on: \(o[3].ah)")
        check(abs(o[4].ah - o[3].ah) < 1e-12, "nothing added across a 10 s break")
        equal(o.map { $0.flags.contains(.gapBefore) }, [true, false, false, false, true], "gaps")
        check(abs(o[1].time - o[0].time - 1) < 1e-9, "times from elapsed_s")

        // Windows line endings, a last line cut short, a line that isn't a reading.
        let rough = "time,elapsed_s,set_v,set_a,volts,amps,watts,mode,amp_hours,watt_hours\r\n"
            + "2026-12-07T10:00:00.000+01:00,0.000,5.00,1.000,5.00,0.100,0.500,CV,0.000000,0.000000\r\n"
            + "not,a,row\r\n"
            + "2026-12-07T10:00:00.150+01:00,0.150,5.00,1.000,4.99,1.000,4.990,CC,0.000042,0.000208\r\n"
            + "2026-12-07T10:00:00.300+01:00,0.300,5.00,1.0"
        let r = try HistoryCSV.parse(rough)
        equal(r.count, 2, "two good rows")
        equal(r[1].mode, "CC"); equal(r[1].v, 4.99); equal(r[1].iset, 1.0)

        // Not ours.
        for bad in ["", "a,b,c\n1,2,3\n", "time,elapsed_s,volts,amps,watts\n"] {
            var threw = false
            do { _ = try HistoryCSV.parse(bad) } catch { threw = true }
            check(threw, "should be refused: \(bad.prefix(20))")
        }

        // A full day: written and read in a time that suits a background task.
        let day = samples(570_000)
        let big = dir.appendingPathComponent("day.csv")
        var t = Date()
        try HistoryCSV.write(day, to: big)
        let wrote = Date().timeIntervalSince(t)
        let size = (try fm.attributesOfItem(atPath: big.path)[.size] as? Int) ?? 0
        t = Date()
        let back = try HistoryCSV.read(big)
        let readTime = Date().timeIntervalSince(t)
        print(String(format: "  570,000 rows: written in %.2f s (%.1f MB), read in %.2f s", wrote, Double(size) / 1e6, readTime))
        equal(back.count, day.count)
        check(same(day[day.count - 1], back[back.count - 1]), "last row of the day")
        check(wrote < 10 && readTime < 10, "a day takes too long: \(wrote) s / \(readTime) s")
        finish("CSVTests")
    }
}
