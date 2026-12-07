// The menu bar item and its panel.

import Charts
import SwiftUI

struct MenuLabel: View {
    @ObservedObject var m: PSUModel
    @ObservedObject var s: AppSettings
    /// The menu bar shows live values, whatever the windows are doing.
    @ObservedObject var live: LiveReadings
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let _ = Redraws.count("MenuLabel")
        // Menu bar items are drawn monochrome, so the warning is a glyph, not a colour. A plain
        // Image or a plain Text only: a Text with an embedded Image draws nothing there.
        // Current limiting is expected while charging (the CC phase), so it isn't a warning then.
        let warn = (m.outputOn && !m.cv && !m.chargeActive) || m.lastTrip != nil
        Group {
            if let text = labelText {
                Image(nsImage: Self.image((warn ? "⚠︎ " : "") + text))
            } else if warn {
                Image(systemName: "exclamationmark.triangle.fill")
            } else {
                Image(systemName: m.outputOn ? "bolt.fill" : (m.connected ? "bolt" : "bolt.slash"))
            }
        }
        .onAppear { Shared.openWindow = openWindow }
    }

    private var labelText: String? {
        if m.chargeActive {
            let phase: String
            switch m.chargePhase {
            case .precharge: phase = "Pre-charge"
            case .cc: phase = "CC"
            case .cv: phase = "CV"
            case .float: phase = "Float"
            default: phase = ""
            }
            return "\(phase) \(Self.number(live.now.ah * 1000, width: 5, decimals: 0)) mAh"
        }
        if m.seqRunning, let i = m.seqIndex { return "Step \(i + 1)/\(m.steps.count)" }
        guard m.outputOn else { return nil }
        switch s.menuLabel {
        case .voltsAmps: return "\(Self.number(live.now.vout, width: 5, decimals: 2)) V  \(Self.number(live.now.iout, width: 5, decimals: 3)) A"
        case .watts: return "\(Self.number(live.now.power, width: 6, decimals: 2)) W"
        case .volts: return "\(Self.number(live.now.vout, width: 5, decimals: 2)) V"
        case .icon: return nil
        }
    }

    /// A number padded to `width` characters with figure spaces, which are as wide as a digit,
    /// so 9.50 takes as much room as 12.00.
    private static func number(_ x: Double, width: Int, decimals: Int) -> String {
        String(format: "%*.*f", width, decimals, x).replacingOccurrences(of: " ", with: "\u{2007}")
    }

    /// The menu bar draws a label's Text in its own font and ignores .monospacedDigit(), so the
    /// item shifted as the digits changed. The text is drawn into a template image instead,
    /// with fixed-width digits, so a value of the same length always has the same width.
    private static func image(_ text: String) -> NSImage {
        // The label is asked for on every reading; the picture only changes when the text does.
        if let last = lastImage, last.text == text { return last.image }
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.black])
        let size = string.size()
        let height = NSStatusBar.system.thickness
        let image = NSImage(size: NSSize(width: ceil(size.width), height: height), flipped: false) { _ in
            string.draw(at: NSPoint(x: 0, y: ((height - size.height) / 2).rounded()))
            return true
        }
        image.isTemplate = true  // tinted by the menu bar for light, dark and highlighted
        image.accessibilityDescription = text
        lastImage = (text, image)
        return image
    }

    private static var lastImage: (text: String, image: NSImage)?  // main thread only
}

struct MenuPanel: View {
    @ObservedObject var m: PSUModel
    @ObservedObject var updater: Updater
    /// Live readings for the panel: they stop when it closes, so a closed panel costs nothing.
    @StateObject private var readings = WindowReadings(Shared.model.live)
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let _ = Redraws.count("MenuPanel")
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Circle().fill(m.connected ? Color.green : Color.secondary).frame(width: 8, height: 8)
                Text(m.idn ?? "Not connected").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if m.outputOn { ModeBadge(m: m) }
            }

            HStack(alignment: .firstTextBaseline) {
                Text(String(format: "%05.2f V", readings.now.vout))
                Spacer()
                Text(String(format: "%5.3f A", readings.now.iout))
            }
            .font(.system(size: 24, weight: .medium, design: .monospaced))
            .foregroundStyle(Brand.ink)

            PanelSparklines(store: m.store, ticks: readings.ticks)

            HStack {
                Text(Fmt.value(readings.now.power, .watts))
                Spacer()
                Text("set \(Fmt.value(m.vset, .volts)) / \(Fmt.value(m.iset, .amps))")
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)

            activityCard

            OutputButton(m: m)
            if let trip = m.lastTrip {
                Label(trip, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.red)
            }
            if let msg = m.message {
                Text(msg).font(.caption).foregroundStyle(.orange)
            }

            Divider()
            controls.disabled(!m.connected || m.chargeActive)

            Divider()
            HStack(spacing: 4) {
                Text("Version \(updater.currentVersion)").foregroundStyle(.secondary)
                Text("·").foregroundStyle(.secondary)
                if let r = updater.available {
                    Button("Update to \(r.version)…") { updater.offerAvailable() }.buttonStyle(.link)
                } else {
                    Button("Check for Updates…") { updater.check(userInitiated: true) }.buttonStyle(.link)
                }
            }
            .font(.caption)
            HStack {
                Button("Open KA3005P") {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                SettingsLink { Text("Settings…") }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 320)
        .background(WindowReader { [weak readings] in readings?.attach($0) })
        .tint(Brand.accent)
    }

    /// The charge or sequence in progress, with a Stop button.
    @ViewBuilder private var activityCard: some View {
        if m.chargeActive {
            card(title: "Charging · \(m.chargePhase.rawValue)",
                 detail: String(format: "%@ · %.0f mAh · %.3f A", hms(m.chargeStarted.map { Date().timeIntervalSince($0) } ?? 0),
                                readings.now.ah * 1000, readings.now.iout)) { m.stopCharge() }
        } else if m.seqRunning, let i = m.seqIndex {
            card(title: "Sequence · step \(i + 1) of \(m.steps.count)",
                 detail: m.seqRemaining.map { String(format: "%.0f s left in this step", $0) } ?? "") {
                m.stopSequence(turnOff: true)
            }
        }
    }

    private func card(title: String, detail: String, stop: @escaping () -> Void) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                Text(detail).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Stop", action: stop)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Brand.accent.opacity(0.12)))
    }

    /// Setpoints (applied on Return), quick buttons and memories.
    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Set").foregroundStyle(.secondary)
                NumberField(value: Binding(get: { m.vset }, set: { m.apply(volts: $0) }), digits: 2, width: 64,
                            commitOnBlur: false, label: "Voltage setpoint")
                Text("V").foregroundStyle(.secondary)
                NumberField(value: Binding(get: { m.iset }, set: { m.apply(amps: $0) }), digits: 3, width: 64,
                            commitOnBlur: false, label: "Current setpoint")
                Text("A").foregroundStyle(.secondary)
                Spacer()
            }
            .help("Type a value and press Return")
            HStack(spacing: 3) {
                ForEach(PSUModel.quickVolts, id: \.self) { v in
                    Button(String(format: "%g V", v)) { m.apply(volts: v) }
                        .disabled(v > m.limits.maxVolts)
                }
            }
            HStack(spacing: 3) {
                ForEach(PSUModel.quickAmps, id: \.self) { a in
                    Button(a < 0.5 ? String(format: "%.0f mA", a * 1000) : String(format: "%g A", a)) { m.apply(amps: a) }
                        .disabled(a > m.limits.maxAmps)
                }
            }
            HStack(spacing: 3) {
                ForEach(1...5, id: \.self) { n in
                    Button("M\(n)") { m.recall(n) }
                        .disabled(m.outputOn)
                        .help(m.outputOn ? "Turn the output off to recall" : "Recall M\(n)")
                }
                Spacer()
            }
        }
        .controlSize(.small)
    }
}

/// The last minute of voltage and current, redrawn with every reading while the panel is open.
struct PanelSparklines: View {
    let store: SampleStore
    @ObservedObject var ticks: ReadingTicks

    var body: some View {
        let recent = store.points(from: Date().timeIntervalSince1970 - 60, to: nil, slot: 0.5)
        VStack(spacing: 4) {
            Sparkline(data: recent, value: \.v, color: Brand.accent)
            Sparkline(data: recent, value: \.i, color: Brand.current)
        }
        .frame(height: 64)
        .help("Last minute: voltage (blue) and current (red)")
    }
}

/// A bare line chart, no axes, for the menu bar panel.
struct Sparkline: View {
    let data: [ChartPoint]
    let value: KeyPath<ChartPoint, Double>
    let color: Color

    var body: some View {
        Chart(data, id: \.t) { s in
            LineMark(x: .value("Time", s.t), y: .value("Value", s[keyPath: value]))
                .foregroundStyle(color)
                .lineStyle(StrokeStyle(lineWidth: 1.5))
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .accessibilityHidden(true)
        .background(RoundedRectangle(cornerRadius: 4).fill(Brand.card))
    }
}
