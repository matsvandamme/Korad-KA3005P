// The chart pane, always in view: the three charts, what floats over them and the status
// line under them. Its controls are in the toolbar, the View and File menus and the charts'
// context menu.

import SwiftUI

extension ChartPane {
    /// The coordinate space of the chart stack, in which the plots report where they are.
    static let space = "charts"
}

struct ChartPane: View {
    @ObservedObject var m: PSUModel
    /// Not observed here: the plots follow its frames, the toolbar its view state.
    let scene: ChartScene
    @ObservedObject var prefs: ChartPrefs

    var body: some View {
        let _ = Redraws.count("ChartPane")
        VStack(spacing: 0) {
            ChartStack(scene: scene, prefs: prefs)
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
            .padding(12)
            .tourSpot(.charts)
            StatusLine(m: m)
        }
        .onAppear {
            // The charts open following live data at the last preset. (Fit is a one-off look at
            // everything, not a setting to come back to.)
            scene.setSpan(Shared.ui.chartWindow.seconds ?? 300)
        }
        .confirmationDialog("Clear the chart history?", isPresented: $prefs.confirmClear) {
            Button("Clear History", role: .destructive) { m.clearHistory() }
        } message: {
            Text(m.demo ? "The simulated readings are removed from the charts."
                        : "All readings are removed from the charts and from the history saved on this Mac. This can't be undone. Log files aren't affected.")
        }
        // A log or a recording dropped on the charts opens in its own window.
        .dropDestination(for: URL.self) { urls, _ in Recordings.open(dropped: urls) }
    }
}

/// The charts themselves, one under the other, with the view that takes the pointer and the
/// keyboard over them: the same in the main window and in a recording's.
struct ChartStack: View {
    let scene: ChartScene
    @ObservedObject var prefs: ChartPrefs

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(ChartQuantity.allCases.filter { $0 != .watts || prefs.showPower }) { q in
                VStack(alignment: .leading, spacing: 2) {
                    ChartHeader(scene: scene, quantity: q)
                    PlotCanvas(scene: scene, quantity: q)
                }
            }
        }
        .coordinateSpace(name: ChartPane.space)
        // Over the plots, under anything that floats on them.
        .overlay(ChartInteraction(scene: scene).accessibilityHidden(true))
        .sheet(item: $prefs.editingScale) { q in
            ScaleSheet(quantity: q, prefs: prefs, shown: scene.frame.axes[q.rawValue])
        }
        .sheet(isPresented: $prefs.askJump) { JumpSheet(scene: scene) }
    }
}

/// The range presets. A preset sets the zoom; Fit shows everything so far. None is selected
/// after a pinch or ⌘-scroll to another width.
struct RangePicker: View {
    let scene: ChartScene
    @ObservedObject var view: ChartViewState
    /// Told which preset was chosen, where it is remembered for the next launch.
    var remember: ((ChartWindow) -> Void)?

    var body: some View {
        Picker("Range", selection: Binding<ChartWindow?>(
            get: { ChartWindow.allCases.first { $0.seconds == view.span } },
            set: { w in
                guard let w else { return }
                remember?(w)
                if let s = w.seconds { scene.setSpan(s) } else { scene.fit() }
            })) {
            // Fit has its own button beside these: it's a one-off look, not a width to stay at.
            ForEach(ChartWindow.allCases.filter { $0 != .all }) { Text($0.label).tag(Optional($0)) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .help("How much time the charts span")
    }
}

/// The two ends of a chart's fixed scale while they are being edited.
private final class ScaleForm: ObservableObject {
    @Published var lower = 0.0
    @Published var upper = 1.0
}

/// Sets a fixed range for one chart's vertical scale.
private struct ScaleSheet: View {
    let quantity: ChartQuantity
    let prefs: ChartPrefs
    /// The scale on screen now: the starting point when no fixed range was set before.
    let shown: YAxis
    @StateObject private var form = ScaleForm()
    @Environment(\.dismiss) private var dismiss

    private var valid: Bool { form.upper > form.lower && form.upper <= quantity.ceiling * 2 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("\(quantity.title) Scale").font(.headline)
            HStack(spacing: 6) {
                Text("From")
                NumberField(value: $form.lower, digits: 3, live: true, label: "Lower end of the \(quantity.title.lowercased()) scale")
                Text("to")
                NumberField(value: $form.upper, digits: 3, live: true, label: "Upper end of the \(quantity.title.lowercased()) scale")
                Text(quantity.quantity.unit).foregroundStyle(.secondary)
            }
            if !valid {
                Text("The upper end has to be above the lower end.").font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Set") {
                    prefs.scales[quantity.rawValue] = YScale(mode: .fixed, fixedLower: form.lower, fixedUpper: form.upper)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!valid)
            }
        }
        .padding(20)
        .frame(width: 340)
        .onAppear {
            let saved = prefs.scale(quantity)
            let useSaved = saved.mode == .fixed || saved.fixedUpper != YScale().fixedUpper
            form.lower = useSaved ? saved.fixedLower : shown.lower
            form.upper = useSaved ? saved.fixedUpper : shown.upper
        }
    }
}
