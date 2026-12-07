// sources: Sources/Serial.swift Sources/Simulator.swift

import Foundation

/// Simulated time: pauses advance it instead of sleeping.
final class FakeClock {
    var now: TimeInterval = 1_000_000
}

@main enum SimulatorTests {
    static func make(_ clock: FakeClock, load: DemoLoad) -> SimulatedPSU {
        let psu = SimulatedPSU(clock: { clock.now }, pause: { clock.now += $0 })
        psu.load = load
        return psu
    }

    static func onGrid(_ x: Double, _ step: Double) -> Bool { abs(x / step - (x / step).rounded()) < 1e-6 }

    static func main() throws {
        let clock = FakeClock()

        // Identity passes the app's "is it a Korad" check.
        var psu = make(clock, load: .resistor)
        check(try psu.identify().hasPrefix("KORAD"), "IDN starts with KORAD")

        // Output off: 0 V, 0 A, output bit clear.
        var r = try psu.measure()
        equal(r.vout, 0); equal(r.iout, 0); equal(r.status & 0x40, 0, "output bit while off")

        // 10 Ω at 5 V with a 1 A limit: constant voltage, 0.5 A.
        try psu.setVoltage(5); try psu.setCurrent(1); try psu.setOutput(true)
        for _ in 0..<50 {
            r = try psu.measure()
            check(abs(r.vout - 5) <= 0.0101, "CV volts \(r.vout)")
            check(abs(r.iout - 0.5) <= 0.00101, "CV amps \(r.iout)")
            equal(r.status, 0x41, "status in CV")
            check(onGrid(r.vout, 0.01) && onGrid(r.iout, 0.001), "readings on the supply's grid: \(r.vout) \(r.iout)")
        }

        // Limit below what the resistor wants: constant current, the voltage drops.
        try psu.setCurrent(0.3)
        r = try psu.measure()
        check(abs(r.iout - 0.3) <= 0.00101 && abs(r.vout - 3) <= 0.0101, "CC: \(r.vout) V \(r.iout) A")
        equal(r.status, 0x40, "status in CC")

        // readAll returns the setpoints too; they are rounded as the supply does.
        try psu.setVoltage(12.3456); try psu.setCurrent(0.12345)
        r = try psu.readAll()
        equal(r.vset, 12.35); equal(r.iset, 0.123)
        try psu.setVoltage(99); try psu.setCurrent(99)
        let (v, a) = try psu.setpoints()
        check(v <= 31 && a <= 5.1, "setpoints clamped: \(v) \(a)")

        // Over-current protection trips the output in CC.
        try psu.setVoltage(5); try psu.setCurrent(0.3); try psu.setOCP(true)
        r = try psu.measure()
        equal(r.status & 0x40, 0, "OCP switched the output off")
        equal(r.iout, 0)
        try psu.setOCP(false)

        // Short circuit: at the limit, almost no voltage. Nothing connected: no current.
        psu = make(clock, load: .short)
        try psu.setVoltage(12); try psu.setCurrent(2); try psu.setOutput(true)
        r = try psu.measure()
        check(abs(r.iout - 2) <= 0.00101 && r.vout < 0.1 && r.status == 0x40, "short: \(r.vout) V \(r.iout) A")
        psu = make(clock, load: .open)
        try psu.setVoltage(12); try psu.setOutput(true)
        r = try psu.measure()
        check(r.iout == 0 && abs(r.vout - 12) <= 0.0101 && r.status == 0x41, "open: \(r.vout) V \(r.iout) A")

        // Memories: save, change, recall.
        try psu.setVoltage(7.5); try psu.setCurrent(0.25); try psu.save(3)
        try psu.setVoltage(1); try psu.setCurrent(1)
        try psu.recall(3)
        let (mv, ma) = try psu.setpoints()
        equal(mv, 7.5); equal(ma, 0.25)
        var threw = false
        do { try psu.recall(6) } catch { threw = true }
        check(threw, "M6 doesn't exist")

        // A ramp step: three voltage steps per reading, and the reading carries the last one.
        psu = make(clock, load: .resistor)
        try psu.setOutput(true)
        var step = 0.0
        let t0 = clock.now
        r = try psu.measure(stepping: { step += 1; return step })
        equal(r.vset, 3.0, "last step of the three")
        check(abs(clock.now - t0 - 0.27) < 0.001, "a stepped reading takes 0.27 s, took \(clock.now - t0)")
        let t1 = clock.now
        _ = try psu.measure()
        check(abs(clock.now - t1 - 0.12) < 0.001, "a reading takes 0.12 s, took \(clock.now - t1)")

        // Circuit board at 5 V: idles, with bursts; never above the limit.
        psu = make(clock, load: .board)
        try psu.setVoltage(5); try psu.setCurrent(1); try psu.setOutput(true)
        var amps: [Double] = []
        for _ in 0..<100 { amps.append(try psu.measure().iout) }  // 12 s
        check(amps.max()! > 2 * amps.min()!, "bursts: \(amps.min()!) to \(amps.max()!) A")
        check(amps.max()! <= 1.001, "within the limit")
        // With a limit below the burst current the board browns out: CC and a lower voltage.
        try psu.setCurrent(0.3)
        var sawCC = false, sawCV = false
        for _ in 0..<100 {
            r = try psu.measure()
            if r.status & 0x01 == 0 { sawCC = true; check(r.vout < 4 && r.iout <= 0.301, "brown-out: \(r.vout) V \(r.iout) A") } else { sawCV = true }
        }
        check(sawCC && sawCV, "the board moves between CV and CC")

        // Li-ion cell, 4.2 V / 0.5 A: constant current first, then constant voltage with the
        // current falling to the charger's end current within a few (simulated) minutes.
        psu = make(clock, load: .battery)
        try psu.setVoltage(4.2); try psu.setCurrent(0.5); try psu.setOutput(true)
        r = try psu.measure()
        check(r.status == 0x40 && abs(r.iout - 0.5) <= 0.00101 && r.vout < 4.2, "starts in CC: \(r.vout) V \(r.iout) A")
        let started = clock.now
        var reachedCV: TimeInterval?, reachedEnd: TimeInterval?, lastSoc = psu.soc
        while clock.now - started < 1800, reachedEnd == nil {
            r = try psu.measure()
            check(r.vout <= 4.2101, "never above the set voltage: \(r.vout)")
            check(psu.soc >= lastSoc, "charge only goes up")
            lastSoc = psu.soc
            if r.status & 0x01 != 0, reachedCV == nil { reachedCV = clock.now - started }
            if reachedCV != nil, r.iout < 0.05 { reachedEnd = clock.now - started }
        }
        check(reachedCV != nil && reachedEnd != nil, "the charge completes")
        if let cv = reachedCV, let end = reachedEnd {
            print(String(format: "  cell: CC for %.0f s, end current after %.0f s, charge %.0f %%", cv, end, psu.soc * 100))
            check(cv > 60 && cv < 600, "CC phase lasts minutes: \(cv) s")
            check(end > cv, "CV follows CC")
        }
        check(psu.soc > 0.9 && psu.soc < 1.05, "ends about full: \(psu.soc)")
        // Output off: the supply reads 0 V, as the real one does.
        try psu.setOutput(false)
        r = try psu.measure()
        equal(r.vout, 0); equal(r.iout, 0)
        // A set voltage below the cell's own: nothing flows and the cell isn't discharged.
        try psu.setVoltage(3.0); try psu.setOutput(true)
        let before = psu.soc
        for _ in 0..<20 { r = try psu.measure() }
        equal(r.iout, 0); equal(psu.soc, before, "no discharge through the supply")

        // The same seed gives the same readings.
        func run() throws -> [Double] {
            let c = FakeClock()
            let p = make(c, load: .board)
            try p.setOutput(true)
            return try (0..<200).map { _ in let r = try p.measure(); return r.vout * 1000 + r.iout }
        }
        check(try run() == (try run()), "deterministic")
        finish("SimulatorTests")
    }
}
