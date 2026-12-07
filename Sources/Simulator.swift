// A simulated KA3005P for demo mode. It answers the same calls as the real supply (PSUDevice)
// from a small model of the supply and of something connected to it, at the real supply's
// pace. Nothing here touches a serial port. Foundation only, so the tests can compile it alone.

import Foundation

/// What is connected to the simulated supply's terminals.
enum DemoLoad: String, CaseIterable, Identifiable {
    case board, resistor, battery, short, open

    var id: String { rawValue }

    var label: String {
        switch self {
        case .board: return "Circuit Board"
        case .resistor: return "10 Ω Resistor"
        case .battery: return "Li-ion Cell"
        case .short: return "Short Circuit"
        case .open: return "Nothing Connected"
        }
    }
}

final class SimulatedPSU: PSUDevice {
    static let idn = "KORADKA3005PV2.0 DEMO"

    /// Changing the load starts it afresh (the cell at 30 % charge).
    var load = DemoLoad.board {
        didSet {
            soc = 0.3
            loadSince = clock()
        }
    }

    private(set) var vset = 5.0
    private(set) var iset = 1.0
    private(set) var output = false
    private(set) var ovp = false
    private(set) var ocp = false
    private(set) var memories: [(volts: Double, amps: Double)] = [(3.3, 0.5), (5, 1), (9, 1), (12, 1), (24, 0.5)]
    /// The cell's state of charge, 0…1 (it can be pushed a little past 1 by overcharging).
    private(set) var soc = 0.3

    private let clock: () -> TimeInterval
    private let pause: (TimeInterval) -> Void
    private var loadSince: TimeInterval
    private var lastSolve: TimeInterval
    private var seed: UInt64

    // The real supply takes about 40 ms to answer a query and needs 50 ms after a command.
    private static let queryTime = 0.04
    private static let commandTime = 0.05
    // The cell: small, so a demo charge at 0.5 A takes minutes, not hours.
    private static let cellAmpHours = 0.04
    private static let cellOhms = 0.12

    /// `clock` and `pause` are replaced in the tests, which run on simulated time.
    init(seed: UInt64 = 0x4B41_3330_3035_5021,
         clock: @escaping () -> TimeInterval = { Date().timeIntervalSince1970 },
         pause: @escaping (TimeInterval) -> Void = { usleep(useconds_t($0 * 1_000_000)) }) {
        self.seed = seed
        self.clock = clock
        self.pause = pause
        loadSince = clock()
        lastSolve = clock()
    }

    // MARK: PSUDevice

    func identify() throws -> String {
        pause(Self.queryTime)
        return Self.idn
    }

    func measure() throws -> Reading {
        pause(3 * Self.queryTime)
        return reading()
    }

    func measure(stepping volts: () -> Double) throws -> Reading {
        var v = 0.0
        for _ in 0..<3 {
            v = volts()
            try setVoltage(v)
            pause(Self.queryTime)
        }
        var r = reading()
        r.vset = vset
        return r
    }

    func readAll() throws -> Reading {
        var r = try measure()
        (r.vset, r.iset) = try setpoints()
        return r
    }

    func setpoints() throws -> (Double, Double) {
        pause(2 * Self.queryTime)
        return (vset, iset)
    }

    func setVoltage(_ v: Double) throws {
        advance()  // what happened so far happened at the old setting
        vset = (min(max(v, 0), 31) * 100).rounded() / 100
        pause(Self.commandTime)
    }

    func setCurrent(_ a: Double) throws {
        advance()
        iset = (min(max(a, 0), 5.1) * 1000).rounded() / 1000
        pause(Self.commandTime)
    }

    func setOutput(_ on: Bool) throws {
        advance()
        output = on
        pause(Self.commandTime)
    }

    func setOVP(_ on: Bool) throws {
        ovp = on
        pause(Self.commandTime)
    }

    func setOCP(_ on: Bool) throws {
        ocp = on
        pause(Self.commandTime)
    }

    func recall(_ slot: Int) throws {
        guard memories.indices.contains(slot - 1) else { throw PSUError.io("No memory M\(slot)") }
        advance()
        (vset, iset) = memories[slot - 1]
        pause(Self.commandTime)
    }

    func save(_ slot: Int) throws {
        guard memories.indices.contains(slot - 1) else { throw PSUError.io("No memory M\(slot)") }
        memories[slot - 1] = (vset, iset)
        pause(Self.commandTime)
    }

    // MARK: The model

    /// What the terminals show right now: volts, amps, and whether the supply is holding the
    /// voltage (CV) or limiting the current (CC).
    private func solve(at t: TimeInterval) -> (v: Double, i: Double, cv: Bool) {
        guard output else { return (0, 0, true) }  // like the real supply, it reads 0 V while off
        switch load {
        case .open: return (vset, 0, true)
        case .resistor: return ohmic(10)
        case .short: return ohmic(0.02)
        case .board:
            // A regulated board takes roughly constant power: less current at a higher voltage.
            // Idle with a burst every four seconds. Below 3 V its regulator drops out and it
            // behaves like a resistor, which is also where a current limit pushes it.
            let phase = (t - loadSince).truncatingRemainder(dividingBy: 4)
            let watts = (phase < 0.6 ? 2.4 : 0.6) * (1 + 0.08 * sin((t - loadSince) / 7))
            let ohms = 9 / watts
            let wanted = vset >= 3 ? watts / vset : vset / ohms
            return wanted <= iset ? (vset, wanted, true) : (min(vset, iset * ohms), iset, false)
        case .battery:
            let emf = Self.emf(soc)
            guard vset > emf else { return (emf, 0, true) }  // nothing flows; the cell shows its own voltage
            let wanted = (vset - emf) / Self.cellOhms
            return wanted <= iset ? (vset, wanted, true) : (emf + iset * Self.cellOhms, iset, false)
        }
    }

    private func ohmic(_ ohms: Double) -> (v: Double, i: Double, cv: Bool) {
        let wanted = vset / ohms
        return wanted <= iset ? (vset, wanted, true) : (iset * ohms, iset, false)
    }

    /// The cell's open-circuit voltage: 3.0 V empty to 4.2 V full, then steeply up if it is
    /// overcharged, so the current falls away instead of flowing for ever.
    static func emf(_ soc: Double) -> Double {
        soc <= 1 ? 3.0 + 1.2 * max(soc, 0) : 4.2 + (soc - 1) * 20
    }

    /// Moves the model on to now: the cell takes up the charge that flowed since last time.
    private func advance() {
        let now = clock()
        let dt = min(max(now - lastSolve, 0), 1)
        lastSolve = now
        guard load == .battery, output, dt > 0 else { return }
        soc += solve(at: now).i * dt / 3600 / Self.cellAmpHours
    }

    private func reading() -> Reading {
        advance()
        var (v, i, cv) = solve(at: clock())
        // Over-current protection switches the output off as soon as the limit is reached.
        if ocp, output, !cv {
            output = false
            (v, i, cv) = (0, 0, true)
        }
        if output {
            v += jitter() * 0.01
            if i > 0 { i += jitter() * 0.001 }
        }
        // The supply reports hundredths of a volt and thousandths of an amp.
        v = (max(v, 0) * 100).rounded() / 100
        i = (max(i, 0) * 1000).rounded() / 1000
        return Reading(vout: v, iout: i, status: (cv ? 0x01 : 0) | (output ? 0x40 : 0))
    }

    /// -1, 0 or +1: the last digit of a real reading flickers now and then.
    private func jitter() -> Double {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        switch (seed >> 33) % 10 {
        case 0: return -1
        case 1: return 1
        default: return 0
        }
    }
}
