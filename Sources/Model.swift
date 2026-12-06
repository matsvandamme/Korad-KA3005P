// App state. Published state lives on the main thread; the instrument is touched
// only on `queue`, so polling, user commands, sequences and API calls never
// interleave on the wire.

import AppKit
import Foundation
import UserNotifications

struct Sample {
    let t: Date
    let v: Double
    let i: Double
    var p: Double { v * i }
}

/// Soft limits and automatic cut-offs. Every setpoint path goes through PSUModel.apply,
/// which enforces maxVolts/maxAmps; the cut-offs are checked on every reading.
struct Limits: Codable, Equatable {
    var maxVolts = KA3005P.maxVolts
    var maxAmps = KA3005P.maxAmps
    var timerOn = false
    var timerMinutes = 10.0
    var tripOn = false
    var tripAmps = 1.0
    var tripSeconds = 1.0
    var ahOn = false
    var ahLimit = 1.0
    var whOn = false
    var whLimit = 10.0

    func clamped() -> Limits {
        var l = self
        l.maxVolts = min(max(l.maxVolts, 0), KA3005P.maxVolts)
        l.maxAmps = min(max(l.maxAmps, 0), KA3005P.maxAmps)
        l.timerMinutes = max(l.timerMinutes, 0.1)
        l.tripAmps = min(max(l.tripAmps, 0.001), KA3005P.maxAmps)
        l.tripSeconds = max(l.tripSeconds, 0)
        l.ahLimit = max(l.ahLimit, 0.0001)
        l.whLimit = max(l.whLimit, 0.0001)
        return l
    }
}

struct Step: Codable, Identifiable, Equatable {
    var id = UUID()
    var volts = 5.0
    var amps = 0.5
    var seconds = 10.0
    var output = true
}

final class PSUModel: ObservableObject {
    typealias Done = (String?) -> Void

    static let quickVolts = [1.8, 3.3, 5.0, 9.0, 12.0, 24.0]
    private static let historyCap = 60_000  // ~5 h at the poll rate

    // Connection
    @Published var ports: [String] = []
    @Published var selectedPort = ""
    @Published var idn: String?
    @Published var connecting = false
    @Published var error: String?
    @Published var apiStatus = "Starting…"

    // Live readings
    @Published var vset = 0.0
    @Published var iset = 0.0
    @Published var vout = 0.0
    @Published var iout = 0.0
    @Published var outputOn = false
    @Published var cv = true
    // STATUS? doesn't report OVP/OCP, so these are nil until set from this app.
    @Published var ovp: Bool?
    @Published var ocp: Bool?

    // Totals, history, logging
    @Published var ah = 0.0
    @Published var wh = 0.0
    @Published var outputOnSince: Date?
    @Published private(set) var history: [Sample] = []
    @Published var logURL: URL?

    // Safety and notifications
    @Published var limits: Limits {
        didSet {
            let c = limits.clamped()
            if c != limits { limits = c; return }
            persist(limits, "limits")
        }
    }
    @Published var notificationsOn: Bool {
        didSet {
            UserDefaults.standard.set(notificationsOn, forKey: "notifications")
            if notificationsOn { UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in } }
        }
    }
    @Published var lastTrip: String?
    @Published var message: String?

    // Sequence
    @Published var steps: [Step] { didSet { persist(steps, "steps") } }
    @Published var seqRunning = false
    @Published var seqIndex: Int?
    @Published var seqStepStarted: Date?
    @Published var seqLoop = false
    @Published var seqOffAtEnd = true

    // Setpoint text fields (here because @State needs a macro plugin the Command Line Tools lack)
    @Published var voltsText = ""
    @Published var ampsText = ""

    // Step sizes for the +/- buttons
    static let voltSteps = [0.01, 0.1, 1.0]
    static let ampSteps = [0.001, 0.01, 0.1]
    @Published var voltStep: Double { didSet { UserDefaults.standard.set(voltStep, forKey: "voltStep") } }
    @Published var ampStep: Double { didSet { UserDefaults.standard.set(ampStep, forKey: "ampStep") } }

    var connected: Bool { idn != nil }
    var logging: Bool { logURL != nil }
    var power: Double { vout * iout }
    var mode: String { outputOn ? (cv ? "CV" : "CC") : "OFF" }

    private let queue = DispatchQueue(label: "ka3005p.serial")
    private var psu: KA3005P?  // queue only
    private var timer: Timer?
    private var pollInFlight = false
    private var pollCount = 0
    private(set) var lastPath = ""
    private var autoReconnect = false
    private var nextRetry = Date.distantPast
    private var lastSample: Date?
    private var overSince: Date?
    private var expectingOff = false
    private var lastCCNotice = Date.distantPast
    private var logHandle: FileHandle?
    private var logStart = Date()
    // Last value asked for by +/-, so rapid clicks build on each other instead of
    // on a readback that hasn't caught up yet. Cleared once no nudges are in flight.
    private var targetVolts: Double?
    private var targetAmps: Double?
    private var voltNudges = 0
    private var ampNudges = 0

    init() {
        let d = UserDefaults.standard
        voltStep = PSUModel.voltSteps.contains(d.double(forKey: "voltStep")) ? d.double(forKey: "voltStep") : 0.1
        ampStep = PSUModel.ampSteps.contains(d.double(forKey: "ampStep")) ? d.double(forKey: "ampStep") : 0.01
        limits = PSUModel.load("limits") ?? Limits()
        steps = PSUModel.load("steps") ?? [Step(volts: 3.3, amps: 0.5, seconds: 5), Step(volts: 5, amps: 0.5, seconds: 5)]
        notificationsOn = UserDefaults.standard.bool(forKey: "notifications")
        refreshPorts()
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        if selectedPort.contains("usbmodemNT") { connect() }
    }

    // MARK: Persistence

    private func persist<T: Encodable>(_ value: T, _ key: String) {
        if let d = try? JSONEncoder().encode(value) { UserDefaults.standard.set(d, forKey: key) }
    }

    private static func load<T: Decodable>(_ key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    // MARK: Connection

    func refreshPorts() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: "/dev")) ?? []
        let found = names.filter { $0.hasPrefix("cu.usbmodem") }.sorted().map { "/dev/" + $0 }
        if found != ports { ports = found }
        if !ports.contains(selectedPort) {
            selectedPort = ports.first { $0.contains("usbmodemNT") } ?? ports.first ?? ""
        }
    }

    func connect() {
        guard !selectedPort.isEmpty, !connecting else { return }
        lastPath = selectedPort
        autoReconnect = true
        open(lastPath)
    }

    func disconnect() {
        autoReconnect = false
        stopSequence(turnOff: false)
        idn = nil
        queue.async { self.psu = nil }
    }

    private func open(_ path: String) {
        connecting = true
        queue.async {
            do {
                let dev = try KA3005P(path: path)
                let id = try dev.identify()
                guard id.hasPrefix("KORAD") else { throw PSUError.notKorad(id) }
                let r = try dev.readAll()
                self.psu = dev
                DispatchQueue.main.async {
                    self.connecting = false
                    self.selectedPort = path
                    self.idn = id
                    self.error = nil
                    self.lastSample = nil
                    self.ingest(r)
                }
            } catch {
                DispatchQueue.main.async {
                    self.connecting = false
                    self.error = error.localizedDescription
                    if case PSUError.notKorad = error { self.autoReconnect = false }
                    self.nextRetry = Date().addingTimeInterval(2)
                }
            }
        }
    }

    private func lost(_ error: Error) {
        let wasConnected = connected
        idn = nil
        self.error = error.localizedDescription
        nextRetry = Date().addingTimeInterval(2)
        if seqRunning { seqRunning = false; seqIndex = nil }
        if wasConnected { post("USB link lost", error.localizedDescription) }
    }

    private func tick() {
        refreshPorts()
        if connected {
            guard !pollInFlight else { return }
            pollInFlight = true
            pollCount += 1
            // Re-read setpoints now and then in case someone turns the front-panel knob.
            let full = pollCount % 4 == 0
            run({ full ? try $0.readAll() : try $0.measure() }) { _ in self.pollInFlight = false }
        } else if autoReconnect, !connecting, Date() > nextRetry,
                  FileManager.default.fileExists(atPath: lastPath) {
            open(lastPath)
        }
    }

    /// Runs `body` on the serial queue, ingests its reading on main, then calls `done` with an error or nil.
    private func run(_ body: @escaping (KA3005P) throws -> Reading?, done: Done? = nil) {
        queue.async {
            guard let dev = self.psu else { DispatchQueue.main.async { done?("Not connected") }; return }
            do {
                let r = try body(dev)
                DispatchQueue.main.async {
                    if let r { self.ingest(r) }
                    done?(nil)
                }
            } catch {
                self.psu = nil
                DispatchQueue.main.async {
                    self.lost(error)
                    done?(error.localizedDescription)
                }
            }
        }
    }

    @discardableResult
    private func reject(_ msg: String, _ done: Done?) -> String {
        message = msg
        done?(msg)
        return msg
    }

    // MARK: Commands

    /// The single path for setpoint changes; enforces the soft limits.
    @discardableResult
    func apply(volts: Double? = nil, amps: Double? = nil, done: Done? = nil) -> String? {
        if let v = volts, !(0...limits.maxVolts).contains(v) {
            return reject(String(format: "Voltage must be 0–%.2f V (soft limit)", limits.maxVolts), done)
        }
        if let a = amps, !(0...limits.maxAmps).contains(a) {
            return reject(String(format: "Current must be 0–%.3f A (soft limit)", limits.maxAmps), done)
        }
        guard connected else { return reject("Not connected", done) }
        message = nil
        // Current first, so raising both never briefly runs at the new voltage with the old limit.
        run({ dev in
            if let a = amps { try dev.setCurrent(a) }
            if let v = volts { try dev.setVoltage(v) }
            return try dev.readAll()
        }, done: done)
        return nil
    }

    /// Steps the voltage setpoint by `steps` × voltStep, clamped to 0…soft limit.
    func nudgeVolts(_ steps: Int) {
        let base = targetVolts ?? vset
        let v = min(max(((base + Double(steps) * voltStep) * 100).rounded() / 100, 0), limits.maxVolts)
        guard abs(v - base) > 0.0001 else { return }
        targetVolts = v
        voltNudges += 1
        apply(volts: v) { _ in
            self.voltNudges -= 1
            if self.voltNudges == 0 { self.targetVolts = nil }
        }
    }

    /// Steps the current limit by `steps` × ampStep, clamped to 0…soft limit.
    func nudgeAmps(_ steps: Int) {
        let base = targetAmps ?? iset
        let a = min(max(((base + Double(steps) * ampStep) * 1000).rounded() / 1000, 0), limits.maxAmps)
        guard abs(a - base) > 0.00001 else { return }
        targetAmps = a
        ampNudges += 1
        apply(amps: a) { _ in
            self.ampNudges -= 1
            if self.ampNudges == 0 { self.targetAmps = nil }
        }
    }

    func setOutput(_ on: Bool, done: Done? = nil) {
        guard connected else { reject("Not connected", done); return }
        if on {
            if vset > limits.maxVolts + 0.001 || iset > limits.maxAmps + 0.0005 {
                reject("Setpoints exceed the soft limits; lower them first", done)
                return
            }
            lastTrip = nil
        } else {
            expectingOff = true
        }
        message = nil
        run({ dev in
            try dev.setOutput(on)
            usleep(200_000)  // let the output settle before reading back
            return try dev.readAll()
        }, done: done)
    }

    func setProtection(ovp: Bool? = nil, ocp: Bool? = nil, done: Done? = nil) {
        guard connected else { reject("Not connected", done); return }
        run({ dev in
            if let o = ovp { try dev.setOVP(o) }
            if let o = ocp { try dev.setOCP(o) }
            return try dev.measure()
        }, done: { err in
            if err == nil {
                if let o = ovp { self.ovp = o }
                if let o = ocp { self.ocp = o }
            }
            done?(err)
        })
    }

    func recall(_ slot: Int, done: Done? = nil) {
        guard (1...5).contains(slot) else { reject("Memory slot must be 1–5", done); return }
        guard connected else { reject("Not connected", done); return }
        guard !outputOn else { reject("Turn the output off before recalling a memory", done); return }
        run({ dev in
            try dev.recall(slot)
            usleep(100_000)
            return try dev.readAll()
        }, done: { err in
            if err == nil, self.vset > self.limits.maxVolts || self.iset > self.limits.maxAmps {
                self.message = "M\(slot) exceeds the soft limits; output stays locked until you lower it"
            }
            done?(err)
        })
    }

    func save(_ slot: Int, done: Done? = nil) {
        guard (1...5).contains(slot) else { reject("Memory slot must be 1–5", done); return }
        guard connected else { reject("Not connected", done); return }
        run({ dev in
            try dev.save(slot)
            return try dev.readAll()
        }, done: { err in
            if err == nil { self.message = "Saved current setpoints to M\(slot)" }
            done?(err)
        })
    }

    private func emergencyOff(_ reason: String) {
        lastTrip = reason
        expectingOff = true
        stopSequence(turnOff: false)
        run { dev in
            try dev.setOutput(false)
            usleep(200_000)
            return try dev.readAll()
        }
        post("Output switched off", reason)
    }

    func resetTotals() {
        ah = 0
        wh = 0
    }

    // MARK: Readings

    private func ingest(_ r: Reading) {
        let now = Date()
        let wasOn = outputOn
        let wasCV = cv
        if let v = r.vset { vset = v }
        if let a = r.iset { iset = a }
        vout = r.vout
        iout = r.iout
        outputOn = r.status & 0x40 != 0
        cv = r.status & 0x01 != 0

        if wasOn, outputOn, let last = lastSample {
            let dt = now.timeIntervalSince(last)
            if dt < 5 {
                ah += iout * dt / 3600
                wh += vout * iout * dt / 3600
            }
        }
        lastSample = now
        history.append(Sample(t: now, v: vout, i: iout))
        if history.count > Self.historyCap { history.removeFirst(Self.historyCap / 10) }
        writeLogRow(now)

        if outputOn, !wasOn {
            outputOnSince = now
            overSince = nil
        }
        if wasOn, !outputOn {
            outputOnSince = nil
            if !expectingOff {
                post("Output switched off", "The supply turned its output off (OVP/OCP trip or front panel).")
                stopSequence(turnOff: false)
            }
        }
        if !outputOn { expectingOff = false }
        if wasOn, outputOn, wasCV, !cv, now.timeIntervalSince(lastCCNotice) > 30 {
            lastCCNotice = now
            post("Current limit reached", String(format: "Now in CC mode at %.3f A, %.2f V.", iout, vout))
        }

        checkSafety(now)
        advanceSequence(now)
    }

    private func checkSafety(_ now: Date) {
        guard outputOn, !expectingOff else { return }
        let l = limits
        var reason: String?
        if vset > l.maxVolts + 0.001 {
            reason = String(format: "Voltage setpoint %.2f V is above the %.2f V soft limit", vset, l.maxVolts)
        } else if iset > l.maxAmps + 0.0005 {
            reason = String(format: "Current setpoint %.3f A is above the %.3f A soft limit", iset, l.maxAmps)
        }
        if reason == nil, l.timerOn, let since = outputOnSince, now.timeIntervalSince(since) >= l.timerMinutes * 60 {
            reason = String(format: "Timer: output was on for %g min", l.timerMinutes)
        }
        if l.tripOn, iout >= l.tripAmps {
            if overSince == nil { overSince = now }
            if reason == nil, now.timeIntervalSince(overSince!) >= l.tripSeconds {
                reason = String(format: "Current %.3f A ≥ %.3f A for %g s", iout, l.tripAmps, l.tripSeconds)
            }
        } else {
            overSince = nil
        }
        if reason == nil, l.ahOn, ah >= l.ahLimit {
            reason = String(format: "Charge reached %.4f Ah", ah)
        }
        if reason == nil, l.whOn, wh >= l.whLimit {
            reason = String(format: "Energy reached %.4f Wh", wh)
        }
        if let reason { emergencyOff(reason) }
    }

    // MARK: History and logging

    /// History for the chart: the last `window` seconds, bucketed to ~`points` samples,
    /// keeping each bucket's highest-current sample so short spikes stay visible.
    func chartData(window: TimeInterval?, points: Int = 600) -> [Sample] {
        var lo = 0
        if let window {
            let start = Date().addingTimeInterval(-window)
            var hi = history.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if history[mid].t < start { lo = mid + 1 } else { hi = mid }
            }
        }
        let slice = history[lo...]
        guard slice.count > points else { return Array(slice) }
        let bucket = Int((Double(slice.count) / Double(points)).rounded(.up))
        var out: [Sample] = []
        out.reserveCapacity(points + 1)
        var i = slice.startIndex
        while i < slice.endIndex {
            let end = min(i + bucket, slice.endIndex)
            out.append(slice[i..<end].max { $0.i < $1.i }!)
            i = end
        }
        return out
    }

    func history(seconds: Double) -> [Sample] { chartData(window: seconds, points: 500) }

    func clearHistory() { history.removeAll() }

    private static let csvHeader = "time,elapsed_s,set_v,set_a,volts,amps,watts,mode,amp_hours,watt_hours\n"

    static var logDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("KA3005P/logs", isDirectory: true)
    }

    func startLogging() {
        let dir = Self.logDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        let url = dir.appendingPathComponent("ka3005p-\(f.string(from: Date())).csv")
        FileManager.default.createFile(atPath: url.path, contents: Data(Self.csvHeader.utf8))
        guard let h = try? FileHandle(forWritingTo: url) else { message = "Can't write \(url.path)"; return }
        h.seekToEndOfFile()
        logHandle = h
        logStart = Date()
        logURL = url
    }

    func stopLogging() {
        try? logHandle?.close()
        logHandle = nil
        logURL = nil
    }

    private func csvRow(_ s: Sample, since start: Date) -> String {
        String(format: "%@,%.3f,%.2f,%.3f,%.2f,%.3f,%.3f,%@,%.6f,%.6f\n",
               ISO8601DateFormatter.string(from: s.t, timeZone: .current, formatOptions: [.withInternetDateTime, .withFractionalSeconds]),
               s.t.timeIntervalSince(start), vset, iset, s.v, s.i, s.p, mode, ah, wh)
    }

    private func writeLogRow(_ now: Date) {
        guard let h = logHandle, let last = history.last else { return }
        h.write(Data(csvRow(last, since: logStart).utf8))  // unbuffered: survives a crash
    }

    func exportHistory() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "ka3005p-history.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url, let first = history.first else { return }
        var csv = "time,elapsed_s,volts,amps,watts\n"
        for s in history {
            csv += String(format: "%@,%.3f,%.2f,%.3f,%.3f\n",
                          ISO8601DateFormatter.string(from: s.t, timeZone: .current, formatOptions: [.withInternetDateTime, .withFractionalSeconds]),
                          s.t.timeIntervalSince(first.t), s.v, s.i, s.p)
        }
        do { try csv.write(to: url, atomically: true, encoding: .utf8) } catch { message = error.localizedDescription }
    }

    // MARK: Notifications

    func post(_ title: String, _ body: String) {
        guard notificationsOn else { return }
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    // MARK: Sequences

    var seqRemaining: Double? {
        guard seqRunning, let i = seqIndex, i < steps.count, let started = seqStepStarted else { return nil }
        return max(0, steps[i].seconds - Date().timeIntervalSince(started))
    }

    func startSequence() {
        guard connected, !steps.isEmpty, !seqRunning else { return }
        if let bad = steps.firstIndex(where: { $0.volts > limits.maxVolts || $0.amps > limits.maxAmps || $0.volts < 0 || $0.amps < 0 }) {
            message = "Step \(bad + 1) is outside the soft limits"
            return
        }
        message = nil
        lastTrip = nil
        seqRunning = true
        enterStep(0)
    }

    func stopSequence(turnOff: Bool) {
        guard seqRunning else { return }
        seqRunning = false
        seqIndex = nil
        seqStepStarted = nil
        if turnOff { setOutput(false) }
    }

    private func enterStep(_ i: Int) {
        let s = steps[i]
        seqIndex = i
        seqStepStarted = nil  // set once the step's commands have gone out
        if !s.output && outputOn { expectingOff = true }
        run({ dev in
            try dev.setCurrent(s.amps)
            try dev.setVoltage(s.volts)
            try dev.setOutput(s.output)
            usleep(100_000)
            return try dev.readAll()
        }, done: { err in
            guard self.seqRunning, self.seqIndex == i else { return }
            if let err { self.stopSequence(turnOff: false); self.message = "Sequence stopped: \(err)" } else { self.seqStepStarted = Date() }
        })
    }

    private func advanceSequence(_ now: Date) {
        guard seqRunning, let i = seqIndex, let started = seqStepStarted,
              i < steps.count, now.timeIntervalSince(started) >= steps[i].seconds else { return }
        if i + 1 < steps.count {
            enterStep(i + 1)
        } else if seqLoop {
            enterStep(0)
        } else {
            stopSequence(turnOff: seqOffAtEnd)
            post("Sequence finished", "\(steps.count) steps done\(seqOffAtEnd ? ", output off" : "").")
        }
    }

    func addRamp(from: Double, to: Double, step: Double, dwell: Double, amps: Double) {
        guard step > 0, dwell > 0 else { message = "Ramp step and dwell must be above zero"; return }
        let n = Int((abs(to - from) / step + 1e-9).rounded(.down))
        guard n < 1000 else { message = "Ramp would create more than 1000 steps"; return }
        let dir = to >= from ? 1.0 : -1.0
        var volts = (0...n).map { from + dir * Double($0) * step }
        if abs(volts.last! - to) > 1e-6 { volts.append(to) }
        steps += volts.map { Step(volts: ($0 * 100).rounded() / 100, amps: amps, seconds: dwell, output: true) }
    }

    // MARK: API

    func statusDict() -> [String: Any] {
        [
            "connected": connected,
            "idn": idn ?? NSNull(),
            "port": lastPath,
            "set_volts": vset,
            "set_amps": iset,
            "volts": vout,
            "amps": iout,
            "watts": power,
            "output": outputOn,
            "mode": mode,
            "ovp": ovp.map { $0 as Any } ?? NSNull(),
            "ocp": ocp.map { $0 as Any } ?? NSNull(),
            "amp_hours": ah,
            "watt_hours": wh,
            "limits": ["max_volts": limits.maxVolts, "max_amps": limits.maxAmps],
            "sequence": ["running": seqRunning, "step": seqIndex.map { ($0 + 1) as Any } ?? NSNull(), "steps": steps.count],
            "last_trip": lastTrip ?? NSNull(),
        ]
    }
}
