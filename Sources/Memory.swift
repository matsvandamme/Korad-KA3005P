// Memory editor for M1–M5.
//
// The supply has no command to read a memory, only RCL (which loads it into the
// setpoints) and SAV (which stores the setpoints). So reading recalls each slot and
// writing sets the setpoints and saves, both with the output off, and both put the
// previous setpoints back afterwards. Some Korad firmware is reported to SAV into the
// last recalled slot rather than the named one, so writes recall the target slot
// first and read the result back.

import Foundation

struct MemorySlot: Equatable {
    var volts: Double
    var amps: Double
}

extension PSUModel {
    private func memoryProblem() -> String? {
        if !connected { return "Not connected" }
        if outputOn { return "Turn the output off first: reading or writing a memory changes the setpoints" }
        if chargeActive { return "Stop the charger first" }
        if seqRunning { return "Stop the sequence first" }
        if memoryBusy { return "Busy with the memories" }
        return nil
    }

    func readMemories(done: Done? = nil) {
        if let p = memoryProblem() { reject(p, done); return }
        memoryBusy = true
        var slots: [MemorySlot] = []
        run({ dev in
            let (v0, a0) = try dev.setpoints()
            do {
                for n in 1...5 {
                    try dev.recall(n)
                    usleep(150_000)
                    let (v, a) = try dev.setpoints()
                    slots.append(MemorySlot(volts: v, amps: a))
                }
            } catch {
                try? dev.setCurrent(a0)
                try? dev.setVoltage(v0)
                throw error
            }
            try dev.setCurrent(a0)
            try dev.setVoltage(v0)
            return try dev.readAll()
        }, done: { err in
            self.memoryBusy = false
            if err == nil { self.memories = slots.map { Optional($0) } }
            done?(err)
        })
    }

    func writeMemory(_ slot: Int, volts: Double, amps: Double, done: Done? = nil) {
        guard (1...5).contains(slot) else { reject("Memory slot must be 1–5", done); return }
        if let p = memoryProblem() { reject(p, done); return }
        guard (0...limits.maxVolts).contains(volts), (0...limits.maxAmps).contains(amps) else {
            reject("Values must be within the soft limits", done)
            return
        }
        memoryBusy = true
        var stored: MemorySlot?
        run({ dev in
            let (v0, a0) = try dev.setpoints()
            do {
                try dev.recall(slot)
                usleep(150_000)
                try dev.setCurrent(amps)
                try dev.setVoltage(volts)
                try dev.save(slot)
                usleep(150_000)
                try dev.recall(slot)
                usleep(150_000)
                let (v, a) = try dev.setpoints()
                stored = MemorySlot(volts: v, amps: a)
            } catch {
                try? dev.setCurrent(a0)
                try? dev.setVoltage(v0)
                throw error
            }
            try dev.setCurrent(a0)
            try dev.setVoltage(v0)
            return try dev.readAll()
        }, done: { err in
            self.memoryBusy = false
            if let err { done?(err); return }
            guard let s = stored else { done?("No read-back"); return }
            self.memories[slot - 1] = s
            if abs(s.volts - volts) > 0.005 || abs(s.amps - amps) > 0.0005 {
                let msg = String(format: "M%d reads back as %.2f V / %.3f A, not what was sent", slot, s.volts, s.amps)
                self.message = msg
                done?(msg)
            } else {
                self.message = String(format: "Saved %.2f V / %.3f A to M%d", volts, amps, slot)
                done?(nil)
            }
        })
    }
}
