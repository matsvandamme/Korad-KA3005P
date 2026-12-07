// Main window, menu bar panel and their pieces.
//
// No @State or @Binding anywhere: in this SDK they need the SwiftUI macro plugin,
// which ships with Xcode but not the Command Line Tools. Small view state lives in
// @StateObject holders instead, and bindings are passed as plain Binding values.

import AppKit
import Combine
import SwiftUI

// MARK: - Main window

struct ContentView: View {
    @ObservedObject var m: PSUModel
    @ObservedObject var ui: UIState
    @ObservedObject var settings: AppSettings
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The live readings for this window; they pause while the window can't be seen. Not
    /// observed here: this view passes them on to the few views that show readings.
    private let readings = Shared.mainReadings

    var body: some View {
        let _ = Redraws.count("ContentView")
        VStack(spacing: 0) {
            ConnectionBar(m: m)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            Divider()
            HStack(alignment: .top, spacing: 0) {
                ScrollView { ControlPanel(m: m, readings: readings).padding(16) }
                    .frame(width: 370)
                    .background(Brand.canvas)
                Divider()
                TabView(selection: $ui.tab) {
                    ChartTab(m: m, ui: ui, scene: Shared.mainChart, prefs: Shared.mainChart.prefs).padding(12).tabItem { Text("Chart") }.tag(MainTab.chart)
                    SequenceTab(m: m).padding(12).tabItem { Text("Sequence") }.tag(MainTab.sequence)
                    ChargerTab(m: m, readings: readings).tabItem { Text("Charger") }.tag(MainTab.charger)
                    MemoryTab(m: m).padding(12).tabItem { Text("Memories") }.tag(MainTab.memories)
                    SafetyTab(m: m).tabItem { Text("Safety") }.tag(MainTab.safety)
                    LogTab(m: m).padding(12).tabItem { Text("Log & API") }.tag(MainTab.log)
                }
                .padding(10)
                .tourSpot(.tabs)
            }
        }
        .frame(minWidth: 980, minHeight: 660)
        .background(WindowReader { Shared.mainReadings.attach($0) })
        .overlayPreferenceValue(TourAnchors.self) { anchors in
            TourOverlay(m: m, ui: ui, anchors: anchors)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: ui.tourStep)
        .onAppear {
            Shared.openWindow = openWindow
            // KA3005P_TOUR_STEP=n opens the tour at step n (screenshots, testing).
            if let n = ProcessInfo.processInfo.environment["KA3005P_TOUR_STEP"].flatMap(Int.init) {
                ui.go(n)
            } else if settings.noticeAccepted, !settings.welcomeShown, ui.tourStep == nil {
                ui.startTour()
            }
        }
        // The safety notice comes first; the tour follows once it's accepted.
        .sheet(isPresented: Binding(get: { !settings.noticeAccepted || ui.showNotice },
                                    set: { if !$0 { ui.showNotice = false } })) {
            SafetyNoticeView(s: settings) {
                ui.showNotice = false
                if !settings.welcomeShown, ui.tourStep == nil { ui.startTour() }
            }
            .interactiveDismissDisabled(!settings.noticeAccepted)
        }
        .tint(Brand.accent)
    }
}

struct ConnectionBar: View {
    @ObservedObject var m: PSUModel

    var body: some View {
        let _ = Redraws.count("ConnectionBar")
        HStack(spacing: 10) {
            VMATLockup(height: 20)
            Text("KA3005P").font(.headline).foregroundStyle(.secondary)
            Divider().frame(height: 18).padding(.horizontal, 4)
            HStack(spacing: 10) {
            Circle()
                .fill(m.connected ? Color.green : (m.connecting ? Color.orange : Color.secondary))
                .frame(width: 9, height: 9)
            Text(m.idn ?? (m.connecting ? "Connecting…" : (m.selectedPort.isEmpty ? "Looking for the supply…" : "Not connected")))
                .font(.callout.weight(.medium))
            if !m.connected, let e = m.error {
                Text(e).font(.caption).foregroundStyle(.red).lineLimit(1)
            }
            }
            .tourSpot(.connection)
            if m.demo {
                DemoBar(m: m)
            } else if !m.connected, !m.connecting, !m.supplyFound {
                Button("Try Demo Mode") { m.setDemo(true) }
                    .controlSize(.small)
                    .help("Try the app with a simulated supply")
            }
            Spacer()
            // Connecting is automatic; this only says where.
            if m.demo {
                Text("Simulated supply").font(.caption).foregroundStyle(.secondary)
            } else if !m.selectedPort.isEmpty {
                Text(m.selectedPort.replacingOccurrences(of: "/dev/cu.", with: ""))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .help(m.portDevices[m.selectedPort]?.name ?? "")
            }
        }
    }
}

// MARK: - Front panel

enum SetpointField: Hashable {
    case volts, amps
}

/// Shown beside the connection status in demo mode: a badge that can't be missed, what the
/// simulated supply is connected to, and the way out.
struct DemoBar: View {
    @ObservedObject var m: PSUModel

    var body: some View {
        HStack(spacing: 8) {
            Label("Demo", systemImage: "theatermasks")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule().fill(Brand.power.opacity(0.25)))
                .overlay(Capsule().stroke(Brand.power, lineWidth: 1))
                .help("A simulated supply: nothing real is being controlled")
                .accessibilityLabel("Demo mode, simulated supply")
            Picker("Simulated load", selection: Binding(get: { m.demoLoad }, set: { m.setDemoLoad($0) })) {
                ForEach(DemoLoad.allCases) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
            .help("What is connected to the simulated supply")
            Button(m.supplyFound ? "Connect to the Supply" : "Exit Demo Mode") { m.setDemo(false) }
                .controlSize(.small)
                .help(m.supplyFound ? "A supply was found: leave demo mode and connect to it" : "Go back to looking for a supply")
        }
    }
}

/// The three large readouts. Their numbers are live labels fed by the readings (LiveLabel),
/// so this view itself is redrawn only when the outline moves between CV and CC.
struct MetersView: View {
    let readings: WindowReadings
    let cvLit: Bool
    let ccLit: Bool

    var body: some View {
        let _ = Redraws.count("MetersView")
        Meter(text: number { String(format: "%05.2f", $0.vout) }, widest: "00.00", unit: "V", lit: cvLit, color: Brand.accent)
        Meter(text: number { String(format: "%5.3f", $0.iout) }, widest: "0.000", unit: "A", lit: ccLit, color: Brand.current)
        // Power is never the controlling quantity, so its readout is never outlined.
        Meter(text: number { String(format: "%06.2f", $0.power) }, widest: "000.00", unit: "W", lit: false, color: Brand.power)
    }

    private func number(_ format: @escaping (LiveReadings.Reading) -> String) -> AnyPublisher<String, Never> {
        readings.$now.map(format).removeDuplicates().eraseToAnyPublisher()
    }
}

/// The charge and energy totals, and how long the output has been on.
struct TotalsLine: View {
    let readings: WindowReadings
    let since: Date?
    let reset: () -> Void

    private static let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize, weight: .regular)

    var body: some View {
        let _ = Redraws.count("TotalsLine")
        HStack(alignment: .firstTextBaseline) {
            LiveLabel(text: readings.$now.map { Fmt.value($0.ah, .ampHours) + "   " + Fmt.value($0.wh, .wattHours) }
                                .removeDuplicates().eraseToAnyPublisher(),
                      widest: "00.0000 Ah   000.0000 Wh", font: Self.font, color: .secondaryLabelColor,
                      name: "Charge and energy since the last reset")
            if let since {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("on")
                    // Ticks by itself once a second.
                    LiveLabel(text: Timer.publish(every: 1, on: .main, in: .common).autoconnect()
                                        .map { _ in hms(max(0, Date().timeIntervalSince(since))) }.eraseToAnyPublisher(),
                              initial: hms(max(0, Date().timeIntervalSince(since))), widest: "000:00:00", font: Self.font,
                              color: .secondaryLabelColor, name: "Output on for")
                }
            }
            Spacer()
            Button("Reset", action: reset).controlSize(.small)
        }
        .font(.callout.monospacedDigit())
        .foregroundStyle(.secondary)
    }
}

/// What's being typed into the two setpoint fields. Kept out of the model, so typing doesn't
/// redraw everything that follows the model.
final class SetpointDraft: ObservableObject {
    @Published var volts = ""
    @Published var amps = ""
}

struct SetpointsView: View {
    @ObservedObject var m: PSUModel
    @StateObject private var draft = SetpointDraft()
    @FocusState private var focus: SetpointField?

    var body: some View {
        let _ = Redraws.count("SetpointsView")
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
            // Max voltage is blocked while the output is on: one click would put the full
            // soft-limit voltage on whatever is connected.
            SetpointRow(label: "Voltage", text: $draft.volts, current: Fmt.value(m.vset, .volts),
                        placeholder: Fmt.value(m.vset, .volts, unit: false), max: m.limits.maxVolts,
                        maxEnabled: !m.outputOn,
                        maxHelp: m.outputOn ? "Turn the output off to jump to max voltage"
                                            : String(format: "Set to the %.2f V soft limit", m.limits.maxVolts),
                        focus: $focus, field: .volts) { m.apply(volts: $0) }
            SetpointRow(label: "Current", text: $draft.amps, current: Fmt.value(m.iset, .amps),
                        placeholder: Fmt.value(m.iset, .amps, unit: false), max: m.limits.maxAmps,
                        maxEnabled: true,
                        maxHelp: String(format: "Set to the %.3f A soft limit", m.limits.maxAmps),
                        focus: $focus, field: .amps) { m.apply(amps: $0) }
        }
        .disabled(m.chargeActive)
        .onChange(of: m.focusRequest) { _, request in
            guard let request else { return }
            focus = request
            m.focusRequest = nil
        }
    }
}

struct ControlPanel: View {
    @ObservedObject var m: PSUModel
    let readings: WindowReadings

    var body: some View {
        let _ = Redraws.count("ControlPanel")
        VStack(alignment: .leading, spacing: 18) {
            VStack(spacing: 8) {
                MetersView(readings: readings, cvLit: m.outputOn && m.cv, ccLit: m.outputOn && !m.cv)
                HStack {
                    Spacer()
                    ModeBadge(m: m)
                }
                .frame(minHeight: 18)
            }
            .opacity(m.connected ? 1 : 0.4)
            .tourSpot(.meters)

            SetpointsView(m: m).tourSpot(.setpoints)

            VStack(alignment: .leading, spacing: 6) {
                Caption("Quick voltage")
                HStack(spacing: 4) {
                    ForEach(PSUModel.quickVolts, id: \.self) { v in
                        Button(String(format: "%g V", v)) {
                            m.apply(volts: v)
                        }
                        .disabled(v > m.limits.maxVolts)
                        .help(v > m.limits.maxVolts ? "Above the \(Fmt.field(m.limits.maxVolts, maxDecimals: 2)) V soft limit (Safety tab)" : "")
                    }
                }
                Caption("Quick current")
                HStack(spacing: 6) {
                    ForEach(PSUModel.quickAmps, id: \.self) { a in
                        Button(a < 0.5 ? String(format: "%.0f mA", a * 1000) : String(format: "%g A", a)) {
                            m.apply(amps: a)
                        }
                        .disabled(a > m.limits.maxAmps)
                        .help(a > m.limits.maxAmps ? "Above the \(Fmt.field(m.limits.maxAmps, maxDecimals: 3)) A soft limit (Safety tab)" : "")
                    }
                }
                Caption("Memories — click to recall, right-click to save")
                HStack(spacing: 6) {
                    ForEach(1...5, id: \.self) { n in
                        Button("M\(n)") { m.recall(n) }
                            .disabled(m.outputOn)
                            .help(m.outputOn ? "Turn the output off to recall" : "Recall M\(n) from the supply")
                            .contextMenu { Button("Save Current Setpoints to M\(n)") { m.save(n) } }
                    }
                }
            }
            .tourSpot(.quick)

            HStack(spacing: 8) {
                ProtectionButton(name: "OVP", state: m.ovp) { m.setProtection(ovp: $0) }
                ProtectionButton(name: "OCP", state: m.ocp) { m.setProtection(ocp: $0) }
            }
            .tourSpot(.protection)

            HStack(spacing: 6) {
                Toggle("Soft start", isOn: $m.softStart)
                    .help("When the output switches on, ramp the voltage up from 0 instead of jumping, " +
                          "to limit the inrush into capacitors. Not usable with OVP on.")
                NumberField(value: $m.softStartSeconds, digits: 1, live: true, width: 44, range: PSUModel.rampSeconds,
                            label: "Soft start duration, seconds")
                    .disabled(!m.softStart)
                Text("s").foregroundStyle(.secondary)
                Spacer()
                Toggle("Soft end", isOn: $m.softEnd)
                    .help("When the output is switched off, ramp the voltage down to 0 first, then switch off " +
                          "and put the setpoint back. Skipped with OVP on, by ⌘. and by cut-offs.")
                NumberField(value: $m.softEndSeconds, digits: 1, live: true, width: 44, range: PSUModel.rampSeconds,
                            label: "Soft end duration, seconds")
                    .disabled(!m.softEnd)
                Text("s").foregroundStyle(.secondary)
            }
            .tourSpot(.soft)

            OutputButton(m: m).tourSpot(.output)
            if let r = m.ramp {
                Caption(r.up
                    ? String(format: "Soft start: ramping up to %.2f V. Press Output to switch off now.", r.to)
                    : "Soft end: ramping down, then off. Press Output to switch off now.")
            }
            if m.chargeActive {
                Caption("The charger is controlling the supply (Charger tab).")
            }

            TotalsLine(readings: readings, since: m.outputOnSince) { m.resetTotals() }

            if let trip = m.lastTrip {
                Label(trip, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.red)
            }
            if let msg = m.message {
                Text(msg).font(.caption).foregroundStyle(.orange)
            }
        }
        .disabled(!m.connected)
    }
}

struct Caption: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.caption).foregroundStyle(.secondary) }
}

struct Meter: View {
    /// The number, as it changes.
    let text: AnyPublisher<String, Never>
    let widest: String
    let unit: String
    let lit: Bool
    let color: Color
    @Environment(\.colorSchemeContrast) private var contrast

    private static let font = NSFont.monospacedSystemFont(ofSize: 48, weight: .medium)

    var body: some View {
        let spokenUnit = ["V": "volts", "A": "amps"][unit] ?? "watts"
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            LiveLabel(text: text, widest: widest, font: Self.font, color: NSColor(Brand.ink), alignment: .right,
                      name: ["V": "Measured voltage", "A": "Measured current"][unit] ?? "Measured power",
                      spoken: { "\($0.trimmingCharacters(in: .whitespaces)) \(spokenUnit)\(lit ? ", in control" : "")" })
            Text(unit).font(.title2).foregroundStyle(.secondary).accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10).fill(Brand.card))
        // Increase Contrast: a clearly visible card edge.
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(contrast == .increased ? 0.6 : 0.08), lineWidth: 1))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(lit ? color : .clear, lineWidth: 2))
    }
}

struct ModeBadge: View {
    @ObservedObject var m: PSUModel

    var body: some View {
        if m.outputOn {
            Text(m.cv ? "CV" : "CC")
                .font(.caption.bold())
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 4).fill(m.cv ? Brand.accent : Brand.current).opacity(0.25))
        }
    }
}

/// Applies only on Return or Set, never per keystroke: a live output follows VSET instantly.
/// Out-of-range input turns red and stays in the field instead of being clamped.
struct SetpointRow: View {
    let label: String
    let text: Binding<String>
    let current: String
    let placeholder: String
    let max: Double
    let maxEnabled: Bool
    let maxHelp: String
    let focus: FocusState<SetpointField?>.Binding
    let field: SetpointField
    let apply: (Double) -> Void

    var body: some View {
        let valid = text.wrappedValue.isEmpty || parse() != nil
        GridRow {
            Text(label)
            TextField(placeholder, text: text)
                .accessibilityLabel("\(label) setpoint")
                .textFieldStyle(.roundedBorder)
                .frame(width: 70)
                .focused(focus, equals: field)
                .foregroundStyle(valid ? Color.primary : Color.red)
                .help(String(format: "0 – %g (soft limit)", max))
                .onSubmit(submit)
                .onExitCommand { text.wrappedValue = "" }  // Esc: forget what was typed
            Button("Set", action: submit).disabled(text.wrappedValue.isEmpty || !valid)
            Button("Max") { apply(max) }.disabled(!maxEnabled).help(maxHelp)
            // Fixed width so crossing 10 V doesn't resize the column.
            Text(current).monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 64, alignment: .trailing)
        }
    }

    /// Accepts a decimal comma; nil if unparseable or outside 0...max.
    private func parse() -> Double? {
        let s = text.wrappedValue.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let v = Double(s), (0...max).contains(v) else { return nil }
        return v
    }

    private func submit() {
        guard let v = parse() else { return }
        apply(v)
        text.wrappedValue = ""
    }
}

/// The text being typed into a NumberField; nil while not editing (shows the bound value).
final class NumberFieldText: ObservableObject {
    @Published var text: String?
}

/// Text field for a non-negative Double that owns its text while you type.
///
/// TextField(value:format:) can't be used here: the window re-renders several times a
/// second with new readings, and each re-render resets an unparseable entry (e.g. an
/// emptied field) back to the bound value, so a value could never be replaced.
///
/// `live`: the value follows every valid keystroke (sequence steps, so Run uses what's
/// on screen). Otherwise it's committed on Return or when the field loses focus.
/// `submit` runs after Return. Invalid entries (or ones outside `range`) show red; pending (valid, not yet committed) ones orange.
struct NumberField: View {
    let value: Binding<Double>
    var digits = 3
    var live = false
    var width: CGFloat = 70
    var range: ClosedRange<Double>?
    var submit: (() -> Void)?
    /// False: only Return applies; clicking away discards the typed value (the menu bar panel,
    /// where a setpoint shouldn't change just because the panel closed).
    var commitOnBlur = true
    /// What VoiceOver calls the field, e.g. "Step 2 volts": the visible label is often a column
    /// header or a separate Text, which VoiceOver doesn't connect to the field.
    var label: String?
    @StateObject private var editing = NumberFieldText()
    @FocusState private var focused: Bool

    private func parse(_ s: String) -> Double? {
        guard let v = Fmt.parse(s), range?.contains(v) ?? true else { return nil }
        return v
    }

    private func format(_ v: Double) -> String { Fmt.field(v, maxDecimals: digits) }

    private func commit() {
        if let t = editing.text, let v = parse(t) { value.wrappedValue = v }
        editing.text = nil
    }

    var body: some View {
        let text = Binding<String>(
            get: { editing.text ?? format(value.wrappedValue) },
            set: { new in
                editing.text = new
                if live, let v = parse(new) { value.wrappedValue = v }
            })
        let invalid = editing.text.map { parse($0) == nil } ?? false
        let pending = !live && !invalid && editing.text.map { parse($0) != value.wrappedValue } == true
        TextField("", text: text)
            .textFieldStyle(.roundedBorder)
            .frame(width: width)
            .accessibilityLabel(label ?? "")
            .foregroundStyle(invalid ? Color.red : (pending ? Color.orange : Color.primary))
            .help(pending ? "Press Return to apply" : range.map { String(format: "%g – %g", $0.lowerBound, $0.upperBound) } ?? "")
            .focused($focused)
            .onSubmit {
                commit()
                submit?()
            }
            .onExitCommand { editing.text = nil }  // Esc: back to the value in effect
            .onChange(of: focused) { _, isFocused in
                guard !isFocused else { return }
                if commitOnBlur { commit() } else { editing.text = nil }
            }
            // Changed from elsewhere (clamped limit, ramp, deleted step): show the new value.
            .onChange(of: value.wrappedValue) { _, new in
                if let t = editing.text, parse(t) != new, live || !focused { editing.text = nil }
            }
    }
}

/// On/off button for a setting the supply can't report; the app sends it on every connect.
struct ProtectionButton: View {
    let name: String
    let state: Bool
    let set: (Bool) -> Void

    var body: some View {
        Button { set(!state) } label: {
            HStack(spacing: 6) {
                Text(name).bold()
                Text(state ? "ON" : "OFF")
                    .foregroundStyle(state ? Color.green : Color.secondary)
            }
            .frame(maxWidth: .infinity)
        }
        .help("\(name): output switches off when the set \(name == "OVP" ? "voltage" : "current") is exceeded. " +
              "The supply can't report this setting, so the app sends it every time it connects.")
    }
}

struct OutputButton: View {
    @ObservedObject var m: PSUModel

    var body: some View {
        Button { m.setOutput(!m.outputOn) } label: {
            Text(m.outputOn ? "OUTPUT ON" : "OUTPUT OFF")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .foregroundStyle(m.outputOn ? Color.white : Color.primary)
                .background(RoundedRectangle(cornerRadius: 8).fill(m.outputOn ? Color.green : Color.secondary.opacity(0.2)))
        }
        .buttonStyle(.plain)
        .disabled(!m.connected)
    }
}

func hms(_ t: TimeInterval) -> String {
    let s = Int(t)
    return String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
}

// MARK: - Window

/// Hands SwiftUI code the window it is shown in.
struct WindowReader: NSViewRepresentable {
    let onChange: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let v = Probe()
        v.onChange = onChange
        return v
    }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class Probe: NSView {
        var onChange: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() { onChange?(window) }
    }
}

// MARK: - Sequence

final class RampForm: ObservableObject {
    @Published var from = 0.0
    @Published var to = 12.0
    @Published var step = 1.0
    @Published var dwell = 2.0
    @Published var amps = 0.5
}

struct SequenceTab: View {
    @ObservedObject var m: PSUModel
    @StateObject private var ramp = RampForm()

    var body: some View {
        let _ = Redraws.count("SequenceTab")
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Button(m.seqRunning ? "Stop" : "Run Sequence") {
                    if m.seqRunning { m.stopSequence(turnOff: m.seqOffAtEnd) } else { m.startSequence() }
                }
                .disabled(!m.connected || m.steps.isEmpty)
                .help(!m.connected ? "Connect the supply first" : (m.steps.isEmpty ? "Add a step first" : ""))
                Toggle("Loop", isOn: $m.seqLoop)
                Toggle("Output off at end", isOn: $m.seqOffAtEnd)
                Spacer()
                if m.seqRunning, let i = m.seqIndex {
                    // Counts down by itself: the model no longer redraws this view with every reading.
                    TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                        Text("Step \(i + 1) of \(m.steps.count)" + (m.seqRemaining.map { String(format: " · %.0f s left", $0) } ?? ""))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }

            ScrollView {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                    GridRow {
                        Text("#"); Text("Volts"); Text("Amps"); Text("Seconds"); Text("Output"); Text("")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    // One lookup table per render: searching the list for every row took
                    // rows × rows comparisons, which adds up with a long ramp.
                    let positions = Dictionary(m.steps.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
                    ForEach($m.steps) { $step in
                        let idx = positions[step.id] ?? 0
                        GridRow {
                            Text(m.seqIndex == idx ? "▶ \(idx + 1)" : "\(idx + 1)")
                                .monospacedDigit()
                                .foregroundStyle(m.seqIndex == idx ? Color.accentColor : Color.secondary)
                            NumberField(value: $step.volts, digits: 2, live: true, label: "Step \(idx + 1) volts")
                            NumberField(value: $step.amps, digits: 3, live: true, label: "Step \(idx + 1) amps")
                            NumberField(value: $step.seconds, digits: 2, live: true, label: "Step \(idx + 1) seconds")
                            Toggle("", isOn: $step.output).labelsHidden()
                                .accessibilityLabel("Step \(idx + 1) output on")
                            Button { m.steps.removeAll { $0.id == step.id } } label: {
                                Image(systemName: "trash").frame(width: 22, height: 22).contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Delete step \(idx + 1)")
                            .help("Delete step \(idx + 1)")
                        }
                        .textFieldStyle(.roundedBorder)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .disabled(m.seqRunning)

            HStack {
                Button("Add Step") {
                    var s = m.steps.last ?? Step()
                    s.id = UUID()
                    m.steps.append(s)
                }
                Button("Clear All") { m.steps.removeAll() }
                Spacer()
                Text("Total " + hms(m.steps.reduce(0) { $0 + $1.seconds })).monospacedDigit().foregroundStyle(.secondary)
            }
            .disabled(m.seqRunning)

            GroupBox("Ramp generator — appends one step per voltage") {
                HStack(alignment: .bottom, spacing: 10) {
                    field("From V", $ramp.from)
                    field("To V", $ramp.to)
                    field("Step V", $ramp.step)
                    field("Dwell s", $ramp.dwell)
                    field("Current A", $ramp.amps)
                    Button("Add Ramp") { m.addRamp(from: ramp.from, to: ramp.to, step: ramp.step, dwell: ramp.dwell, amps: ramp.amps) }
                }
                .padding(6)
            }
            .disabled(m.seqRunning)
        }
    }

    private func field(_ label: String, _ value: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Caption(label)
            NumberField(value: value, live: true, label: "Ramp " + label)
        }
    }
}

// MARK: - Safety

/// Edits go into m.limitsDraft and take effect together with Apply Changes (or Return in a
/// field): a half-typed limit ("0" on the way to "0.5" for Max current) would otherwise cut
/// the output mid-edit.
struct SafetyTab: View {
    @ObservedObject var m: PSUModel

    var body: some View {
        let _ = Redraws.count("SafetyTab")
        // Editing a value back to what's applied clears the draft again.
        let l = Binding<Limits>(get: { m.limitsDraft ?? m.limits },
                                set: { m.limitsDraft = $0 == m.limits ? nil : $0 })
        Form {
            Section {
                LabeledContent("Max voltage") { unitField(l.maxVolts, "V", label: "Maximum voltage, volts") }
                LabeledContent("Max current") { unitField(l.maxAmps, "A", label: "Maximum current, amps") }
            } header: {
                Text("Soft limits")
            } footer: {
                Text("Nothing above these can be set from the app, its API or the MCP server, and the output is switched off if the front panel goes above them.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                cutoff("Timer", l.timerOn) { Text("after"); unitField(l.timerMinutes, "min", label: "Timer cut-off, minutes") }
                cutoff("Over-current", l.tripOn) {
                    Text("≥"); unitField(l.tripAmps, "A", label: "Over-current threshold, amps")
                    Text("for"); unitField(l.tripSeconds, "s", label: "Over-current duration, seconds")
                }
                cutoff("Charge", l.ahOn) { Text("≥"); unitField(l.ahLimit, "Ah", digits: 4, label: "Charge cut-off, amp-hours") }
                cutoff("Energy", l.whOn) { Text("≥"); unitField(l.whLimit, "Wh", digits: 4, label: "Energy cut-off, watt-hours") }
            } header: {
                Text("Automatic cut-offs")
            } footer: {
                Text("When one triggers, the output is switched off and a notification is shown. Charge and energy count from the last Reset on the front panel.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    Text(m.limitsDraft == nil ? "All changes applied" : "You have changes that aren't applied yet")
                        .font(.callout)
                        .foregroundStyle(m.limitsDraft == nil ? Color.secondary : Color.orange)
                    Spacer()
                    Button("Revert") { m.limitsDraft = nil }
                        .disabled(m.limitsDraft == nil)
                    Button("Apply Changes", action: apply)
                        .buttonStyle(.borderedProminent)
                        .disabled(m.limitsDraft == nil)
                }
            }

            Section("Notifications") {
                Toggle("Notify on current limit (CC), cut-offs, unexpected output off, sequence done and USB loss",
                       isOn: $m.notificationsOn)
            }

            if let trip = m.lastTrip {
                Section("Last cut-off") {
                    HStack {
                        Label(trip, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                        Spacer()
                        Button("Clear") { m.lastTrip = nil }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func apply() {
        guard let d = m.limitsDraft else { return }
        m.limits = d  // clamped to the hardware range by Limits.clamped()
        m.limitsDraft = nil
    }

    private func unitField(_ value: Binding<Double>, _ unit: String, digits: Int = 3, label: String) -> some View {
        HStack(spacing: 4) {
            NumberField(value: value, digits: digits, live: true, width: digits > 3 ? 84 : 70, submit: apply, label: label)
            Text(unit).foregroundStyle(.secondary)
        }
    }

    private func cutoff<Content: View>(_ title: String, _ on: Binding<Bool>, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 6) {
            Toggle(title, isOn: on).frame(width: 140, alignment: .leading)
            Spacer()
            content()
        }
    }
}

// MARK: - Log & API

struct LogTab: View {
    @ObservedObject var m: PSUModel

    var body: some View {
        let _ = Redraws.count("LogTab")
        ScrollView {
            content.padding(.trailing, 8)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupBox("CSV logging") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Button(m.logging ? "Stop Logging" : "Start Logging") {
                            m.logging ? m.stopLogging() : m.startLogging()
                        }
                        if let url = m.logURL {
                            Circle().fill(Color.red).frame(width: 8, height: 8)
                            Text(url.lastPathComponent).font(.callout.monospaced())
                        }
                    }
                    HStack {
                        Button("Open Logs Folder") {
                            try? FileManager.default.createDirectory(at: PSUModel.logDirectory, withIntermediateDirectories: true)
                            NSWorkspace.shared.open(PSUModel.logDirectory)
                        }
                        Button("Export Chart History…") { m.exportHistory() }
                            .disabled(!m.hasReadings || m.exporting)
                        if m.exporting { ProgressView().controlSize(.small) }
                    }
                    Caption("One row per reading: time, setpoints, volts, amps, watts, mode, Ah and Wh. Saved in ~/Library/Application Support/KA3005P/logs.")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            }

            GroupBox("Local API") {
                VStack(alignment: .leading, spacing: 6) {
                    Text(m.apiStatus).font(.callout.monospaced()).textSelection(.enabled)
                    Text("""
                    GET  /status               readings, setpoints, output, totals
                    GET  /history?seconds=60   recent samples
                    GET  /stats?seconds=60     min, max, mean, mAh, Wh
                    POST /set             {"volts": 5, "amps": 0.5}
                    POST /output          {"on": true}
                    POST /protection      {"ovp": true, "ocp": false}
                    POST /recall          {"slot": 1}
                    POST /save            {"slot": 1}
                    GET  /memories             M1–M5 as last read
                    POST /memories/read   (output off)
                    POST /memory          {"slot": 5, "volts": 5, "amps": 0.5}
                    POST /sequence/run    {"steps": [{"volts": 5, "amps": 0.5, "seconds": 10}]}
                    POST /sequence/stop   {"output_off": true}
                    POST /charge/start    {"chemistry": "li-ion", "cells": 1, "amps": 0.5}
                    POST /charge/stop
                    """)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    Caption("Only reachable from this Mac. POSTs need Content-Type: application/json; browser requests are refused. Soft limits apply. The README lists every option.")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            }

            GroupBox("AI Assistants (MCP)") {
                MCPSetupView()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
            }
            Caption("Webhooks are set up in Settings (⌘,).")
        }
    }
}
