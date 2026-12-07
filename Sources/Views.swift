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
                    ChartTab(m: m, ui: ui, ticks: readings.ticks).padding(12).tabItem { Text("Chart") }.tag(MainTab.chart)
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

/// The three large readouts. The only part of the control panel that is redrawn with every
/// reading.
struct MetersView: View {
    @ObservedObject var readings: WindowReadings
    let cvLit: Bool
    let ccLit: Bool

    var body: some View {
        let _ = Redraws.count("MetersView")
        let r = readings.now
        Meter(value: String(format: "%05.2f", r.vout), unit: "V", lit: cvLit, color: Brand.accent)
        Meter(value: String(format: "%5.3f", r.iout), unit: "A", lit: ccLit, color: Brand.current)
        // Power is never the controlling quantity, so its readout is never outlined.
        Meter(value: String(format: "%06.2f", r.power), unit: "W", lit: false, color: Brand.power)
    }
}

/// The charge and energy totals, and how long the output has been on.
struct TotalsLine: View {
    @ObservedObject var readings: WindowReadings
    let since: Date?
    let reset: () -> Void

    var body: some View {
        let _ = Redraws.count("TotalsLine")
        HStack {
            Text(Fmt.value(readings.now.ah, .ampHours) + "   " + Fmt.value(readings.now.wh, .wattHours))
            if let since {
                HStack(spacing: 4) {
                    Text("on")
                    ElapsedText(since: since)
                }
                .padding(.leading, 6)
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
        .accessibilityLabel(["V": "Measured voltage", "A": "Measured current"][unit] ?? "Measured power")
        .accessibilityValue("\(value) \(["V": "volts", "A": "amps"][unit] ?? "watts")\(lit ? ", in control" : "")")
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

// MARK: - Chart

enum ChartWindow: String, CaseIterable, Identifiable {
    case m1 = "1 min", m5 = "5 min", m30 = "30 min", h2 = "2 h", all = "All"
    var id: String { rawValue }
    /// "All" is Zoom to Fit: everything so far, then a fixed view.
    var label: String { self == .all ? "Fit" : rawValue }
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
    @Published var showPower = Prefs.store.object(forKey: "showPower") as? Bool ?? true {
        didSet { Prefs.store.set(showPower, forKey: "showPower") }
    }
    @Published var confirmClear = false
}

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

/// What the charts show: following live data (the right edge is now), or a fixed stretch of the
/// past after you drag, swipe, zoom or step back. Like a logic analyser: "Go Live" returns.
final class ChartViewport: ObservableObject {
    @Published var live = true
    @Published var span: TimeInterval = 300
    @Published var end = Date()  // right edge while not live
    /// Plot width in points and the charts' frame in window coordinates (top-left origin), for
    /// turning drags, swipes and the pointer position into time.
    var plotWidth: CGFloat = 600
    var chartsFrame: CGRect = .zero
    var first: () -> Date? = { nil }
    var dragStart: Date?
    /// The window the charts are in; events in other windows (Help, Settings) are left alone.
    weak var window: NSWindow?
    private var monitor: Any?

    static let spanRange: ClosedRange<TimeInterval> = 10...86_400

    func visibleEnd(_ now: Date = Date()) -> Date { live ? now : end }

    func goLive() { live = true }

    /// Moves the view so its right edge is at `e`; reaching now switches back to live.
    func setEnd(_ e: Date, now: Date = Date()) {
        if e >= now {
            live = true
            return
        }
        // Don't scroll past the oldest reading (keep at least a tenth of the view on data).
        let oldest = (first() ?? now).addingTimeInterval(span * 0.1)
        end = max(e, min(oldest, now))
        live = false
    }

    func pan(by seconds: TimeInterval) { setEnd(visibleEnd().addingTimeInterval(seconds)) }

    /// Zooms around `anchor` (the pointer's moment); in live mode the right edge stays at now.
    func zoom(by factor: Double, around anchor: Date?) {
        let now = Date()
        let newSpan = (span * factor).clamped(to: Self.spanRange)
        guard !live, let anchor else {
            span = newSpan
            return
        }
        let right = visibleEnd(now)
        let fromRight = right.timeIntervalSince(anchor) / span
        span = newSpan
        setEnd(anchor.addingTimeInterval(fromRight * newSpan), now: now)
    }

    func fit() {
        let now = Date()
        span = max(60, now.timeIntervalSince(first() ?? now)).clamped(to: Self.spanRange)
        end = now
        live = false
    }

    /// The moment under a point in window coordinates.
    func time(atWindowX x: CGFloat) -> Date {
        let f = Double((x - chartsFrame.minX) / max(plotWidth, 1)).clamped(to: 0...1)
        return visibleEnd().addingTimeInterval(-span * (1 - f))
    }

    /// Trackpad swipe, Shift-scroll, ⌘-scroll, pinch over the charts; ← → and End in the window.
    func startMonitoring() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify, .keyDown]) { [weak self] e in
            guard let self, let w = e.window, w === self.window, let content = w.contentView else { return e }
            if e.type == .keyDown {
                // Typing in a field, or (with Full Keyboard Access) a focused control such as
                // the range picker, which needs the arrow keys itself.
                if w.firstResponder is NSText || w.firstResponder is NSControl { return e }
                switch e.keyCode {
                case 123: self.pan(by: -self.span / 4); return nil  // ←
                case 124: self.pan(by: self.span / 4); return nil   // →
                case 119: self.goLive(); return nil                 // End (fn-→)
                default: return e
                }
            }
            let p = CGPoint(x: e.locationInWindow.x, y: content.bounds.height - e.locationInWindow.y)
            guard self.chartsFrame.contains(p) else { return e }
            let pointer = self.time(atWindowX: p.x)
            if e.type == .magnify {
                self.zoom(by: 1 / max(0.2, 1 + e.magnification), around: pointer)
                return nil
            }
            let dx = e.hasPreciseScrollingDeltas ? e.scrollingDeltaX : e.scrollingDeltaX * 10
            let dy = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY : e.scrollingDeltaY * 10
            if e.modifierFlags.contains(.command) {
                self.zoom(by: exp(-dy * 0.005), around: pointer)
                return nil
            }
            guard abs(dx) > abs(dy) else { return e }
            self.pan(by: -dx / max(self.plotWidth, 1) * self.span)
            return nil
        }
    }

    func stopMonitoring() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

struct ChartTab: View {
    @ObservedObject var m: PSUModel
    @ObservedObject var ui: UIState  // holds the chosen range, which the tour watches
    /// Redraws the charts with every reading, while the window can be seen.
    @ObservedObject var ticks: ReadingTicks
    @StateObject private var prefs = ChartPrefs()
    @StateObject private var hover = ChartHover()
    @StateObject private var view = ChartViewport()

    var body: some View {
        let _ = Redraws.count("ChartTab")
        let now = Date()
        let end = view.visibleEnd(now)
        let start = end.addingTimeInterval(-view.span)
        // One point per pixel column or so (at least every half second), averaged.
        let data = m.store.points(from: start.timeIntervalSince1970, to: view.live ? nil : end.timeIntervalSince1970,
                                  slot: SampleStore.slotWidth(forSpan: view.span))
        let nearest: (Date) -> Sample? = { [store = m.store] in store.nearest(to: $0.timeIntervalSince1970) }
        let axis = TimeAxis(start: start, end: end, live: view.live, now: now)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                // A preset sets the zoom; Fit shows everything so far. None is selected after a
                // pinch or ⌘-scroll to another width.
                Picker("Range", selection: Binding<ChartWindow?>(
                    get: { ChartWindow.allCases.first { $0.seconds == view.span } },
                    set: { w in
                        guard let w else { return }
                        ui.chartWindow = w
                        if let s = w.seconds { view.span = s } else { view.fit() }
                    })) {
                    ForEach(ChartWindow.allCases) { Text($0.label).tag(Optional($0)) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 340)
                Toggle("Power", isOn: $prefs.showPower)
                Spacer()
                Button("Clear…") { prefs.confirmClear = true }
                    .disabled(!m.hasReadings)
                    .help("Remove all readings from the charts")
            }
            .confirmationDialog("Clear the chart history?", isPresented: $prefs.confirmClear) {
                Button("Clear History", role: .destructive) { m.clearHistory() }
            } message: {
                Text("All readings are removed from the charts. This can't be undone. Log files aren't affected.")
            }
            VStack(alignment: .leading, spacing: 10) {
                SeriesChart(title: "Voltage", unit: "V", data: data, value: \.v, raw: \.v, nearest: nearest, color: Brand.accent, axis: axis, hover: hover, view: view)
                SeriesChart(title: "Current", unit: "A", data: data, value: \.i, raw: \.i, nearest: nearest, color: Brand.current, axis: axis, hover: hover, view: view)
                if prefs.showPower {
                    SeriesChart(title: "Power", unit: "W", data: data, value: \.p, raw: \.p, nearest: nearest, color: Brand.power, axis: axis, hover: hover, view: view)
                }
            }
            .background(GeometryReader { g in
                Color.clear
                    .onAppear { view.chartsFrame = g.frame(in: .global) }
                    .onChange(of: g.frame(in: .global)) { _, f in view.chartsFrame = f }
            })
            .background(WindowReader { [weak view] in view?.window = $0 })
            .overlay {
                if !m.hasReadings {
                    ContentUnavailableView {
                        Label("No Readings Yet", systemImage: "chart.xyaxis.line")
                    } description: {
                        Text(m.connected ? "Readings appear here as they arrive."
                                         : "Readings appear here once the supply is connected.")
                    } actions: {
                        if !m.connected, !m.connecting, !m.demo, !m.supplyFound {
                            Button("Try Demo Mode") { m.setDemo(true) }
                        }
                    }
                }
            }
            .overlay(alignment: .topTrailing) {
                if !view.live {
                    Button { view.goLive() } label: { Label("Go Live", systemImage: "forward.end.fill") }
                        .buttonStyle(.borderedProminent)
                        .help("Follow the newest readings again (End, or double-click a chart)")
                        .padding(.trailing, 48)
                }
            }
        }
        .onAppear {
            view.first = { [weak m] in m?.store.first?.t }
            if let s = ui.chartWindow.seconds { view.span = s } else { view.fit() }
            view.startMonitoring()
        }
        .onDisappear { view.stopMonitoring() }
    }
}

/// The charts' time axis. Live, it ends at now with marks counted back from it ("now",
/// "−10 s", "−1 min" …); looking back, it shows clock times at round steps. The step is the
/// smallest that gives at most six intervals, so marks never squeeze together.
struct TimeAxis {
    let start: Date
    let end: Date
    let live: Bool
    let now: Date
    let step: TimeInterval

    init(start: Date, end: Date, live: Bool, now: Date) {
        self.start = start
        self.end = end
        self.live = live
        self.now = now
        let span = end.timeIntervalSince(start)
        step = [10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200, 14_400, 28_800, 86_400]
            .first { span / $0 <= 6 } ?? 86_400
    }

    /// The value plotted along x. Live, it's seconds before the end (0, −10, −20 …) so the marks
    /// keep the same values from one frame to the next; looking back, it's clock time, which
    /// stays put too. Charts keys each axis label by its value, and labels at Dates that moved
    /// every frame piled up in SwiftUI's graph until the app crashed after about an hour.
    func x(_ d: Date) -> Double { live ? d.timeIntervalSince(end) : d.timeIntervalSince1970 }
    func date(_ x: Double) -> Date { live ? end.addingTimeInterval(x) : Date(timeIntervalSince1970: x) }
    var domain: ClosedRange<Double> { x(start)...x(end) }

    var marks: [Double] {
        if live {
            return stride(from: 0, through: end.timeIntervalSince(start) + 0.001, by: step).map { -$0 }
        }
        let t0 = (start.timeIntervalSince1970 / step).rounded(.up) * step
        return Array(stride(from: t0, through: end.timeIntervalSince1970, by: step))
    }

    func label(_ x: Double) -> String {
        if live { return Self.label(-x) }
        let d = date(x)
        return step < 60
            ? d.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
            : d.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    }

    func anchor(_ x: Double) -> UnitPoint {
        guard live else { return .top }
        let ago = -x
        return ago < 0.5 ? .topTrailing : (ago > end.timeIntervalSince(start) - 0.5 ? .topLeading : .top)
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
    let data: [ChartPoint]
    let value: KeyPath<ChartPoint, Double>
    // The readout and the latest value show the readings themselves, not the averaged line.
    let raw: KeyPath<Sample, Double>
    let nearest: (Date) -> Sample?
    let color: Color
    let axis: TimeAxis
    @ObservedObject var hover: ChartHover
    let view: ChartViewport

    private var quantity: Quantity { unit == "A" ? .amps : (unit == "W" ? .watts : .volts) }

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
        return nearest(t)
    }

    var body: some View {
        let _ = Redraws.count("SeriesChart")
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.caption.weight(.semibold))
                if !data.isEmpty, let last = nearest(axis.end) {
                    Text(Fmt.value(last[keyPath: raw], quantity))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            let h = hovered
            Chart {
                ForEach(data, id: \.t) { s in
                    LineMark(x: .value("Time", axis.x(s.t)), y: .value(unit, s[keyPath: value]))
                        .foregroundStyle(color)
                        .lineStyle(StrokeStyle(lineWidth: 1.5))
                }
                // Linked crosshair: the same moment on every chart, the readout on the hovered one.
                if let h {
                    RuleMark(x: .value("Time", axis.x(h.t)))
                        .foregroundStyle(Color.secondary)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .annotation(position: .top, spacing: 4,
                                    overflowResolution: .init(x: .fit(to: .plot), y: .fit(to: .plot))) {
                            if hover.chart == title { readout(h) }
                        }
                    PointMark(x: .value("Time", axis.x(h.t)), y: .value(unit, h[keyPath: raw]))
                        .foregroundStyle(color)
                        .symbolSize(30)
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geo in
                    let plot = proxy.plotFrame.map { geo[$0] } ?? geo.frame(in: .local)
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onAppear { view.plotWidth = plot.width }
                        .onChange(of: plot.width) { _, w in view.plotWidth = w }
                        // Drag to move through time; all charts follow. Double-click: Go Live.
                        .gesture(DragGesture(minimumDistance: 3)
                            .onChanged { g in
                                if view.dragStart == nil { view.dragStart = view.visibleEnd() }
                                view.setEnd(view.dragStart!.addingTimeInterval(-g.translation.width / max(plot.width, 1) * view.span))
                            }
                            .onEnded { _ in view.dragStart = nil })
                        .onTapGesture(count: 2) { view.goLive() }
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let location):
                                let origin = proxy.plotFrame.map { geo[$0].origin } ?? .zero
                                hover.time = proxy.value(atX: location.x - origin.x, as: Double.self).map(axis.date)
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
            // Charts draws marks outside the scale's domain too: a reading just older than the
            // left edge (or after a gap) would draw its line out over the controls beside it.
            .chartPlotStyle { $0.clipped() }
            .chartYAxisLabel(unit)
            // Fixed-width axis labels: otherwise the plot area resizes (and everything in it
            // jumps sideways) whenever a rescale changes the label widths, e.g. "5" -> "12.5".
            .chartYAxis {
                AxisMarks(position: .trailing) { mark in
                    AxisGridLine()
                    AxisValueLabel {
                        if let v = mark.as(Double.self) {
                            Text(Fmt.axis(v))
                                .monospacedDigit()
                                .frame(width: 34, alignment: .leading)
                        }
                    }
                }
            }
            .chartXScale(domain: axis.domain)
            .chartXAxis {
                AxisMarks(values: axis.marks) { mark in
                    AxisGridLine()
                    AxisTick()
                    // Centred on the mark; "now" at the right edge is right-aligned so it fits, and
                    // the leftmost mark left-aligned.
                    let x = mark.as(Double.self) ?? 0
                    AxisValueLabel(anchor: axis.anchor(x)) { Text(axis.label(x)) }
                }
            }
            .frame(minHeight: 110)
        }
    }
}

extension SeriesChart {
    /// The hover readout: this chart's value first, then the other values, mode and totals.
    func readout(_ s: Sample) -> some View {
        let clock = s.t.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
        let mine = s[keyPath: raw]
        return VStack(alignment: .leading, spacing: 2) {
            Text("\(clock)  (\(TimeAxis.label(Date().timeIntervalSince(s.t))))")
                .font(.caption2).foregroundStyle(.secondary)
            Text(Fmt.value(mine, quantity))
                .font(.callout.weight(.semibold).monospacedDigit())
                .foregroundStyle(color)
            Text([Fmt.value(s.v, .volts), Fmt.value(s.i, .amps), Fmt.value(s.p, .watts)].joined(separator: "   "))
                .font(.caption.monospacedDigit())
            Text([s.mode, Fmt.value(s.ah, .ampHours), Fmt.value(s.wh, .wattHours)].joined(separator: "   "))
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
        let _ = Redraws.count("SequenceTab")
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
