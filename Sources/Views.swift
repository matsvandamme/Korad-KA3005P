// Main window, menu bar panel and their pieces.
//
// No @State or @Binding anywhere: in this SDK they need the SwiftUI macro plugin,
// which ships with Xcode but not the Command Line Tools. Small view state lives in
// @StateObject holders instead, and bindings are passed as plain Binding values.

import AppKit
import Charts
import SwiftUI

// MARK: - Main window

struct ContentView: View {
    @ObservedObject var m: PSUModel
    @ObservedObject var ui: UIState
    @ObservedObject var settings: AppSettings
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            ConnectionBar(m: m)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            Divider()
            HStack(alignment: .top, spacing: 0) {
                ScrollView { ControlPanel(m: m).padding(16) }
                    .frame(width: 370)
                    .background(Brand.canvas)
                Divider()
                TabView(selection: $ui.tab) {
                    ChartTab(m: m, ui: ui).padding(12).tabItem { Text("Chart") }.tag(MainTab.chart)
                    SequenceTab(m: m).padding(12).tabItem { Text("Sequence") }.tag(MainTab.sequence)
                    ChargerTab(m: m).tabItem { Text("Charger") }.tag(MainTab.charger)
                    MemoryTab(m: m).padding(12).tabItem { Text("Memories") }.tag(MainTab.memories)
                    SafetyTab(m: m).tabItem { Text("Safety") }.tag(MainTab.safety)
                    LogTab(m: m).padding(12).tabItem { Text("Log & API") }.tag(MainTab.log)
                }
                .padding(10)
                .tourSpot(.tabs)
            }
        }
        .frame(minWidth: 980, minHeight: 660)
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
            Spacer()
            // Connecting is automatic; this only says where.
            if !m.selectedPort.isEmpty {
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

struct ControlPanel: View {
    @ObservedObject var m: PSUModel
    @FocusState private var focus: SetpointField?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(spacing: 8) {
                Meter(value: String(format: "%05.2f", m.vout), unit: "V", lit: m.outputOn && m.cv, color: Brand.accent)
                Meter(value: String(format: "%5.3f", m.iout), unit: "A", lit: m.outputOn && !m.cv, color: Brand.current)
                HStack {
                    Text(String(format: "%.2f W", m.power)).monospacedDigit()
                    Spacer()
                    ModeBadge(m: m)
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            .opacity(m.connected ? 1 : 0.4)
            .tourSpot(.meters)

            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                // Max voltage is blocked while the output is on: one click would put the full
                // soft-limit voltage on whatever is connected.
                SetpointRow(label: "Voltage", text: $m.voltsText, current: String(format: "%.2f V", m.vset),
                            placeholder: String(format: "%.2f", m.vset), max: m.limits.maxVolts,
                            maxEnabled: !m.outputOn,
                            maxHelp: m.outputOn ? "Turn the output off to jump to max voltage"
                                                : String(format: "Set to the %.2f V soft limit", m.limits.maxVolts),
                            focus: $focus, field: .volts) { m.apply(volts: $0) }
                SetpointRow(label: "Current", text: $m.ampsText, current: String(format: "%.3f A", m.iset),
                            placeholder: String(format: "%.3f", m.iset), max: m.limits.maxAmps,
                            maxEnabled: true,
                            maxHelp: String(format: "Set to the %.3f A soft limit", m.limits.maxAmps),
                            focus: $focus, field: .amps) { m.apply(amps: $0) }
            }
            .disabled(m.chargeActive)
            .tourSpot(.setpoints)
            .onChange(of: m.focusRequest) { _, request in
                guard let request else { return }
                focus = request
                m.focusRequest = nil
            }

            VStack(alignment: .leading, spacing: 6) {
                Caption("Quick voltage")
                HStack(spacing: 4) {
                    ForEach(PSUModel.quickVolts, id: \.self) { v in
                        Button(String(format: "%g V", v)) {
                            m.apply(volts: v)
                        }
                        .disabled(v > m.limits.maxVolts)
                    }
                }
                Caption("Quick current")
                HStack(spacing: 6) {
                    ForEach(PSUModel.quickAmps, id: \.self) { a in
                        Button(a < 0.5 ? String(format: "%.0f mA", a * 1000) : String(format: "%g A", a)) {
                            m.apply(amps: a)
                        }
                        .disabled(a > m.limits.maxAmps)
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

            HStack {
                Text(String(format: "%.4f Ah   %.4f Wh", m.ah, m.wh))
                if let since = m.outputOnSince { Text("  on " + hms(Date().timeIntervalSince(since))) }
                Spacer()
                Button("Reset") { m.resetTotals() }.controlSize(.small)
            }
            .font(.callout.monospacedDigit())
            .foregroundStyle(.secondary)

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
    let value: String
    let unit: String
    let lit: Bool
    let color: Color
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(value).font(.system(size: 48, weight: .medium, design: .monospaced)).foregroundStyle(Brand.ink)
            Text(unit).font(.title2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10).fill(Brand.card))
        // Increase Contrast: a clearly visible card edge.
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(contrast == .increased ? 0.6 : 0.08), lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(unit == "V" ? "Measured voltage" : "Measured current")
        .accessibilityValue("\(value) \(unit == "V" ? "volts" : "amps")\(lit ? ", in control" : "")")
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
        let s = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let v = Double(s), v >= 0, v.isFinite, range?.contains(v) ?? true else { return nil }
        return v
    }

    private func format(_ v: Double) -> String {
        v.formatted(.number.precision(.fractionLength(0...digits)).grouping(.never))
    }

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

// MARK: - Chart

enum ChartWindow: String, CaseIterable, Identifiable {
    case m1 = "1 min", m5 = "5 min", m30 = "30 min", h2 = "2 h", all = "All"
    var id: String { rawValue }
    var seconds: TimeInterval? {
        switch self {
        case .m1: return 60
        case .m5: return 300
        case .m30: return 1800
        case .h2: return 7200
        case .all: return nil
        }
    }
}

/// Where the pointer is over the charts: the moment it points at, and which chart it's over.
final class ChartHover: ObservableObject {
    @Published var time: Date?
    @Published var chart: String?
}

final class ChartPrefs: ObservableObject {
    @Published var showPower = UserDefaults.standard.object(forKey: "showPower") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showPower, forKey: "showPower") }
    }
}

struct ChartTab: View {
    @ObservedObject var m: PSUModel
    @ObservedObject var ui: UIState  // holds the time range, which the tour watches
    @StateObject private var prefs = ChartPrefs()
    @StateObject private var hover = ChartHover()

    var body: some View {
        let data = m.chartData(window: ui.chartWindow.seconds)
        let axis = TimeAxis(window: ui.chartWindow.seconds, first: data.first?.t, now: Date())
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("Window", selection: $ui.chartWindow) {
                    ForEach(ChartWindow.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 340)
                Toggle("Power", isOn: $prefs.showPower)
                Spacer()
                Button("Clear") { m.clearHistory() }
            }
            SeriesChart(title: "Voltage", unit: "V", data: data, value: \.v, color: Brand.accent, axis: axis, hover: hover)
            SeriesChart(title: "Current", unit: "A", data: data, value: \.i, color: Brand.current, axis: axis, hover: hover)
            if prefs.showPower {
                SeriesChart(title: "Power", unit: "W", data: data, value: \.p, color: Brand.power, axis: axis, hover: hover)
            }
        }
    }
}

/// The charts' time axis. A fixed range always spans the whole range, ending now, so new data
/// enters at the right and scrolls left; "All" spans from the first reading. Marks sit at round
/// steps counted back from now ("now", "−1 min", "−2 min" …), so they don't squeeze together as
/// data comes in; the step only gets coarser when "All" grows past six of them.
struct TimeAxis {
    let start: Date
    let end: Date
    let step: TimeInterval

    init(window: TimeInterval?, first: Date?, now: Date) {
        end = now
        let earliest = now.addingTimeInterval(-60)
        start = window.map { now.addingTimeInterval(-$0) } ?? min(first ?? earliest, earliest)
        let span = now.timeIntervalSince(start)
        step = [10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200, 14_400, 28_800, 86_400]
            .first { span / $0 <= 6 } ?? 86_400
    }

    var marks: [Date] {
        stride(from: 0, through: end.timeIntervalSince(start) + 0.001, by: step).map { end.addingTimeInterval(-$0) }
    }

    static func label(_ ago: TimeInterval) -> String {
        let s = Int(ago.rounded())
        switch s {
        case 0: return "now"
        case ..<60: return "−\(s) s"
        case ..<3600: return "−\(s / 60) min"
        default: return s % 3600 == 0 ? "−\(s / 3600) h" : "−\(s / 3600) h \(s % 3600 / 60) min"
        }
    }
}

struct SeriesChart: View {
    let title: String
    let unit: String
    let data: [Sample]
    let value: KeyPath<Sample, Double>
    let color: Color
    let axis: TimeAxis
    @ObservedObject var hover: ChartHover

    private var yDomain: ClosedRange<Double> {
        let values = data.map { $0[keyPath: value] }
        let lo = min(values.min() ?? 0, 0)
        let hi = values.max() ?? 0
        let minimumSpan = unit == "A" ? 0.01 : (unit == "W" ? 0.1 : 1)
        return lo...max(hi, lo + minimumSpan)
    }

    /// The reading nearest the hovered moment, if the pointer is over a chart.
    private var hovered: Sample? {
        guard let t = hover.time, !data.isEmpty else { return nil }
        var lo = 0, hi = data.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if data[mid].t < t { lo = mid + 1 } else { hi = mid }
        }
        if lo > 0, t.timeIntervalSince(data[lo - 1].t) < data[lo].t.timeIntervalSince(t) { lo -= 1 }
        return data[lo]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.caption.weight(.semibold))
                if let last = data.last {
                    Text(String(format: "%.3f %@", last[keyPath: value], unit))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            let h = hovered
            Chart {
                ForEach(data, id: \.t) { s in
                    LineMark(x: .value("Time", s.t), y: .value(unit, s[keyPath: value]))
                        .foregroundStyle(color)
                        .lineStyle(StrokeStyle(lineWidth: 1.5))
                }
                // Linked crosshair: the same moment on every chart, the readout on the hovered one.
                if let h {
                    RuleMark(x: .value("Time", h.t))
                        .foregroundStyle(Color.secondary)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .annotation(position: .top, spacing: 4,
                                    overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                            if hover.chart == title { readout(h) }
                        }
                    PointMark(x: .value("Time", h.t), y: .value(unit, h[keyPath: value]))
                        .foregroundStyle(color)
                        .symbolSize(30)
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let location):
                                let origin = proxy.plotFrame.map { geo[$0].origin } ?? .zero
                                hover.time = proxy.value(atX: location.x - origin.x, as: Date.self)
                                hover.chart = title
                            case .ended:
                                if hover.chart == title {
                                    hover.time = nil
                                    hover.chart = nil
                                }
                            }
                        }
                }
            }
            // Never a zero-height range: a flat trace (e.g. 0 A) would get no scale labels, and
            // without that label column the plot widens and its times no longer line up with the
            // other charts, which the linked hover line relies on.
            .chartYScale(domain: yDomain)
            .chartYAxisLabel(unit)
            // Fixed-width axis labels: otherwise the plot area resizes (and everything in it
            // jumps sideways) whenever a rescale changes the label widths, e.g. "5" -> "12.5".
            .chartYAxis {
                AxisMarks(position: .trailing) { mark in
                    AxisGridLine()
                    AxisValueLabel {
                        if let v = mark.as(Double.self) {
                            Text(v.formatted(.number.precision(.significantDigits(1...3))))
                                .monospacedDigit()
                                .frame(width: 34, alignment: .leading)
                        }
                    }
                }
            }
            .chartXScale(domain: axis.start...axis.end)
            .chartXAxis {
                AxisMarks(values: axis.marks) { mark in
                    AxisGridLine()
                    AxisTick()
                    // Centred on the mark; "now" at the right edge is right-aligned so it fits, and
                    // the leftmost mark left-aligned.
                    let d = mark.as(Date.self) ?? axis.end
                    let ago = axis.end.timeIntervalSince(d)
                    AxisValueLabel(anchor: ago < 0.5 ? .topTrailing : (ago > axis.end.timeIntervalSince(axis.start) - 0.5 ? .topLeading : .top)) {
                        Text(TimeAxis.label(ago))
                    }
                }
            }
            .frame(minHeight: 110)
        }
    }
}

extension SeriesChart {
    /// The hover readout: this chart's value first, then the other values, mode and totals.
    func readout(_ s: Sample) -> some View {
        let clock = s.t.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute().second())
        let mine = s[keyPath: value]
        return VStack(alignment: .leading, spacing: 2) {
            Text("\(clock)  (\(TimeAxis.label(axis.end.timeIntervalSince(s.t))))")
                .font(.caption2).foregroundStyle(.secondary)
            Text(String(format: unit == "A" ? "%.3f %@" : "%.2f %@", mine, unit))
                .font(.callout.weight(.semibold).monospacedDigit())
                .foregroundStyle(color)
            Text(String(format: "%.2f V   %.3f A   %.2f W", s.v, s.i, s.p))
                .font(.caption.monospacedDigit())
            Text(String(format: "%@   %.4f Ah   %.4f Wh", s.mode.isEmpty ? "–" : s.mode, s.ah, s.wh))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill(Brand.card))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15)))
        .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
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
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Button(m.seqRunning ? "Stop" : "Run Sequence") {
                    if m.seqRunning { m.stopSequence(turnOff: m.seqOffAtEnd) } else { m.startSequence() }
                }
                .disabled(!m.connected || m.steps.isEmpty)
                Toggle("Loop", isOn: $m.seqLoop)
                Toggle("Output off at end", isOn: $m.seqOffAtEnd)
                Spacer()
                if m.seqRunning, let i = m.seqIndex {
                    Text("Step \(i + 1) of \(m.steps.count)" + (m.seqRemaining.map { String(format: " · %.0f s left", $0) } ?? ""))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            ScrollView {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                    GridRow {
                        Text("#"); Text("Volts"); Text("Amps"); Text("Seconds"); Text("Output"); Text("")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    ForEach($m.steps) { $step in
                        let idx = m.steps.firstIndex { $0.id == step.id } ?? 0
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
                    POST /set         {"volts": 5, "amps": 0.5}
                    POST /output      {"on": true}
                    POST /protection  {"ovp": true, "ocp": false}
                    POST /recall      {"slot": 1}
                    POST /save        {"slot": 1}
                    """)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    Caption("Only reachable from this Mac. POSTs need Content-Type: application/json; browser requests are refused. Soft limits apply.")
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
