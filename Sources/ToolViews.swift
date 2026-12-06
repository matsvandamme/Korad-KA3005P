// Charger and memory editor tabs.

import SwiftUI

// MARK: - Charger

struct ChargerTab: View {
    @ObservedObject var m: PSUModel

    var body: some View {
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
                LabeledContent("Charge current") { unitField($m.charge.amps, "A") }
                LabeledContent("End when current falls below") { unitField($m.charge.endAmps, "A") }
                LabeledContent("Time limit") { unitField($m.charge.maxHours, "h") }
                if let fv = s.chemistry.floatVolts {
                    Toggle(String(format: "Hold at float voltage (%.2f V) afterwards", fv * Double(s.cells)), isOn: $m.charge.float)
                }
            } header: {
                Text("Battery")
            } footer: {
                Text("Typical: charge at 0.5 C and end at 0.05–0.1 C, where C is the capacity in Ah (a 2000 mAh cell: 1 A, ending at 0.1–0.2 A). Check the cell's datasheet. Lithium cells below the over-discharge limit (2.5 V per cell, LiFePO4 2.0 V) are refused. Storage charge only charges up: the supply can't discharge a cell that's above storage level. NiMH and NiCd aren't supported: they need a different end-of-charge method.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .disabled(m.chargeActive)

            Section("Charge") {
                HStack {
                    Button(m.chargeActive ? "Stop charging" : "Start charging") {
                        m.chargeActive ? m.stopCharge() : m.startCharge()
                    }
                    .disabled(!m.connected || (!m.chargeActive && (problem != nil || m.outputOn || m.seqRunning)))
                    Spacer()
                    Text(m.chargePhase.rawValue)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(phaseColor)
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
                        LabeledContent("Elapsed") { Text(hms(Date().timeIntervalSince(started))).monospacedDigit() }
                    }
                    LabeledContent("Battery") {
                        Text(String(format: "%.2f V   %.3f A", m.vout, m.iout)).monospacedDigit()
                    }
                    LabeledContent("Charged") {
                        Text(String(format: "%.0f mAh   %.2f Wh", m.ah * 1000, m.wh)).monospacedDigit()
                    }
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

    private func unitField(_ value: Binding<Double>, _ unit: String) -> some View {
        HStack(spacing: 4) {
            NumberField(value: value, live: true)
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
        let blocked = !m.connected || m.outputOn || m.memoryBusy || m.chargeActive || m.seqRunning
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("Read from supply") { m.readMemories() }
                if m.memoryBusy { ProgressView().controlSize(.small) }
                Spacer()
            }
            .disabled(blocked)
            Caption("The supply can only show a memory by recalling it into the setpoints, so reading and saving need the output off. Your current setpoints are put back afterwards, and every save is read back to check it.")
                .fixedSize(horizontal: false, vertical: true)

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text("Slot"); Text("Stored"); Text("Volts"); Text("Amps"); Text(""); Text("")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                ForEach(0..<5, id: \.self) { i in
                    GridRow {
                        Text("M\(i + 1)").bold()
                        Text(m.memories[i].map { String(format: "%.2f V  %.3f A", $0.volts, $0.amps) } ?? "—")
                            .monospacedDigit()
                            .frame(width: 130, alignment: .leading)
                        NumberField(value: $form.volts[i], digits: 2, live: true)
                        NumberField(value: $form.amps[i], digits: 3, live: true)
                        Button("Save to M\(i + 1)") { m.writeMemory(i + 1, volts: form.volts[i], amps: form.amps[i]) }
                        Button("Recall") { m.recall(i + 1) }
                    }
                }
            }
            .disabled(blocked)

            if m.outputOn {
                Text("Turn the output off to read or change the memories.").font(.caption).foregroundStyle(.orange)
            }
            if let msg = m.message {
                Text(msg).font(.caption).foregroundStyle(.orange)
            }
            Spacer()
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
