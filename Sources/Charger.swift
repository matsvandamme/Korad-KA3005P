// Battery charger: constant current, then constant voltage, ending when the
// current falls below a threshold (CC/CV), with pre-charge for deeply discharged
// lithium cells and optional float for lead-acid.
//
// NiMH/NiCd are left out on purpose: they're charged at constant current and
// stopped on a voltage drop or temperature rise, which CC/CV can't detect.

import Foundation

enum Chemistry: String, CaseIterable, Codable, Identifiable {
    case liIon = "li-ion"
    case lifepo4 = "lifepo4"
    case leadAcid = "lead-acid"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .liIon: return "Li-ion / LiPo"
        case .lifepo4: return "LiFePO4"
        case .leadAcid: return "Lead-acid (AGM, gel, flooded)"
        }
    }

    /// Constant-voltage level per cell.
    var chargeVolts: Double {
        switch self {
        case .liIon: return 4.20
        case .lifepo4: return 3.65
        case .leadAcid: return 2.40
        }
    }

    /// Float level per cell, for chemistries that may be held after charging.
    var floatVolts: Double? { self == .leadAcid ? 2.27 : nil }

    /// Below this a cell is deeply discharged and gets 10 % current until it recovers.
    var prechargeBelow: Double? {
        switch self {
        case .liIon: return 3.0
        case .lifepo4: return 2.5
        case .leadAcid: return nil
        }
    }

    /// Below this a cell was over-discharged and may be internally damaged (copper
    /// dissolution); dedicated chargers refuse it, and so does this one.
    var overDischargedBelow: Double? {
        switch self {
        case .liIon: return 2.5
        case .lifepo4: return 2.0
        case .leadAcid: return nil
        }
    }

    /// Storage level per cell. Li-ion/LiPo only: LiFePO4's voltage is too flat around
    /// half charge to find it by voltage.
    var storageVolts: Double? { self == .liIon ? 3.80 : nil }

    /// Charge rates offered when sizing from capacity, in C; the middle one is the default.
    var rates: [Double] { self == .leadAcid ? [0.1, 0.2, 0.3] : [0.2, 0.5, 1.0] }
    /// End current as a fraction of C (lithium C/20; lead-acid ends absorption around C/33).
    var endFraction: Double { self == .leadAcid ? 0.03 : 0.05 }
    /// Time limit beyond the constant-current time (1/rate hours) for the constant-voltage tail.
    var tailHours: Double { self == .leadAcid ? 3 : 1 }
}

struct ChargeSettings: Codable, Equatable {
    var chemistry = Chemistry.liIon
    var cells = 1
    var amps = 0.5
    var endAmps = 0.05
    var maxHours = 4.0
    var float = false
    /// Charge to storage level instead of full.
    var storage = false
    /// Capacity in mAh (0 = not given) and charge rate in C, for sizing the currents.
    var capacityMah = 0.0
    var rate = 0.5

    /// Current, end current and time limit from the capacity: rate × C, the chemistry's end
    /// fraction (never below what the supply can read) and 1/rate h plus a CV tail.
    /// `maxAmps` caps the current at the soft limit.
    func sized(maxAmps: Double) -> ChargeSettings {
        guard capacityMah > 0 else { return self }
        var s = self
        let c = capacityMah / 1000
        s.amps = min((c * rate * 1000).rounded() / 1000, maxAmps)
        s.endAmps = max((c * chemistry.endFraction * 1000).rounded() / 1000, PSUModel.chargeEndFloor)
        s.maxHours = ((1 / rate + chemistry.tailHours) * 2).rounded(.up) / 2  // up to the half hour
        return s
    }

    var perCellVolts: Double {
        storage ? chemistry.storageVolts ?? chemistry.chargeVolts : chemistry.chargeVolts
    }
    var volts: Double { Double(cells) * perCellVolts }
    var prechargeAmps: Double { min(amps, max(0.05, amps * 0.1)) }
}

extension ChargeSettings {
    // Settings saved before a field existed still load, with that field at its default.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ChargeSettings()
        chemistry = try c.decodeIfPresent(Chemistry.self, forKey: .chemistry) ?? d.chemistry
        cells = try c.decodeIfPresent(Int.self, forKey: .cells) ?? d.cells
        amps = try c.decodeIfPresent(Double.self, forKey: .amps) ?? d.amps
        endAmps = try c.decodeIfPresent(Double.self, forKey: .endAmps) ?? d.endAmps
        maxHours = try c.decodeIfPresent(Double.self, forKey: .maxHours) ?? d.maxHours
        float = try c.decodeIfPresent(Bool.self, forKey: .float) ?? d.float
        storage = try c.decodeIfPresent(Bool.self, forKey: .storage) ?? d.storage
        capacityMah = try c.decodeIfPresent(Double.self, forKey: .capacityMah) ?? d.capacityMah
        rate = try c.decodeIfPresent(Double.self, forKey: .rate) ?? d.rate
    }
}

enum ChargePhase: String {
    case idle = "Idle"
    case precharge = "Pre-charge"
    case cc = "Constant current"
    case cv = "Constant voltage"
    case float = "Float"
    case done = "Complete"
    case stopped = "Stopped"

    var active: Bool { [.precharge, .cc, .cv, .float].contains(self) }
}

extension PSUModel {
    /// The current readback is a few mA off and reads 0 below ~4 mA, so an end
    /// current below this would never be seen reliably.
    static let chargeEndFloor = 0.03
    /// The current must stay below the end current this long before the charge ends.
    static let chargeEndHold: TimeInterval = 30

    var chargeActive: Bool { chargePhase.active }

    /// Why these settings can't be used, or nil.
    func chargeProblem(_ s: ChargeSettings) -> String? {
        if !(1...12).contains(s.cells) { return "Cells must be 1–12" }
        if s.volts > limits.maxVolts + 0.001 {
            return String(format: "Charge voltage %.2f V is above the %.2f V soft limit", s.volts, limits.maxVolts)
        }
        if s.amps <= 0 || s.amps > limits.maxAmps + 0.0005 {
            return String(format: "Charge current must be above 0 and at most the %.3f A soft limit", limits.maxAmps)
        }
        if s.endAmps < Self.chargeEndFloor {
            return "End current must be at least 30 mA: the supply's current reading isn't reliable below that"
        }
        if s.endAmps >= s.amps { return "End current must be below the charge current" }
        if !(0.1...48).contains(s.maxHours) { return "Time limit must be 0.1–48 h" }
        if s.storage, s.chemistry.storageVolts == nil { return "Storage charge is only available for Li-ion / LiPo" }
        return nil
    }

    func startCharge(_ settings: ChargeSettings? = nil, done: Done? = nil) {
        let s = settings ?? charge
        guard connected else { reject("Not connected", done); return }
        guard !chargeActive else { reject("A charge is already running", done); return }
        guard !seqRunning else { reject("Stop the sequence first", done); return }
        guard !outputOn, ramp == nil else { reject("Turn the output off and connect the battery before starting", done); return }
        if let problem = chargeProblem(s) { reject(problem, done); return }

        charge = s
        resetTotals()
        lastTrip = nil
        message = nil
        chargeNote = nil
        chargeSawCC = false
        chargeChecked = false
        chargeEndSince = nil
        chargeStarted = Date()
        // Lithium starts at pre-charge current until the first reading shows the cell isn't
        // deeply discharged; the battery voltage can't be read while the output is off.
        let startAmps = s.chemistry.prechargeBelow == nil ? s.amps : s.prechargeAmps
        chargePhase = s.chemistry.prechargeBelow == nil ? .cc : .precharge
        chargeCommandPending = true
        run({ dev in
            try dev.setCurrent(startAmps)
            try dev.setVoltage(s.volts)
            try dev.setOutput(true)
            usleep(300_000)
            return try dev.readAll()
        }, done: { err in
            self.chargeCommandPending = false
            if let err { self.finishCharge(.stopped, "Couldn't start: \(err)") }
            done?(err)
        })
    }

    func stopCharge(_ note: String = "Stopped by user", done: Done? = nil) {
        guard chargeActive else { done?(nil); return }
        finishCharge(.stopped, note, done: done)
    }

    /// Ends the charge: phase first (so the output-off isn't reported as unexpected), then OUT0.
    private func finishCharge(_ phase: ChargePhase, _ note: String, done: Done? = nil) {
        guard chargeActive else { done?(nil); return }  // already ended (e.g. USB link lost)
        chargePhase = phase
        chargeNote = note
        post(phase == .done ? "Charge complete" : "Charge stopped",
             note + String(format: " (%.0f mAh, %.2f Wh)", ah * 1000, wh))
        guard outputOn || chargeCommandPending else { done?(nil); return }
        expectingOff = true
        run({ dev in
            try dev.setOutput(false)
            usleep(200_000)
            return try dev.readAll()
        }, done: done)
    }

    private func setChargeCurrent(_ amps: Double, phase: ChargePhase) {
        chargePhase = phase
        chargeCommandPending = true
        run({ dev in
            try dev.setCurrent(amps)
            return try dev.readAll()
        }, done: { _ in self.chargeCommandPending = false })
    }

    /// Called on every reading.
    func advanceCharge(_ now: Date) {
        guard chargeActive, !chargeCommandPending, outputOn, let started = chargeStarted else { return }
        let s = charge
        if chargePhase != .float, now.timeIntervalSince(started) > s.maxHours * 3600 {
            finishCharge(.stopped, String(format: "Time limit of %g h reached before the charge finished", s.maxHours))
            return
        }
        let perCell = vout / Double(s.cells)
        // First reading with the output on: close to the battery's own voltage, since lithium
        // starts at the low pre-charge current. (Nothing connected reads as the setpoint.)
        if !chargeChecked {
            chargeChecked = true
            if let floor = s.chemistry.overDischargedBelow, perCell < floor {
                finishCharge(.stopped, String(format:
                    "The battery reads %.2f V (%.2f V per cell), below the %.1f V over-discharge limit. Check the " +
                    "connection and polarity; a cell that really sat this low may be damaged and shouldn't be charged.",
                    vout, perCell, floor))
                return
            }
            // The supply can't sink current: above the target it just reads the battery at ~0 A.
            if s.storage, let level = s.chemistry.storageVolts, perCell > level + 0.02, iout < 0.005 {
                finishCharge(.stopped, String(format:
                    "The battery is at %.2f V per cell, already above the %.2f V storage level. The supply can't " +
                    "discharge it: use a charger with a storage (discharge) function, or run it down in use.",
                    perCell, level))
                return
            }
        }
        switch chargePhase {
        case .precharge:
            if let low = s.chemistry.prechargeBelow, perCell >= low + 0.05 || cv {
                setChargeCurrent(s.amps, phase: .cc)
            }
        case .cc:
            if !cv { chargeSawCC = true }
            if let low = s.chemistry.prechargeBelow, !cv, perCell < low {
                setChargeCurrent(s.prechargeAmps, phase: .precharge)
            } else if cv {
                chargePhase = .cv
                chargeEndSince = nil
            }
        case .cv:
            if !cv {
                chargePhase = .cc
                chargeEndSince = nil
            } else if iout <= s.endAmps {
                if chargeEndSince == nil { chargeEndSince = now }
                if now.timeIntervalSince(chargeEndSince!) >= Self.chargeEndHold { completeCharge() }
            } else {
                chargeEndSince = nil
            }
        default:
            break
        }
    }

    private func completeCharge() {
        let s = charge
        let note = chargeSawCC || ah > 0.002
            ? (s.storage ? "Storage level reached: " : "") + String(format: "current fell below %.0f mA", s.endAmps * 1000)
            : "The current was below the end current from the start: the battery was already " +
              (s.storage ? "at storage level" : "full") + ", or isn't connected"
        if s.float, let fv = s.chemistry.floatVolts {
            chargePhase = .float
            chargeNote = note + String(format: "; holding at %.2f V float", fv * Double(s.cells))
            post("Charge complete", chargeNote! + String(format: " (%.0f mAh)", ah * 1000))
            chargeCommandPending = true
            run({ dev in
                try dev.setVoltage(fv * Double(s.cells))
                return try dev.readAll()
            }, done: { _ in self.chargeCommandPending = false })
        } else {
            finishCharge(.done, note)
        }
    }
}
