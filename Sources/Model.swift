// App state. Published state lives on the main thread; the instrument is touched
// only on `queue`, so polling, user commands, sequences and API calls never
// interleave on the wire.

import AppKit
import Foundation
import UserNotifications

/// A point on the charts: the average of the readings in one time slot.
struct ChartPoint {
    let t: Date
    let v: Double
    let i: Double
    let p: Double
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

    static let quickVolts = [1.8, 3.3, 5.0, 9.0, 12.0, 24.0, 30.0]
    static let quickAmps = [0.05, 0.1, 0.5, 1.0, 2.0, 5.0]
    private static let historyCap = 600_000  // ~24 h at ~6.7 readings per second, ~35 MB

    // Demo mode: a simulated supply (Simulator.swift) stands in for the real one. Never
    // remembered between launches, and no serial port is opened while it's on.
    @Published private(set) var demo = Prefs.startInDemo
    @Published private(set) var demoLoad = Prefs.startLoad
    /// The real readings, set aside while demo mode fills the charts with simulated ones.
    private var historyBeforeDemo: [Sample]?
    /// Goes up when the supply being talked to changes (demo mode on or off). An answer from
    /// the previous one that arrives afterwards is dropped instead of being taken for a reading.
    private var deviceEpoch = 0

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
    // The supply can't report OVP or OCP, so the app keeps the last choice and sends it on
    // every connect: what's shown is then what the supply has.
    @Published var ovp: Bool { didSet { Prefs.store.set(ovp, forKey: "ovp") } }
    @Published var ocp: Bool { didSet { Prefs.store.set(ocp, forKey: "ocp") } }

    // Soft start / soft end: ramp the voltage up when the output is switched on, and down
    // before it's switched off
    static let rampSeconds = 0.2...60.0
    @Published var softStart: Bool { didSet { Prefs.store.set(softStart, forKey: "softStart") } }
    @Published var softStartSeconds: Double {
        didSet {
            let c = softStartSeconds.clamped(to: Self.rampSeconds)
            if c != softStartSeconds { softStartSeconds = c; return }
            Prefs.store.set(softStartSeconds, forKey: "softStartSeconds")
        }
    }
    @Published var softEnd: Bool { didSet { Prefs.store.set(softEnd, forKey: "softEnd") } }
    @Published var softEndSeconds: Double {
        didSet {
            let c = softEndSeconds.clamped(to: Self.rampSeconds)
            if c != softEndSeconds { softEndSeconds = c; return }
            Prefs.store.set(softEndSeconds, forKey: "softEndSeconds")
        }
    }
    @Published private(set) var ramp: Ramp?
    @Published var portDevices: [String: USBDevice] = [:]

    // Memory editor: M1–M5 as last read from the supply (nil = not read yet)
    @Published var memories: [MemorySlot?] = Array(repeating: nil, count: 5)
    @Published var memoryBusy = false

    // Battery charger
    @Published var charge: ChargeSettings { didSet { persist(charge, "charge") } }
    @Published var chargePhase = ChargePhase.idle
    @Published var chargeStarted: Date?
    @Published var chargeNote: String?

    // Keyboard: the Supply menu asks the front panel to focus a setpoint field
    @Published var focusRequest: SetpointField?

    // Totals, history, logging
    @Published var ah = 0.0
    @Published var wh = 0.0
    @Published var outputOnSince: Date?
    /// Not @Published: Published's accessor has no in-place modify, so every append copied the
    /// whole array (up to 34 MB per reading at a full day). Views follow `historyRevision`.
    private(set) var history: [Sample] = []
    /// Counts readings and clears: the charts' signal that there's something new to draw.
    @Published private(set) var historyRevision = 0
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
            Prefs.store.set(notificationsOn, forKey: "notifications")
            if notificationsOn { UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in } }
        }
    }
    /// Safety tab edits not applied yet (nil = none); applied in one go with Apply Changes.
    @Published var limitsDraft: Limits?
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

    var connected: Bool { idn != nil }
    var logging: Bool { logURL != nil }
    var power: Double { vout * iout }
    var mode: String { outputOn ? (cv ? "CV" : "CC") : "OFF" }

    private let queue = DispatchQueue(label: "ka3005p.serial")
    private var psu: (any PSUDevice)?  // queue only
    private var timer: Timer?
    private var pollInFlight = false
    private var pollCount = 0
    /// Ports that answered *IDN? with something other than a Korad; skipped until they disappear.
    private var notKoradPorts: Set<String> = []
    private var nextRetry = Date.distantPast
    private var nextPortScan = Date.distantPast
    private var lastSample: Date?
    private var overSince: Date?
    var expectingOff = false  // set before any OUT0 this app sends, so it isn't reported as unexpected
    private var onStreak = 0
    private var offStreak = 0
    private var confirmedOn = false
    private var lastCCNotice = Date.distantPast
    private var logHandle: FileHandle?
    private var logStart = Date()
    // Charger state (Charger.swift)
    var chargeCommandPending = false
    var chargeEndSince: Date?
    var chargeSawCC = false
    var chargeChecked = false  // first-reading checks (over-discharge, above storage level) done

    init() {
        let d = Prefs.store
        // Factory settings until the user picks something.
        ovp = d.object(forKey: "ovp") as? Bool ?? false
        ocp = d.object(forKey: "ocp") as? Bool ?? false
        softStart = d.bool(forKey: "softStart")
        softStartSeconds = d.object(forKey: "softStartSeconds") as? Double ?? 1.0
        d.removeObject(forKey: "appearance")  // the app follows macOS (was an app setting before 2.7)
        softEnd = d.bool(forKey: "softEnd")
        softEndSeconds = d.object(forKey: "softEndSeconds") as? Double ?? 1.0
        charge = PSUModel.load("charge") ?? ChargeSettings()
        // Clamped here because didSet doesn't run in init (a saved 5.1 A limit comes down to 5 A).
        limits = (PSUModel.load("limits") ?? Limits()).clamped()
        steps = PSUModel.load("steps") ?? [Step(volts: 3.3, amps: 0.5, seconds: 5), Step(volts: 5, amps: 0.5, seconds: 5)]
        notificationsOn = Prefs.store.bool(forKey: "notifications")
        if let hours = Prefs.startHistoryHours { history = Self.madeUpHistory(hours: min(hours, 24)) }
        refreshPorts()
        // A reading cycle (VOUT, IOUT, STATUS) takes ~0.12 s, so this polls about 6 times a second.
        let t = Timer(timeInterval: 0.15, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // MARK: Persistence

    func persist<T: Encodable>(_ value: T, _ key: String) {
        if let d = try? JSONEncoder().encode(value) { Prefs.store.set(d, forKey: key) }
    }

    private static func load<T: Decodable>(_ key: String) -> T? {
        Prefs.store.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    // MARK: Connection

    /// The KA3005P's USB IDs (vendor 0x0416, product 0x5011, "USB Virtual COM").
    static func isKorad(_ path: String, _ device: USBDevice?) -> Bool {
        hasKoradIDs(device) || path.contains("usbmodemNT")  // the serial number in the name, for other firmware
    }

    static func hasKoradIDs(_ device: USBDevice?) -> Bool {
        device?.vendorID == 0x0416 && device?.productID == 0x5011
    }

    /// Finds the supply among the serial ports. Only a port that looks like a KA3005P is ever
    /// opened: opening another board's port can reset it.
    func refreshPorts() {
        if Prefs.testCopy { return }  // a test copy never sees, so never opens, a real port
        let names = (try? FileManager.default.contentsOfDirectory(atPath: "/dev")) ?? []
        let found = names.filter { $0.hasPrefix("cu.usbmodem") }.sorted().map { "/dev/" + $0 }
        if found != ports {
            // A port that just appeared belongs to a device that's still starting up: give it a moment.
            if !Set(found).subtracting(ports).isEmpty { nextRetry = max(nextRetry, Date().addingTimeInterval(1.5)) }
            ports = found
            notKoradPorts.formIntersection(found)
        }
        // Look up ports without USB details again: right after a device appears they can be missing.
        var devices = portDevices.filter { ports.contains($0.key) }
        for p in ports where devices[p] == nil {
            if let d = usbDevice(p) { devices[p] = d }
        }
        if devices != portDevices { portDevices = devices }  // publish only real changes
        if connected, !demo, ports.contains(selectedPort) { return }
        let supply = ports.first { Self.isKorad($0, portDevices[$0]) && !notKoradPorts.contains($0) } ?? ""
        if supply != selectedPort { selectedPort = supply }
    }

    private func open(_ path: String) {
        connecting = true
        let (ovp, ocp) = (self.ovp, self.ocp)
        let (demo, load, epoch) = (self.demo, demoLoad, deviceEpoch)
        queue.async {
            do {
                let dev: any PSUDevice
                if demo {
                    let sim = SimulatedPSU()
                    sim.load = load
                    dev = sim
                } else {
                    dev = try KA3005P(path: path)
                }
                // Just after it's plugged in or switched on, the supply answers *IDN? with nothing
                // for a moment: that means "not ready yet", not "not a Korad".
                var id = try dev.identify()
                for _ in 0..<3 where id.isEmpty {
                    usleep(300_000)
                    id = try dev.identify()
                }
                if id.isEmpty { throw PSUError.io("The supply isn't answering yet") }
                guard id.hasPrefix("KORAD") else { throw PSUError.notKorad(id) }
                // Unreadable settings: apply the remembered ones so the display is true.
                try dev.setOVP(ovp)
                try dev.setOCP(ocp)
                let r = try dev.readAll()
                self.psu = dev
                DispatchQueue.main.async {
                    // Demo mode was switched on or off while this was connecting: drop it.
                    guard epoch == self.deviceEpoch else {
                        self.queue.async { if self.psu === dev { self.psu = nil } }
                        return
                    }
                    self.connecting = false
                    if !demo { self.selectedPort = path }
                    self.idn = id
                    self.error = nil
                    self.lastSample = nil
                    self.ingest(r)
                }
            } catch {
                DispatchQueue.main.async {
                    guard epoch == self.deviceEpoch else { return }
                    self.connecting = false
                    self.error = error.localizedDescription
                    // Skip a port that clearly answered as something else, but never one with the
                    // KA3005P's USB IDs.
                    if case PSUError.notKorad = error, !Self.hasKoradIDs(self.portDevices[path]) {
                        self.notKoradPorts.insert(path)
                    }
                    self.nextRetry = Date().addingTimeInterval(2)
                }
            }
        }
    }

    // MARK: Demo mode

    /// Readings for a test copy to start with (KA3005P_DEMO_HISTORY): a board that idles with
    /// bursts, the voltage changed every ten minutes, a ten-minute break every three hours.
    private static func madeUpHistory(hours: Double) -> [Sample] {
        let step = 0.15, now = Date()
        let count = Int(hours * 3600 / step)
        var out: [Sample] = []
        out.reserveCapacity(count)
        var ah = 0.0, wh = 0.0
        for k in 0..<count {
            let ago = Double(count - k) * step
            let t = Double(k) * step
            if t.truncatingRemainder(dividingBy: 10_800) > 10_200 { continue }  // switched off for a while
            let v = [3.3, 5.0, 9.0, 12.0][Int(t / 600) % 4]
            let watts = (t.truncatingRemainder(dividingBy: 4) < 0.6 ? 2.4 : 0.6) * (1 + 0.08 * sin(t / 7))
            let i = ((watts / v) * 1000).rounded() / 1000
            ah += i * step / 3600
            wh += v * i * step / 3600
            out.append(Sample(t: now.addingTimeInterval(-ago), v: v, i: i, mode: "CV", ah: ah, wh: wh))
        }
        return out
    }

    /// A real supply is plugged in (found among the ports), whether or not demo mode is on.
    var supplyFound: Bool { !selectedPort.isEmpty }

    /// Switches between the simulated supply and looking for a real one. Refused while a real
    /// supply is connected: its output would be left on with nothing watching it.
    func setDemo(_ on: Bool) {
        guard on != demo else { return }
        if on, connected { message = "Demo mode is for when no supply is connected"; return }
        deviceEpoch += 1
        connecting = false
        // Whatever was running ran on the supply that's going away.
        if seqRunning { seqRunning = false; seqIndex = nil }
        if chargeActive { chargePhase = .stopped; chargeNote = on ? nil : "Demo mode ended" }
        if logging { stopLogging() }
        ramp = nil
        demo = on
        queue.async { self.psu = nil }
        idn = nil
        error = nil
        lastTrip = nil
        message = nil
        outputOn = false
        cv = true
        vout = 0
        iout = 0
        outputOnSince = nil
        lastSample = nil
        confirmedOn = false
        expectingOff = false
        pollInFlight = false
        memories = Array(repeating: nil, count: 5)
        resetTotals()
        // The charts show one or the other, never simulated readings among real ones.
        if on {
            historyBeforeDemo = history
            history = []
        } else {
            history = historyBeforeDemo ?? []
            historyBeforeDemo = nil
            nextRetry = .distantPast
        }
        historyRevision &+= 1
    }

    /// What is connected to the simulated supply.
    func setDemoLoad(_ load: DemoLoad) {
        guard load != demoLoad else { return }
        demoLoad = load
        run { dev in
            (dev as? SimulatedPSU)?.load = load
            return nil
        }
    }

    private func lost(_ error: Error) {
        let wasConnected = connected
        idn = nil
        self.error = error.localizedDescription
        nextRetry = Date().addingTimeInterval(2)
        ramp = nil
        if seqRunning { seqRunning = false; seqIndex = nil }
        if chargeActive {
            // The supply keeps going at its last setpoints; only the end-of-charge check is lost.
            chargePhase = .stopped
            chargeNote = "USB link lost: the supply may still be charging at its setpoints, unsupervised"
            post("Charge unsupervised", chargeNote!)
        }
        if wasConnected { post("USB link lost", error.localizedDescription) }
    }

    private func tick() {
        // Looking for the supply needs a prompt scan; while connected a lost port shows up as a
        // failed read anyway, so once a second is plenty (the scan lists /dev on the main thread).
        let now = Date()
        if !connected || now >= nextPortScan {
            nextPortScan = now.addingTimeInterval(1)
            refreshPorts()
        }
        if connected {
            guard !pollInFlight else { return }
            pollInFlight = true
            if let r = ramp, r.started { rampStep(r); return }
            pollCount += 1
            // Re-read setpoints now and then in case someone turns the front-panel knob.
            let full = pollCount % 4 == 0
            run({ full ? try $0.readAll() : try $0.measure() }) { _ in self.pollInFlight = false }
        } else if !connecting, demo {
            open("demo")
        } else if !connecting, !selectedPort.isEmpty, Date() > nextRetry {
            // Connect whenever the supply is there: at launch, after it's plugged in, after a lost link.
            open(selectedPort)
        }
    }

    /// Runs `body` on the serial queue, ingests its reading on main, then calls `done` with an error or nil.
    func run(_ body: @escaping (any PSUDevice) throws -> Reading?, done: Done? = nil) {
        let epoch = deviceEpoch
        queue.async {
            guard let dev = self.psu else { DispatchQueue.main.async { done?("Not connected") }; return }
            do {
                let r = try body(dev)
                DispatchQueue.main.async {
                    guard epoch == self.deviceEpoch else { done?("Not connected"); return }
                    if let r { self.ingest(r) }
                    done?(nil)
                }
            } catch {
                self.psu = nil
                DispatchQueue.main.async {
                    guard epoch == self.deviceEpoch else { done?("Not connected"); return }
                    self.lost(error)
                    done?(error.localizedDescription)
                }
            }
        }
    }

    @discardableResult
    func reject(_ msg: String, _ done: Done?) -> String {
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
        guard !chargeActive else { return reject("The charger controls the setpoints; stop it first", done) }
        var volts = volts
        if let r = ramp, let v = volts {
            // Soft start heads for the new voltage instead; a soft end can't be redirected.
            guard r.up else { return reject("The output is ramping down to switch off", done) }
            ramp?.retarget(v)
            volts = nil
        }
        message = nil
        // Current first, so raising both never briefly runs at the new voltage with the old limit.
        run({ dev in
            if let a = amps { try dev.setCurrent(a) }
            if let v = volts { try dev.setVoltage(v) }
            return try dev.readAll()
        }, done: done)
        return nil
    }

    /// Switches the output, ramping the voltage per the soft start / soft end settings.
    /// `soft: false` switches at once (⌘. "Output Off", sequences). Pressing Output during
    /// a ramp switches off at once. `done` is called as soon as a ramp has begun.
    func setOutput(_ on: Bool, soft: Bool = true, done: Done? = nil) {
        guard connected else { reject("Not connected", done); return }
        if chargeActive {
            if on { reject("A charge is running", done) } else { stopCharge(done: done) }
            return
        }
        if let r = ramp {
            if on {
                if r.up { done?(nil) } else { reject("The output is ramping down to switch off", done) }
            } else {
                ramp = nil
                switchOff(restoring: r.restore, done: done)
            }
            return
        }
        message = nil
        if !on {
            // Never refuse an off: with OVP on it just skips the soft end, since OVP trips
            // when the terminals sit above VSET, as a charged capacitor does while VSET falls.
            guard soft, softEnd, outputOn, vset > 0 else { switchOff(done: done); return }
            if ovp {
                switchOff(done: done)
                message = "Soft end skipped: it can't be used with OVP on"
                return
            }
            ramp = Ramp(up: false, from: vset, to: 0, restore: vset, seconds: softEndSeconds)
            done?(nil)
            return
        }
        if vset > limits.maxVolts + 0.001 || iset > limits.maxAmps + 0.0005 {
            reject("Setpoints exceed the soft limits; lower them first", done)
            return
        }
        lastTrip = nil
        guard soft, softStart, !outputOn, vset > 0 else {
            run({ dev in
                try dev.setOutput(true)
                usleep(200_000)  // let the output settle before reading back
                return try dev.readAll()
            }, done: done)
            return
        }
        // OVP trips when the terminals sit above VSET, which is exactly what a
        // charged capacitor or battery does while VSET ramps up from 0.
        if ovp {
            reject("Soft start can't be used with OVP on; turn one of them off", done)
            return
        }
        // The ramp itself runs in steps from the poll timer (rampStep), so readings, cut-offs
        // and Output Off keep working throughout. Its steps queue behind this block.
        ramp = Ramp(up: true, from: 0, to: vset, restore: vset, seconds: softStartSeconds, started: false)
        run({ dev in
            try dev.setVoltage(0)
            try dev.setOutput(true)
            return try dev.readAll()
        }, done: { err in
            // Time from now, not from the click: the commands above take ~0.4 s, which
            // would otherwise come off the ramp as one big first step.
            if err != nil { self.ramp = nil } else { self.ramp?.begin() }
            done?(err)
        })
    }

    /// OUT0, then the setpoint a ramp had moved away from.
    private func switchOff(restoring volts: Double? = nil, done: Done? = nil) {
        expectingOff = true
        run({ dev in
            try dev.setOutput(false)
            if let volts { try dev.setVoltage(volts) }
            usleep(200_000)
            return try dev.readAll()
        }, done: done)
    }

    /// One slice of a ramp: a reading with a voltage step before each query. Slices follow
    /// each other directly, not on the timer, so the steps stay evenly spaced; commands
    /// such as Output Off queue between two slices (≤ 0.3 s).
    private func rampStep(_ r: Ramp) {
        run({ dev in
            try dev.measure { r.volts(at: Date()) }
        }, done: { err in
            // The ramp may have been retargeted (same id) or cancelled meanwhile.
            guard err == nil, let cur = self.ramp, cur.id == r.id else { self.pollInFlight = false; return }
            if Date() < cur.end { self.rampStep(cur); return }
            self.pollInFlight = false
            self.ramp = nil
            if cur.up {
                self.run { dev in
                    try dev.setVoltage(cur.to)
                    return try dev.readAll()
                }
            } else {
                self.switchOff(restoring: cur.restore)
            }
        })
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
        // With the output off, use the memory editor's verified write (recall, set, save, read back).
        if !outputOn {
            writeMemory(slot, volts: vset, amps: iset, done: done)
            return
        }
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
        stopSequence(turnOff: false)
        let restore = ramp?.restore
        ramp = nil
        switchOff(restoring: restore)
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
        // Assigning a @Published property announces a change even when the value is the same,
        // so only assign what really changed.
        if let v = r.vset, v != vset { vset = v }
        if let a = r.iset, a != iset { iset = a }
        if r.vout != vout { vout = r.vout }
        if r.iout != iout { iout = r.iout }
        let on = r.status & 0x40 != 0
        if on != outputOn { outputOn = on }
        let isCV = r.status & 0x01 != 0
        if isCV != cv { cv = isCV }

        if wasOn, outputOn, let last = lastSample {
            let dt = now.timeIntervalSince(last)
            if dt < 5 {
                ah += iout * dt / 3600
                wh += vout * iout * dt / 3600
            }
        }
        lastSample = now
        history.append(Sample(t: now, v: vout, i: iout, mode: mode, ah: ah, wh: wh))
        if history.count > Self.historyCap { history.removeFirst(Self.historyCap / 10) }
        historyRevision &+= 1
        writeLogRow(now)

        if outputOn, !wasOn {
            outputOnSince = now
            overSince = nil
            if !demo { Shared.webhooks.send(title: "Output on", message: String(format: "Set to %.2f V, %.3f A.", vset, iset), event: "output_on") }
        }
        if wasOn, !outputOn {
            outputOnSince = nil
            if !demo { Shared.webhooks.send(title: "Output off", message: "The output is off.", event: "output_off") }
        }

        // STATUS is one raw byte with nothing to validate it against, so a single odd
        // reading mustn't end a charge or sequence: an on/off change this app didn't
        // ask for has to show on two readings in a row before it counts.
        onStreak = outputOn ? onStreak + 1 : 0
        offStreak = outputOn ? 0 : offStreak + 1
        if !confirmedOn, onStreak >= 2 { confirmedOn = true }
        if confirmedOn, !outputOn, expectingOff || offStreak >= 2 {
            confirmedOn = false
            if chargeActive, !chargeCommandPending {
                // A cut-off, OVP/OCP or the front panel ended the charge (the charger's own
                // stop sets the phase before switching off, so it never gets here).
                chargePhase = .stopped
                chargeNote = lastTrip.map { "Cut-off: \($0)" } ?? "The output was switched off"
                post("Charge stopped", chargeNote!)
            } else if !expectingOff {
                post("Output switched off", "The supply turned its output off (OVP/OCP trip or front panel).")
                stopSequence(turnOff: false)
                if let r = ramp {
                    ramp = nil
                    run { dev in
                        try dev.setVoltage(r.restore)
                        return try dev.readAll()
                    }
                }
            }
        }
        if !outputOn, !confirmedOn { expectingOff = false }
        if wasOn, outputOn, wasCV, !cv, !chargeActive, now.timeIntervalSince(lastCCNotice) > 30 {
            lastCCNotice = now
            post("Current limit reached", String(format: "Now in CC mode at %.3f A, %.2f V.", iout, vout))
        }

        checkSafety(now)
        advanceSequence(now)
        advanceCharge(now)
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

    /// History for the API and MCP server: the last `window` seconds, bucketed to ~`points`
    /// samples, keeping each bucket's highest-current sample so short spikes stay visible.
    func chartData(window: TimeInterval?, points: Int = 600) -> [Sample] {
        chartData(from: window.map { Date().addingTimeInterval(-$0) }, to: nil, points: points)
    }

    var firstSampleTime: Date? { history.first?.t }

    /// Index of the first reading at or after `t`.
    private func historyIndex(_ t: Date) -> Int {
        var lo = 0, hi = history.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if history[mid].t < t { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// Readings from one before `start` to one after `end` (nil: open-ended), so a line drawn
    /// through them runs to the edges of the view.
    private func historyRange(from start: Date?, to end: Date?) -> Range<Int> {
        let lo = start.map { max(historyIndex($0) - 1, 0) } ?? 0
        let hi = end.map { min(historyIndex($0) + 1, history.count) } ?? history.count
        return lo < hi ? lo..<hi : 0..<0
    }

    /// The reading closest to `t`, for the chart's hover readout and latest values.
    func sample(near t: Date) -> Sample? {
        guard !history.isEmpty else { return nil }
        let k = min(historyIndex(t), history.count - 1)
        if k > 0, t.timeIntervalSince(history[k - 1].t) < history[k].t.timeIntervalSince(t) { return history[k - 1] }
        return history[k]
    }

    /// Readings between two moments (nil: open-ended), thinned to about `points`.
    func chartData(from start: Date?, to end: Date?, points: Int = 600) -> [Sample] {
        let slice = history[historyRange(from: start, to: end)]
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

    /// The chart lines: readings averaged per `slot` seconds (at least half a second, which
    /// smooths the measurement noise). Slots sit on a fixed clock grid, so the same readings
    /// stay together as the chart scrolls and the line keeps its shape; grouping from the
    /// first reading in view made it jump on every update. Power is averaged per reading, not
    /// computed from the averaged volts and amps.
    func chartPoints(from start: Date?, to end: Date?, slot: TimeInterval) -> [ChartPoint] {
        let slot = max(slot, 0.5)
        // A slot either side, so the line still runs to the edges.
        let r = historyRange(from: start?.addingTimeInterval(-slot), to: end?.addingTimeInterval(slot))
        guard !r.isEmpty else { return [] }
        let base = history[r.lowerBound].t.timeIntervalSince1970
        var out: [ChartPoint] = []
        var key = -Double.infinity, n = 0.0, st = 0.0, sv = 0.0, si = 0.0, sp = 0.0
        func flush() {
            guard n > 0 else { return }
            out.append(ChartPoint(t: Date(timeIntervalSince1970: base + st / n), v: sv / n, i: si / n, p: sp / n))
        }
        for s in history[r] {
            let t = s.t.timeIntervalSince1970
            let k = (t / slot).rounded(.down)
            if k != key {
                flush()
                key = k; n = 0; st = 0; sv = 0; si = 0; sp = 0
            }
            n += 1; st += t - base; sv += s.v; si += s.i; sp += s.p
        }
        flush()
        return out
    }

    func history(seconds: Double) -> [Sample] { chartData(window: seconds, points: 500) }

    func clearHistory() {
        history.removeAll()
        historyRevision &+= 1
    }

    private static let csvHeader = "time,elapsed_s,set_v,set_a,volts,amps,watts,mode,amp_hours,watt_hours\n"

    static var logDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("\(Prefs.supportFolder)/logs", isDirectory: true)
    }

    func startLogging() {
        let dir = Self.logDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        let url = dir.appendingPathComponent("ka3005p-\(demo ? "demo-" : "")\(f.string(from: Date())).csv")
        FileManager.default.createFile(atPath: url.path, contents: Data(Self.csvHeader.utf8))
        guard let h = try? FileHandle(forWritingTo: url), (try? h.seekToEnd()) != nil else { message = "Can't write \(url.path)"; return }
        logHandle = h
        logStart = Date()
        logURL = url
    }

    func stopLogging() {
        try? logHandle?.close()
        logHandle = nil
        logURL = nil
    }

    private let logTime = HistoryCSV.timeFormatter()

    private func csvRow(_ s: Sample, since start: Date) -> String {
        String(format: "%@,%.3f,%.2f,%.3f,%.2f,%.3f,%.3f,%@,%.6f,%.6f\n",
               logTime.string(from: s.t),
               s.t.timeIntervalSince(start), vset, iset, s.v, s.i, s.p, mode, ah, wh)
    }

    private func writeLogRow(_ now: Date) {
        guard let h = logHandle, let last = history.last else { return }
        // Unbuffered, so a crash loses nothing. write(contentsOf:) throws on a full or vanished
        // disk; the older write(_:) raised an exception there, which ended the app and with it
        // the limits and cut-offs.
        do {
            try h.write(contentsOf: Data(csvRow(last, since: logStart).utf8))
        } catch {
            let name = logURL?.lastPathComponent ?? "the log"
            stopLogging()
            message = "Logging stopped: couldn't write \(name) (\(error.localizedDescription))"
            post("Logging stopped", "Couldn't write \(name): \(error.localizedDescription)")
        }
    }

    /// True while an export is being written, so a second one can't start.
    @Published private(set) var exporting = false

    func exportHistory() {
        guard !exporting else { return }
        guard !history.isEmpty else {
            message = "There are no readings to export yet"
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "ka3005p-history.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // The rows are formatted and written off the main thread: polling, and with it the
        // safety cut-offs, runs there and a full day of readings takes seconds to write.
        let samples = history  // shares storage until the next reading; then one copy
        exporting = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try HistoryCSV.write(samples, to: url) }
            DispatchQueue.main.async {
                self.exporting = false
                switch result {
                case .success: self.message = "Exported \(samples.count) readings to \(url.lastPathComponent)"
                case .failure(let error): self.message = "Export failed: \(error.localizedDescription)"
                }
            }
        }
    }

    // MARK: Notifications

    func post(_ title: String, _ body: String) {
        guard !demo else { return }  // nothing real happened: no notification, no webhook
        Shared.webhooks.send(title: title, message: body)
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

    /// Returns why the sequence can't start, or nil once it has.
    @discardableResult
    func startSequence() -> String? {
        guard connected else { return reject("Not connected", nil) }
        guard !steps.isEmpty else { return reject("The sequence has no steps", nil) }
        guard !seqRunning else { return reject("A sequence is already running", nil) }
        guard !chargeActive else { return reject("Stop the charger first", nil) }
        guard ramp == nil else { return reject("Wait for the soft start or soft end to finish", nil) }
        if let bad = steps.firstIndex(where: { $0.volts > limits.maxVolts || $0.amps > limits.maxAmps || $0.volts < 0 || $0.amps < 0 }) {
            return reject("Step \(bad + 1) is outside the soft limits", nil)
        }
        message = nil
        lastTrip = nil
        seqRunning = true
        enterStep(0)
        return nil
    }

    func stopSequence(turnOff: Bool) {
        guard seqRunning else { return }
        seqRunning = false
        seqIndex = nil
        seqStepStarted = nil
        if turnOff { setOutput(false, soft: false) }
    }

    private func enterStep(_ i: Int) {
        let s = steps[i]
        seqIndex = i
        seqStepStarted = nil  // set once the step's commands have gone out
        // ...but timed from when they were sent: they and the read-back take ~0.45 s, which
        // would otherwise be added to every step.
        let began = Date()
        if !s.output && outputOn { expectingOff = true }
        run({ dev in
            try dev.setCurrent(s.amps)
            try dev.setVoltage(s.volts)
            try dev.setOutput(s.output)
            usleep(100_000)
            return try dev.readAll()
        }, done: { err in
            guard self.seqRunning, self.seqIndex == i else { return }
            if let err { self.stopSequence(turnOff: false); self.message = "Sequence stopped: \(err)"; return }
            self.seqStepStarted = began
            // Readings come every ~0.15 s; this ends the step on time rather than at the next one.
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, began.addingTimeInterval(s.seconds).timeIntervalSinceNow)) {
                self.advanceSequence(Date())
            }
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
            "demo": demo,
            "idn": idn ?? NSNull(),
            "port": demo ? "demo" : selectedPort,
            "set_volts": vset,
            "set_amps": iset,
            "volts": vout,
            "amps": iout,
            "watts": power,
            "output": outputOn,
            "mode": mode,
            "ovp": ovp,
            "ocp": ocp,
            "amp_hours": ah,
            "watt_hours": wh,
            "limits": ["max_volts": limits.maxVolts, "max_amps": limits.maxAmps],
            "sequence": ["running": seqRunning, "step": seqIndex.map { ($0 + 1) as Any } ?? NSNull(), "steps": steps.count],
            "last_trip": lastTrip ?? NSNull(),
            "soft_start": ["on": softStart, "seconds": softStartSeconds],
            "soft_end": ["on": softEnd, "seconds": softEndSeconds],
            "ramp": ramp.map { ["direction": $0.up ? "up" : "down", "to_volts": $0.up ? $0.to : 0,
                                "seconds_left": max(0, $0.end.timeIntervalSinceNow)] as [String: Any] } ?? NSNull(),
            "charger": chargerDict(),
            "message": message ?? NSNull(),
        ]
    }

    func chargerDict() -> [String: Any] {
        let s = charge
        return [
            "phase": chargePhase.rawValue,
            "active": chargeActive,
            "chemistry": s.chemistry.rawValue,
            "target": s.storage ? "storage" : "full",
            "cells": s.cells,
            "charge_volts": s.volts,
            "charge_amps": s.amps,
            "end_amps": s.endAmps,
            "max_hours": s.maxHours,
            "float": s.float,
            "elapsed_s": chargeActive ? chargeStarted.map { Date().timeIntervalSince($0) as Any } ?? NSNull() : NSNull(),
            "mah": ah * 1000,
            "note": chargeNote ?? NSNull(),
        ]
    }

    func memoriesDict() -> [String: Any] {
        ["memories": memories.enumerated().map { i, s -> Any in
            s.map { ["slot": i + 1, "volts": $0.volts, "amps": $0.amps] as Any } ?? ["slot": i + 1] as Any
        }]
    }
}
