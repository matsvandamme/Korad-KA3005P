// Charger and memory editor tabs.

import SwiftUI

// MARK: - Charger

/// The battery's voltage and current and what has been charged so far: the part of the Charger
/// tab that is redrawn with every reading.
struct ChargeReadings: View {
    @ObservedObject var readings: WindowReadings

    var body: some View {
        let _ = Redraws.count("ChargeReadings")
        let r = readings.now
        LabeledContent("Battery") {
            Text(Fmt.value(r.vout, .volts) + "   " + Fmt.value(r.iout, .amps)).monospacedDigit()
        }
        LabeledContent("Charged") {
            Text(String(format: "%.0f mAh   %.2f Wh", r.ah * 1000, r.wh)).monospacedDigit()
        }
    }
}

struct ChargerTab: View {
    @ObservedObject var m: PSUModel
    let readings: WindowReadings

    var body: some View {
        let _ = Redraws.count("ChargerTab")
        let s = m.charge
        let problem = m.chargeProblem(s)
        Form {
            Section {
                Picker("Chemistry", selection: $m.charge.chemistry) {
                    ForEach(Chemistry.allCases) { Text($0.label).tag($0) }
                }
                LabeledContent("Cells in series") {
                    Stepper(value: $m.charge.cells, in: 1...12) { Text("\(s.cells)").monospacedDigit() }
                }
                if let level = s.chemistry.storageVolts {
                    Picker("Charge to", selection: $m.charge.storage) {
                        Text(String(format: "Full (%.2f V per cell)", s.chemistry.chargeVolts)).tag(false)
                        Text(String(format: "Storage (%.2f V per cell)", level)).tag(true)
                    }
                    .pickerStyle(.segmented)
                }
                LabeledContent("Charge voltage") {
                    Text(String(format: "%.2f V (%.2f V per cell)", s.volts, s.perCellVolts)).monospacedDigit()
                }
                LabeledContent("Capacity") { unitField($m.charge.capacityMah, "mAh", label: "Battery capacity, milliamp-hours") }
                if s.capacityMah > 0 {
                    Picker("Charge rate", selection: $m.charge.rate) {
                        ForEach(s.chemistry.rates, id: \.self) { r in
                            Text(String(format: "%g C (%.0f mA)", r, s.capacityMah * r)).tag(r)
                        }
                    }
                    .pickerStyle(.segmented)
                    if let note = sizingNote(s) {
                        Text(note).font(.caption).foregroundStyle(.orange)
                    }
                }
                LabeledContent("Charge current") { unitField($m.charge.amps, "A", label: "Charge current, amps") }
                LabeledContent("End when current falls below") { unitField($m.charge.endAmps, "A", label: "End current, amps") }
                LabeledContent("Time limit") { unitField($m.charge.maxHours, "h", label: "Time limit, hours") }
                if let fv = s.chemistry.floatVolts {
                    Toggle(String(format: "Hold at float voltage (%.2f V) afterwards", fv * Double(s.cells)), isOn: $m.charge.float)
                }
            } header: {
                Text("Battery")
            } footer: {
                Text("Enter the capacity and the currents and time limit are filled in: lithium at the chosen rate, ending at C/20; lead-acid ending at C/33 (C is the capacity in Ah). You can still adjust them, and the cell's datasheet has the final say. Lithium cells below the over-discharge limit (2.5 V per cell, LiFePO4 2.0 V) are refused. Storage charge only charges up: the supply can't discharge a cell that's above storage level. NiMH and NiCd aren't supported: they need a different end-of-charge method.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .disabled(m.chargeActive)
            // Size from capacity whenever it, the rate or the chemistry changes; manual edits
            // to the currents afterwards stand until one of those changes again.
            .onChange(of: m.charge.chemistry) { _, chem in
                if !chem.rates.contains(m.charge.rate) { m.charge.rate = chem.rates[1] }
                resize()
            }
            .onChange(of: m.charge.capacityMah) { _, _ in resize() }
            .onChange(of: m.charge.rate) { _, _ in resize() }

            Section("Charge") {
                HStack {
                    Button(m.chargeActive ? "Stop Charging" : "Start Charging") {
                        m.chargeActive ? m.stopCharge() : m.startCharge()
                    }
                    .disabled(!m.connected || (!m.chargeActive && (problem != nil || m.outputOn || m.seqRunning)))
                    .help(!m.connected ? "Connect the supply first" : (!m.chargeActive && m.seqRunning ? "Stop the sequence first" : ""))
                    Spacer()
                    Text(m.chargePhase.rawValue)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(phaseColor)
                }
                if !m.chargeActive, m.limits.timerOn, m.limits.timerMinutes * 60 < s.maxHours * 3600 {
                    Text(String(format: "The Safety timer cut-off switches the output off after %g min, before this charge's %g h limit, so it may end the charge early.",
                                m.limits.timerMinutes, s.maxHours))
                        .font(.caption).foregroundStyle(.orange)
                }
                if !m.chargeActive {
                    if let problem {
                        Text(problem).font(.caption).foregroundStyle(.orange)
                    } else if m.outputOn {
                        Text("Turn the output off, connect the battery, then start.").font(.caption).foregroundStyle(.orange)
                    }
                }
                if m.chargePhase != .idle {
                    if m.chargeActive, let started = m.chargeStarted {
                        LabeledContent("Elapsed") { ElapsedText(since: started).monospacedDigit() }
                    }
                    ChargeReadings(readings: readings)
                }
                if let note = m.chargeNote {
                    Text(note).font(.caption).foregroundStyle(m.chargePhase == .done || m.chargePhase == .float ? Color.green : Color.orange)
                }
            }

            Section("Before you start") {
                VStack(alignment: .leading, spacing: 6) {
                    bullet("Connect the battery only while charging and disconnect it afterwards: the supply has no reverse-current protection and can slowly drain a battery left on its terminals.")
                    bullet("Check the polarity. Reversing a battery on the supply's output can damage both.")
                    bullet("For lithium, check once with a multimeter that the terminals really sit at the charge voltage: the supply's voltage setting isn't calibrated for charging accuracy.")
                    bullet("Don't leave a charge unattended. The app stops on the end current, the time limit and any Safety cut-off, but it can't see the battery's temperature.")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func resize() {
        guard !m.chargeActive, m.charge.capacityMah > 0 else { return }
        let sized = m.charge.sized(maxAmps: m.limits.maxAmps)
        if sized != m.charge { m.charge = sized }
    }

    /// Why the capacity-based values don't quite fit this supply, if they don't.
    private func sizingNote(_ s: ChargeSettings) -> String? {
        let c = s.capacityMah / 1000
        if c * s.rate > m.limits.maxAmps {
            return String(format: "%.2f A would exceed the %.3f A soft limit, so the current is capped.", c * s.rate, m.limits.maxAmps)
        }
        if c * s.chemistry.endFraction < PSUModel.chargeEndFloor {
            if s.endAmps >= s.amps {
                return "This cell is too small to charge with this supply: its end current would be below the 30 mA the supply can read reliably."
            }
            return "The end current is raised to 30 mA, the lowest the supply can read reliably, so the cell stops a little short of full."
        }
        return nil
    }

    private var phaseColor: Color {
        switch m.chargePhase {
        case .done, .float: return .green
        case .stopped: return .orange
        case .idle: return .secondary
        default: return .accentColor
        }
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("•")
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// `label` is what VoiceOver calls the field: the visible name is a separate text.
    private func unitField(_ value: Binding<Double>, _ unit: String, label: String) -> some View {
        HStack(spacing: 4) {
            NumberField(value: value, live: true, label: label)
            Text(unit).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Memories

final class MemoryForm: ObservableObject {
    @Published var volts = Array(repeating: 0.0, count: 5)
    @Published var amps = Array(repeating: 0.0, count: 5)
}

struct MemoryTab: View {
    @ObservedObject var m: PSUModel
    @StateObject private var form = MemoryForm()

    var body: some View {
        let _ = Redraws.count("MemoryTab")
        let blocked = !m.connected || m.outputOn || m.memoryBusy || m.chargeActive || m.seqRunning
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("Read from Supply") { m.readMemories() }
                if m.memoryBusy { ProgressView().controlSize(.small) }
                Spacer()
            }
            .disabled(blocked)
            Caption("The supply can only show a memory by recalling it into the setpoints, so reading and saving need the output off. Your current setpoints are put back afterwards, and every save is read back to check it.")
                .fixedSize(horizontal: false, vertical: true)

            // One memory per block: what's stored, then the values to save and the two actions.
            // (A single row per memory is too wide for the tool panel.)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(0..<5, id: \.self) { i in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("M\(i + 1)").bold()
                            Text(m.memories[i].map { Fmt.value($0.volts, .volts) + "   " + Fmt.value($0.amps, .amps) } ?? "not read yet")
                                .monospacedDigit()
                                .foregroundStyle(m.memories[i] == nil ? .secondary : .primary)
                            Spacer()
                            Button("Recall") { m.recall(i + 1) }
                                .help("Put M\(i + 1) into the setpoints")
                        }
                        HStack(spacing: 6) {
                            NumberField(value: $form.volts[i], digits: 2, live: true, width: 64, label: "M\(i + 1) volts")
                            Text("V").foregroundStyle(.secondary)
                            NumberField(value: $form.amps[i], digits: 3, live: true, width: 64, label: "M\(i + 1) amps")
                            Text("A").foregroundStyle(.secondary)
                            Spacer()
                            Button("Save to M\(i + 1)") { m.writeMemory(i + 1, volts: form.volts[i], amps: form.amps[i]) }
                        }
                    }
                    if i < 4 { Divider() }
                }
            }
            .disabled(blocked)

            if m.outputOn {
                Text("Turn the output off to read or change the memories.").font(.caption).foregroundStyle(.orange)
            }
        }
        .onChange(of: m.memories) { _, slots in
            for (i, s) in slots.enumerated() {
                if let s {
                    form.volts[i] = s.volts
                    form.amps[i] = s.amps
                }
            }
        }
    }
}
