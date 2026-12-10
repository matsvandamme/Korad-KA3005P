// The SwiftUI side of the charts: where things are in a plot, each chart's title, the
// pointer's crosshair and readout, and the menu bar panel's sparklines. The plots themselves
// are Core Animation layers (ChartPlotView.swift).

import Combine
import SwiftUI

/// Where things are inside a plot's canvas.
struct PlotLayout {
    let plot: CGRect
    let frame: ChartFrame
    let axis: YAxis

    init(size: CGSize, frame: ChartFrame, quantity: ChartQuantity) {
        // A few points clear at the top, so a trace on the highest grid line isn't cut in half.
        plot = CGRect(x: 0, y: 5, width: max(size.width - ChartScene.labelColumn, 1), height: max(size.height - ChartScene.timeRow - 5, 1))
        self.frame = frame
        axis = frame.axes[quantity.rawValue]
    }

    func x(_ time: Double) -> CGFloat {
        plot.minX + CGFloat((time - frame.start) / max(frame.end - frame.start, 1e-9)) * plot.width
    }

    func y(_ value: Double) -> CGFloat {
        plot.maxY - CGFloat((value - axis.lower) / max(axis.upper - axis.lower, 1e-12)) * plot.height
    }
}

/// The title of a chart and the reading at the right edge of the view.
struct ChartHeader: View {
    let scene: ChartScene
    let quantity: ChartQuantity

    private static let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .regular)

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(quantity.title).font(.caption.weight(.semibold))
            // A live label: it follows the frames without this view being redrawn.
            LiveLabel(text: scene.$frame.map { [quantity] frame in
                          frame.points.isEmpty ? "" : frame.latest.map { Fmt.value(quantity.value($0), quantity.quantity) } ?? ""
                      }.removeDuplicates().eraseToAnyPublisher(),
                      widest: "000.000 W", font: Self.font, color: .secondaryLabelColor)
        }
        .accessibilityHidden(true)  // the plot below speaks for the whole chart
    }
}

/// One chart's plot with the pointer's crosshair over it.
struct PlotCanvas: View {
    let scene: ChartScene
    let quantity: ChartQuantity
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let _ = Redraws.count("PlotCanvas")
        PlotSurface(scene: scene, quantity: quantity, strong: contrast == .increased)
            .background(GeometryReader { g in
                // Where this plot is, for the pointer (see ChartScene.plots).
                Color.clear
                    .onAppear { place(g) }
                    .onChange(of: g.frame(in: .named(ChartPane.space))) { _, _ in place(g) }
            })
            .overlay { CursorLayer(scene: scene, hover: scene.hover, quantity: quantity) }
            .frame(minHeight: 110)
    }

    private func place(_ g: GeometryProxy) {
        let f = g.frame(in: .named(ChartPane.space))
        scene.plots[quantity.rawValue] = CGRect(x: f.minX, y: f.minY, width: f.width - ChartScene.labelColumn, height: f.height)
        scene.plotWidth = max(f.width - ChartScene.labelColumn, 1)
    }
}

/// The crosshair: a line at the pointer's moment on every chart with a dot on each trace, and
/// on the chart under the pointer a readout of the reading nearest that moment. Nothing is
/// here, and nothing is redrawn, while the pointer is elsewhere.
struct CursorLayer: View {
    let scene: ChartScene
    @ObservedObject var hover: ChartHover
    let quantity: ChartQuantity

    var body: some View {
        if hover.time != nil {
            CursorMarks(scene: scene, hover: hover, quantity: quantity)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

private struct CursorMarks: View {
    /// Followed while the pointer is over the charts: the marks move with the picture.
    @ObservedObject var scene: ChartScene
    @ObservedObject var hover: ChartHover
    let quantity: ChartQuantity

    private static let cardWidth: CGFloat = 236

    var body: some View {
        GeometryReader { geo in
            let l = PlotLayout(size: geo.size, frame: scene.frame, quantity: quantity)
            if let sample = hovered(l.frame) {
                let x = l.x(sample.time)
                let y = l.y(quantity.value(sample)).clamped(to: l.plot.minY...l.plot.maxY)
                Path { p in
                    p.move(to: CGPoint(x: x, y: l.plot.minY))
                    p.addLine(to: CGPoint(x: x, y: l.plot.maxY))
                }
                .stroke(Color.secondary, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                Circle().fill(quantity.color).frame(width: 7, height: 7).position(x: x, y: y)
                if hover.chart == quantity {
                    // Beside the line, on whichever side has room; under the measurement of a
                    // selection, if one is in view.
                    let left = x + 12 + Self.cardWidth <= l.plot.maxX ? x + 12 : max(x - 12 - Self.cardWidth, l.plot.minX)
                    let measured = scene.marks.selection.map { $0.upperBound >= l.frame.start && $0.lowerBound <= l.frame.end } ?? false
                    Readout(sample: sample, quantity: quantity, recorded: scene.recorded)
                        .frame(width: Self.cardWidth, alignment: .leading)
                        .offset(x: left, y: l.plot.minY + 4 + (measured ? PlotView.badgeHeight : 0))
                }
            }
        }
    }

    /// The reading nearest the pointer's moment; none while the pointer is over a stretch
    /// without readings.
    private func hovered(_ frame: ChartFrame) -> Sample? {
        guard let t = hover.time, let s = scene.store.nearest(to: t) else { return nil }
        let slot = SampleStore.slotWidth(forSpan: frame.end - frame.start)
        guard abs(s.time - t) <= max(2 * slot, SampleStore.gapSeconds), s.time >= frame.start - slot, s.time <= frame.end + slot else { return nil }
        return s
    }
}

/// The hover readout: this chart's value first, then the other values, mode and totals.
struct Readout: View {
    let sample: Sample
    let quantity: ChartQuantity
    /// In a recording, how long ago a reading was says nothing: the day it was does.
    var recorded = false
    @ObservedObject private var look = Look.shared

    var body: some View {
        let clock = sample.t.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
        VStack(alignment: .leading, spacing: 2) {
            Text(recorded ? MeasureText.clock(sample.time) : "\(clock)  (\(TimeAxis.ago(Date().timeIntervalSince1970 - sample.time)))")
                .font(.caption2).foregroundStyle(.secondary)
            Text(Fmt.value(quantity.value(sample), quantity.quantity))
                .font(.callout.weight(.semibold).monospacedDigit())
                .foregroundStyle(quantity.color)
            Text([Fmt.value(sample.v, .volts), Fmt.value(sample.i, .amps), Fmt.value(sample.p, .watts)].joined(separator: "   "))
                .font(.caption.monospacedDigit())
            Text([sample.mode, Fmt.value(sample.ah, .ampHours), Fmt.value(sample.wh, .wattHours)].joined(separator: "   "))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(look.glass ? 10 : 8)
        .glass(look.glass, in: RoundedRectangle(cornerRadius: 12)) {
            $0.background(RoundedRectangle(cornerRadius: 6).fill(Brand.card))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15)))
                .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
        }
    }
}

/// A bare line, no axes, for the menu bar panel.
struct Sparkline: View {
    let data: [ChartPoint]
    let value: (ChartPoint) -> Double
    let color: Color

    var body: some View {
        Canvas { context, size in
            guard let first = data.first, let last = data.last else { return }
            let t0 = first.t.timeIntervalSince1970, t1 = max(last.t.timeIntervalSince1970, t0 + 1)
            let values = data.map(value)
            let lo = min(values.min() ?? 0, 0), hi = max(values.max() ?? 0, lo + 1e-6)
            var path = Path()
            for (k, p) in data.enumerated() {
                let point = CGPoint(x: CGFloat((p.t.timeIntervalSince1970 - t0) / (t1 - t0)) * size.width,
                                    y: size.height - 2 - CGFloat((values[k] - lo) / (hi - lo)) * (size.height - 4))
                if k == 0 || p.gapBefore { path.move(to: point) } else { path.addLine(to: point) }
            }
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
        }
        .accessibilityHidden(true)
        .background(RoundedRectangle(cornerRadius: 4).fill(Brand.card))
    }
}
