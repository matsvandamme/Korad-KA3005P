// One plot, built from Core Animation layers: shape layers for the grid, the trace and the
// event lines, text layers for the labels. Nothing is painted into a bitmap by the app, so a
// new reading costs one new path, and a plot takes no picture-sized memory. (Painting the
// same thing in a SwiftUI Canvas or an NSView's draw(_:) meant repainting and uploading the
// whole plot with every reading.)

import Accessibility
import AppKit
import Combine
import SwiftUI

struct PlotSurface: NSViewRepresentable {
    let scene: ChartScene
    let quantity: ChartQuantity
    let strong: Bool

    func makeNSView(context: Context) -> PlotView { PlotView() }

    func updateNSView(_ view: PlotView, context: Context) {
        view.quantity = quantity
        view.strong = strong
        view.follow(scene)
    }
}

final class PlotView: NSView, AXChart {
    var quantity = ChartQuantity.volts
    /// Increase Contrast: a thicker trace and a stronger grid.
    var strong = false
    private(set) var data = ChartFrame() { didSet { update() } }
    private var watch: AnyCancellable?
    private weak var followed: ChartScene?

    /// Draws each frame the scene works out, without any SwiftUI view being redrawn for it.
    func follow(_ scene: ChartScene) {
        guard followed !== scene else { return update() }
        followed = scene
        watch = scene.$frame.sink { [weak self] in self?.data = $0 }
    }

    private let gridLayer = CAShapeLayer()   // horizontal lines
    private let timeLayer = CAShapeLayer()   // vertical dashed lines
    private let clipLayer = CALayer()        // the plot area: what's inside is clipped to it
    private let traceLayer = CAShapeLayer()
    private let dotLayer = CAShapeLayer()    // readings that stand alone between two breaks
    private let limitLayer = CAShapeLayer()  // shading where the supply was limiting the current
    private let eventLayer = CAShapeLayer()
    private let cutOffLayer = CAShapeLayer()
    private var symbolLayers: [CALayer] = []
    private var textLayers: [CATextLayer] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        for shape in [gridLayer, timeLayer, traceLayer, dotLayer, eventLayer, cutOffLayer] {
            shape.fillColor = nil
            shape.lineWidth = 1
        }
        timeLayer.lineDashPattern = [3, 3]
        traceLayer.lineJoin = .round
        clipLayer.masksToBounds = true
        layer?.addSublayer(gridLayer)
        layer?.addSublayer(timeLayer)
        layer?.addSublayer(clipLayer)
        for inside in [limitLayer, eventLayer, cutOffLayer, traceLayer, dotLayer] { clipLayer.addSublayer(inside) }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // Top-left origin, like the SwiftUI layout around it.
    override var isFlipped: Bool { true }
    // Input goes to the transparent view over the whole chart stack (ChartInteraction).
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        update()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        Self.symbols.removeAll()
        update()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        update()
    }

    // MARK: Building the picture

    private static let labelFont = NSFont.monospacedDigitSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .regular)
    private static var labelSizes: [String: CGSize] = [:]

    private enum Anchor { case leading, top, topLeading, topTrailing }

    private struct Label {
        let text: String
        let frame: CGRect
    }

    private func label(_ string: String, at p: CGPoint, _ anchor: Anchor) -> Label {
        let size: CGSize
        if let known = Self.labelSizes[string] {
            size = known
        } else {
            let measured = NSAttributedString(string: string, attributes: [.font: Self.labelFont]).size()
            size = CGSize(width: ceil(measured.width) + 1, height: ceil(measured.height))
            if Self.labelSizes.count > 2000 { Self.labelSizes.removeAll() }  // clock labels keep coming while panning
            Self.labelSizes[string] = size
        }
        let origin: CGPoint
        switch anchor {
        case .leading: origin = CGPoint(x: p.x, y: p.y - size.height / 2)
        case .top: origin = CGPoint(x: p.x - size.width / 2, y: p.y)
        case .topLeading: origin = p
        case .topTrailing: origin = CGPoint(x: p.x - size.width, y: p.y)
        }
        return Label(text: string, frame: CGRect(origin: CGPoint(x: origin.x.rounded(), y: origin.y.rounded()), size: size))
    }

    private func update() {
        guard bounds.width > 1, bounds.height > 1 else { return }
        // Changes show at once: without this, Core Animation would glide every line to its
        // new place over a quarter of a second.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let l = PlotLayout(size: bounds.size, frame: data, quantity: quantity)
        let plot = l.plot
        var labels: [Label] = []
        var colors = (grid: CGColor.clear, text: CGColor.clear, trace: CGColor.clear, event: CGColor.clear, cutOff: CGColor.clear, limit: CGColor.clear)
        // Colours that differ between light and dark are looked up under this view's appearance.
        effectiveAppearance.performAsCurrentDrawingAppearance {
            colors.grid = NSColor.labelColor.withAlphaComponent(strong ? 0.4 : 0.14).cgColor
            colors.text = NSColor.secondaryLabelColor.cgColor
            colors.trace = NSColor(quantity.color).cgColor
            colors.event = NSColor.labelColor.withAlphaComponent(0.28).cgColor
            colors.cutOff = NSColor.labelColor.withAlphaComponent(0.55).cgColor
            colors.limit = NSColor(ChartQuantity.amps.color).withAlphaComponent(strong ? 0.28 : 0.13).cgColor
        }

        // Horizontal grid lines with the scale's values to their right.
        let horizontal = CGMutablePath()
        for tick in l.axis.ticks {
            let y = l.y(tick).rounded() + 0.5
            horizontal.move(to: CGPoint(x: plot.minX, y: y))
            horizontal.addLine(to: CGPoint(x: plot.maxX, y: y))
            labels.append(label(Fmt.axis(tick), at: CGPoint(x: plot.maxX + 6, y: y), .leading))
        }
        gridLayer.path = horizontal
        gridLayer.strokeColor = colors.grid
        // The unit, in the corner under the scale.
        labels.append(label(quantity.quantity.unit, at: CGPoint(x: plot.maxX + 6, y: plot.maxY + 3), .topLeading))

        // Vertical grid lines with the time under them. The first and last labels are tucked
        // inwards so they stay inside the plot.
        let vertical = CGMutablePath()
        for mark in data.marks {
            let x = l.x(mark).rounded() + 0.5
            guard x >= plot.minX - 1, x <= plot.maxX + 1 else { continue }
            vertical.move(to: CGPoint(x: x, y: plot.minY))
            vertical.addLine(to: CGPoint(x: x, y: plot.maxY + 4))
            let text = data.time.label(mark)
            if x > plot.maxX - 24 {
                labels.append(label(text, at: CGPoint(x: x - 3, y: plot.maxY + 4), .topTrailing))
            } else if x < plot.minX + 24 {
                labels.append(label(text, at: CGPoint(x: x + 3, y: plot.maxY + 4), .topLeading))
            } else {
                labels.append(label(text, at: CGPoint(x: x, y: plot.maxY + 4), .top))
            }
        }
        timeLayer.path = vertical
        timeLayer.strokeColor = colors.grid

        // The trace, clipped to the plot (with a little room for a line on its top or bottom
        // edge). A break in the readings is a break in the line. Inside the clip layer,
        // positions are relative to its corner.
        let clip = plot.insetBy(dx: 0, dy: -3)
        clipLayer.frame = clip
        let trace = CGMutablePath(), dots = CGMutablePath()
        var previous: CGPoint?
        var run = 0
        func dot(_ p: CGPoint) { dots.addEllipse(in: CGRect(x: p.x - 1.5, y: p.y - 1.5, width: 3, height: 3)) }
        for p in data.points {
            let point = CGPoint(x: l.x(p.t.timeIntervalSince1970) - clip.minX, y: l.y(quantity.value(p)) - clip.minY)
            if p.gapBefore || previous == nil {
                if run == 1, let previous { dot(previous) }
                trace.move(to: point)
                run = 1
            } else {
                trace.addLine(to: point)
                run += 1
            }
            previous = point
        }
        if run == 1, let previous { dot(previous) }
        traceLayer.path = trace
        traceLayer.strokeColor = colors.trace
        traceLayer.lineWidth = strong ? 2.5 : 1.5
        dotLayer.path = dots
        dotLayer.fillColor = colors.trace

        // Where the supply was limiting the current (CC): a light band in the current's colour,
        // on every chart. (The hover readout says CC in words.)
        let bands = CGMutablePath()
        for stretch in data.limited {
            let x0 = l.x(stretch.lowerBound) - clip.minX, x1 = l.x(stretch.upperBound) - clip.minX
            bands.addRect(CGRect(x: x0, y: 0, width: max(x1 - x0, 1), height: clip.height))
        }
        limitLayer.path = bands
        limitLayer.fillColor = colors.limit
        limitLayer.strokeColor = nil

        updateEvents(l, clip: clip, colors.event, colors.cutOff)
        updateLabels(labels, color: colors.text)
    }

    /// Output on and off, and cut-offs: a hairline on every chart, with a symbol at its top on
    /// the voltage chart. Symbols, not colours, tell them apart. Marks closer together than a
    /// symbol's width are thinned out.
    private func updateEvents(_ l: PlotLayout, clip: CGRect, _ color: CGColor, _ cutOffColor: CGColor) {
        let lines = CGMutablePath(), cutOffs = CGMutablePath()
        var lastX = -CGFloat.infinity
        var used = 0
        for event in data.events {
            if event.kind == .currentLimit || event.kind == .voltageHeld { continue }  // shown as bands
            let x = l.x(event.time).rounded() + 0.5 - clip.minX
            guard x - lastX >= 12 else { continue }
            lastX = x
            let path = event.kind == .cutOff ? cutOffs : lines
            path.move(to: CGPoint(x: x, y: 0))
            path.addLine(to: CGPoint(x: x, y: clip.height))
            guard quantity == .volts, let symbol = Self.symbol(event.kind, in: self) else { continue }
            if used == symbolLayers.count {
                let layer = CALayer()
                layer.contentsGravity = .resizeAspect
                clipLayer.addSublayer(layer)
                symbolLayers.append(layer)
            }
            let layer = symbolLayers[used]
            used += 1
            layer.contents = symbol.contents
            layer.contentsScale = window?.backingScaleFactor ?? 2
            layer.frame = CGRect(x: x + 3, y: 4, width: symbol.size.width, height: symbol.size.height)
            layer.isHidden = false
        }
        for layer in symbolLayers[used...] { layer.isHidden = true }
        eventLayer.path = lines
        eventLayer.strokeColor = color
        cutOffLayer.path = cutOffs
        cutOffLayer.strokeColor = cutOffColor
    }

    private func updateLabels(_ labels: [Label], color: CGColor) {
        let scale = window?.backingScaleFactor ?? 2
        while textLayers.count < labels.count {
            let text = CATextLayer()
            text.font = Self.labelFont
            text.fontSize = Self.labelFont.pointSize
            text.alignmentMode = .left
            layer?.addSublayer(text)
            textLayers.append(text)
        }
        for (k, text) in textLayers.enumerated() {
            guard k < labels.count else {
                text.isHidden = true
                continue
            }
            // While following live data the labels stay as they are: nothing to redo.
            if text.string as? String != labels[k].text { text.string = labels[k].text }
            if text.frame != labels[k].frame { text.frame = labels[k].frame }
            text.foregroundColor = color
            text.contentsScale = scale
            text.isHidden = false
        }
    }

    // MARK: VoiceOver

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .image }
    override func accessibilityLabel() -> String? { "\(quantity.title) chart" }

    override func accessibilityValue() -> Any? {
        guard !data.points.isEmpty else { return "No readings" }
        let values = data.points.map(quantity.value)
        let q = quantity.quantity
        let f = DateComponentsFormatter()
        f.unitsStyle = .full
        f.allowedUnits = [.hour, .minute, .second]
        f.maximumUnitCount = 2
        let span = f.string(from: (data.end - data.start).rounded()) ?? "\(Int(data.end - data.start)) seconds"
        let range = "From \(Fmt.value(values.min() ?? 0, q)) to \(Fmt.value(values.max() ?? 0, q)) over \(span)."
        guard let latest = data.latest else { return range }
        return "\(data.live ? "Now" : "At the right edge") \(Fmt.value(quantity.value(latest), q)). \(range)"
    }

    /// The chart as VoiceOver's audio graph hears it.
    var accessibilityChartDescriptor: AXChartDescriptor? {
        get {
            let axis = data.axes[quantity.rawValue], q = quantity
            let x = AXNumericDataAxisDescriptor(title: "Seconds before the right edge", range: 0...max(data.end - data.start, 1), gridlinePositions: []) {
                "\(Int($0.rounded())) seconds"
            }
            let y = AXNumericDataAxisDescriptor(title: "\(q.title) in \(q.quantity.unit)", range: axis.lower...max(axis.upper, axis.lower + 1e-9),
                                                gridlinePositions: axis.ticks) { Fmt.value($0, q.quantity) }
            // Thinned to at most 200 points: plenty for an audio graph.
            let step = max(data.points.count / 200, 1)
            let points = stride(from: 0, to: data.points.count, by: step).map { k in
                AXDataPoint(x: max(data.end - data.points[k].t.timeIntervalSince1970, 0), y: q.value(data.points[k]))
            }
            let series = AXDataSeriesDescriptor(name: q.title, isContinuous: true, dataPoints: points)
            return AXChartDescriptor(title: "\(q.title) over time", summary: nil, xAxis: x, yAxis: y, additionalAxes: [], series: [series])
        }
        set {}
    }

    // MARK: Event symbols

    private static var symbols: [String: (contents: Any, size: CGSize)] = [:]

    private static func symbol(_ kind: TimelineEvent.Kind, in view: NSView) -> (contents: Any, size: CGSize)? {
        let name: String
        switch kind {
        case .outputOn: name = "power"
        case .outputOff: name = "poweroff"
        case .cutOff: name = "exclamationmark.triangle.fill"
        case .currentLimit, .voltageHeld: return nil
        }
        if let cached = symbols[name] { return cached }
        var result: (contents: Any, size: CGSize)?
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            let color = NSColor.labelColor.withAlphaComponent(0.75)
            let config = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold).applying(NSImage.SymbolConfiguration(paletteColors: [color]))
            guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return }
            let scale = view.window?.backingScaleFactor ?? 2
            result = (image.layerContents(forContentsScale: scale), image.size)
        }
        if let result { symbols[name] = result }
        return result
    }
}
