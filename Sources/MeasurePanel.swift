// The Measure tool: what was measured in the selected stretch of the charts, the ranges that
// were saved, and the markers. Nothing here changes with the readings, only with the marks.

import AppKit
import SwiftUI

struct MeasurePanel: View {
    let scene: ChartScene
    @ObservedObject var marks: ChartMarks
    /// There are no readings (yet) to measure or mark. Passed in, not looked up: this view is
    /// only redrawn when the marks change, and the first reading isn't one of those.
    let empty: Bool

    var body: some View {
        let _ = Redraws.count("MeasurePanel")
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                selection
                Divider()
                ranges
                Divider()
                markers
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Selection

    @ViewBuilder private var selection: some View {
        Text("Selection").font(.headline)
        if marks.selection == nil {
            Caption("Hold Shift and drag across a chart to measure a stretch of time. Or turn on Measure in the toolbar, and a plain drag selects.")
                .fixedSize(horizontal: false, vertical: true)
            Button("Measure Visible Range") { scene.selectVisible() }
                .disabled(empty)
                .help("Measure everything the charts show now")
        } else if let s = marks.stats {
            MeasurementView(stats: s)
            HStack {
                Button("Zoom to Selection") { scene.zoomToSelection() }
                Button("Save as Range") { marks.saveSelection() }
                    .disabled(marks.notes.ranges.contains { $0.span == marks.selection })
                    .help("Keep this stretch, with a name, in the list below")
                Button("Copy") { ChartCopy.measurement(scene) }
                    .help("Copy these values as text")
            }
            Button("Clear Selection") { marks.select(nil) }
                .help("Esc, with the charts in focus")
        } else {
            Caption("There are no readings in the selected stretch.")
            Button("Clear Selection") { marks.select(nil) }
        }
    }

    // MARK: Saved ranges

    @ViewBuilder private var ranges: some View {
        Text("Ranges").font(.headline)
        if marks.notes.ranges.isEmpty {
            Caption("A selection you save is kept here with its name, and marked along the bottom of the charts.")
                .fixedSize(horizontal: false, vertical: true)
        }
        ForEach(marks.notes.ranges) { range in
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    TextField("Name", text: Binding(get: { range.name }, set: { marks.rename(range: range.id, to: $0) }))
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Name of the range")
                    IconButton("scope", "Select \(range.name) and show it in the charts") { scene.show(range) }
                    IconButton("doc.on.doc", "Copy the measurement of \(range.name)") { ChartCopy.measurement(of: range, scene) }
                    IconButton("trash", "Delete \(range.name)") { marks.removeRange(range.id) }
                }
                if let s = marks.stats(of: range) {
                    Text("\(MeasureText.clock(s.start))   \(Fmt.duration(s.duration))   \(Fmt.energy(wattHours: s.wattHours))")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Text("avg  \(Fmt.value(s.volts.mean, .volts))   \(Fmt.value(s.amps.mean, .amps))   \(Fmt.value(s.watts.mean, .watts))")
                        .font(.caption.monospacedDigit())
                        .textSelection(.enabled)
                } else {
                    Caption("No readings")
                }
            }
        }
    }

    // MARK: Markers

    @ViewBuilder private var markers: some View {
        HStack {
            Text("Markers").font(.headline)
            Spacer()
            Button("Add Marker") { scene.addMarker() }
                .disabled(empty)
                .help(scene.recorded ? "Mark the moment at the right edge of the charts. To mark another moment, click the flag in the toolbar, then a chart."
                                     : "Mark this moment: the right edge of the charts, which is now while they follow the readings. To mark another moment, click the flag in the toolbar, then a chart.")
        }
        if marks.notes.markers.isEmpty {
            Caption("A marker names a moment. Click the flag in the toolbar, then a chart, to put one there. The time between markers is shown here.")
                .fixedSize(horizontal: false, vertical: true)
        }
        let list = marks.notes.markers
        ForEach(Array(list.enumerated()), id: \.element.id) { k, marker in
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    TextField("Name", text: Binding(get: { marker.name }, set: { marks.rename(marker: marker.id, to: $0) }))
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Name of the marker")
                    IconButton("scope", "Show \(marker.name) in the charts") { scene.jump(to: marker.time) }
                    IconButton("trash", "Delete \(marker.name)") { marks.removeMarker(marker.id) }
                }
                let reading = marks.reading(at: marker)
                    .map { "\(Fmt.value($0.v, .volts))   \(Fmt.value($0.i, .amps))   \(Fmt.value($0.p, .watts))" } ?? "no reading"
                Text("\(MeasureText.clock(marker.time))   \(reading)")
                    .font(.caption.monospacedDigit())
                    .textSelection(.enabled)
                if k > 0 {
                    Text("\(Fmt.duration(marker.time - list[k - 1].time)) after \(list[k - 1].name)")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        }
    }
}

/// A measurement: when and how long, then the lowest, average and highest of each quantity
/// and how far apart they are, then charge and energy.
private struct MeasurementView: View {
    let stats: RangeStats

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(MeasureText.clock(stats.start)) – \(MeasureText.clock(stats.end))")
                Spacer()
                Text(Fmt.duration(stats.duration)).fontWeight(.semibold)
            }
            .monospacedDigit()
            Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 4) {
                GridRow {
                    Text("")
                    Text("Min"); Text("Average"); Text("Max"); Text("Peak-to-peak")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                row("Voltage", "V", stats.volts, .volts, ChartQuantity.volts.color)
                row("Current", "A", stats.amps, .amps, ChartQuantity.amps.color)
                row("Power", "W", stats.watts, .watts, ChartQuantity.watts.color)
            }
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                GridRow {
                    Text("Charge")
                    Text(Fmt.value(stats.ampHours, .ampHours))
                }
                GridRow {
                    Text("Energy")
                    Text(Fmt.energy(wattHours: stats.wattHours))
                }
            }
            .monospacedDigit()
            if let note = MeasureText.breaks(stats) {
                Text(note).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
        .textSelection(.enabled)
    }

    private func row(_ title: String, _ unit: String, _ q: QuantityStats, _ quantity: Quantity, _ color: Color) -> some View {
        GridRow {
            Text("\(title) (\(unit))").gridColumnAlignment(.leading)
            Text(Fmt.value(q.min, quantity, unit: false))
            Text(Fmt.value(q.mean, quantity, unit: false)).fontWeight(.semibold).foregroundStyle(color)
            Text(Fmt.value(q.max, quantity, unit: false))
            Text(Fmt.value(q.peakToPeak, quantity, unit: false))
        }
        .monospacedDigit()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title): lowest \(Fmt.value(q.min, quantity)), average \(Fmt.value(q.mean, quantity)), highest \(Fmt.value(q.max, quantity)), peak-to-peak \(Fmt.value(q.peakToPeak, quantity))")
    }
}

/// A small symbol button with a spoken name and a tooltip.
private struct IconButton: View {
    let symbol: String
    let what: String
    let action: () -> Void

    init(_ symbol: String, _ what: String, _ action: @escaping () -> Void) {
        self.symbol = symbol
        self.what = what
        self.action = action
    }

    var body: some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(.borderless)
            .help(what)
            .accessibilityLabel(what)
    }
}

// MARK: - Jump to Time

/// The moment being typed in the Jump to Time sheet.
private final class JumpForm: ObservableObject {
    @Published var date = Date()
}

/// Timeline › Jump to Time…: puts a moment in the middle of the charts.
struct JumpSheet: View {
    let scene: ChartScene
    @StateObject private var form = JumpForm()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let oldest = Date(timeIntervalSince1970: scene.store.first?.time ?? Date().timeIntervalSince1970)
        let newest = scene.recorded ? Date(timeIntervalSince1970: scene.store.last?.time ?? oldest.timeIntervalSince1970) : Date()
        VStack(alignment: .leading, spacing: 14) {
            Text("Jump to Time").font(.headline)
            Text(scene.recorded ? "This recording runs from \(MeasureText.clock(oldest.timeIntervalSince1970)) to \(MeasureText.clock(newest.timeIntervalSince1970))."
                                : "The charts hold readings from \(MeasureText.clock(oldest.timeIntervalSince1970)) until now.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            MomentPicker(date: $form.date, range: oldest...max(newest, oldest))
                .fixedSize()
                .accessibilityLabel("Date and time to show")
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Jump") {
                    scene.jump(to: form.date.timeIntervalSince1970)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 340)
        .onAppear {
            // Start from the middle of what the charts show now.
            let f = scene.frame
            form.date = Date(timeIntervalSince1970: max((f.start + f.end) / 2, oldest.timeIntervalSince1970))
        }
    }
}

/// A date and time with seconds. (SwiftUI's DatePicker stops at minutes on the Mac.)
private struct MomentPicker: NSViewRepresentable {
    @Binding var date: Date
    let range: ClosedRange<Date>

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSDatePicker {
        let picker = NSDatePicker()
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerElements = [.yearMonthDay, .hourMinuteSecond]
        picker.target = context.coordinator
        picker.action = #selector(Coordinator.changed(_:))
        return picker
    }

    func updateNSView(_ picker: NSDatePicker, context: Context) {
        context.coordinator.parent = self
        picker.minDate = range.lowerBound
        picker.maxDate = range.upperBound
        if picker.dateValue != date { picker.dateValue = date }
    }

    final class Coordinator: NSObject {
        var parent: MomentPicker
        init(_ parent: MomentPicker) { self.parent = parent }
        @objc func changed(_ sender: NSDatePicker) { parent.date = sender.dateValue }
    }
}
