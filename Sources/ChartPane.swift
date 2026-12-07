// The Chart tab: the range controls, the three charts and what floats over them.

import SwiftUI

enum ChartPane {
    /// The coordinate space of the chart stack, in which the plots report where they are.
    static let space = "charts"
}

struct ChartTab: View {
    @ObservedObject var m: PSUModel
    @ObservedObject var ui: UIState  // holds the chosen range, which the tour watches
    /// Not observed here: the canvases follow its frames, the controls its view state.
    let scene: ChartScene
    @ObservedObject var prefs: ChartPrefs

    var body: some View {
        let _ = Redraws.count("ChartTab")
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                RangePicker(scene: scene, view: scene.view, ui: ui)
                Toggle("Power", isOn: $prefs.showPower)
                Spacer()
                Button("Clear…") { prefs.confirmClear = true }
                    .disabled(!m.hasReadings)
                    .help("Remove all readings from the charts")
            }
            .confirmationDialog("Clear the chart history?", isPresented: $prefs.confirmClear) {
                Button("Clear History", role: .destructive) { m.clearHistory() }
            } message: {
                Text(m.demo ? "The simulated readings are removed from the charts."
                            : "All readings are removed from the charts and from the history saved on this Mac. This can't be undone. Log files aren't affected.")
            }
            VStack(alignment: .leading, spacing: 10) {
                ForEach(ChartQuantity.allCases.filter { $0 != .watts || prefs.showPower }) { q in
                    VStack(alignment: .leading, spacing: 2) {
                        ChartHeader(scene: scene, quantity: q)
                        PlotCanvas(scene: scene, quantity: q)
                    }
                }
            }
            .coordinateSpace(name: ChartPane.space)
            // Over the plots, under the buttons that float on them.
            .overlay(ChartInteraction(scene: scene).accessibilityHidden(true))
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
            .overlay(alignment: .topTrailing) { GoLiveButton(scene: scene, view: scene.view) }
        }
        .onAppear {
            // The charts open following live data at the last preset. (Fit is a one-off look at
            // everything, not a setting to come back to.)
            scene.setSpan(ui.chartWindow.seconds ?? 300)
        }
        .sheet(item: $prefs.editingScale) { q in
            ScaleSheet(quantity: q, prefs: prefs, shown: scene.frame.axes[q.rawValue])
        }
    }
}

/// The range presets. A preset sets the zoom; Fit shows everything so far. None is selected
/// after a pinch or ⌘-scroll to another width.
private struct RangePicker: View {
    let scene: ChartScene
    @ObservedObject var view: ChartViewState
    @ObservedObject var ui: UIState

    var body: some View {
        Picker("Range", selection: Binding<ChartWindow?>(
            get: { ChartWindow.allCases.first { $0.seconds == view.span } },
            set: { w in
                guard let w else { return }
                ui.chartWindow = w
                if let s = w.seconds { scene.setSpan(s) } else { scene.fit() }
            })) {
            ForEach(ChartWindow.allCases) { Text($0.label).tag(Optional($0)) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: 340)
    }
}

/// Floats over the charts while they aren't following live data.
private struct GoLiveButton: View {
    let scene: ChartScene
    @ObservedObject var view: ChartViewState

    var body: some View {
        if !view.live {
            Button { scene.goLive() } label: { Label("Go Live", systemImage: "forward.end.fill") }
                .buttonStyle(.borderedProminent)
                .help("Follow the newest readings again (End, or double-click a chart)")
                .padding(.trailing, ChartScene.labelColumn + 4)
        }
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
