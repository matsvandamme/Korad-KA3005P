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
    private var marksWatch: AnyCancellable?
    private var lookWatch: AnyCancellable?
    private weak var followed: ChartScene?

    /// Draws each frame the scene works out, without any SwiftUI view being redrawn for it.
    func follow(_ scene: ChartScene) {
        guard followed !== scene else { return update() }
        followed = scene
        scene.plotViews.add(self)
        watch = scene.$frame.sink { [weak self] in self?.data = $0 }
        // The selection and the markers change without a new frame (a drag over a still picture).
        marksWatch = scene.marks.changed.sink { [weak self] in self?.updateMarks() }
        // The Settings switch for the glass look ($preferred tells before the value changes).
        lookWatch = Look.shared.$preferred.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateMarks() }
        }
    }

    private let gridLayer = CAShapeLayer()   // horizontal lines
    private let timeLayer = CAShapeLayer()   // vertical dashed lines
    private let clipLayer = CALayer()        // the plot area: what's inside is clipped to it
    private let traceLayer = CAShapeLayer()
    private let dotLayer = CAShapeLayer()    // readings that stand alone between two breaks
    private let limitLayer = CAShapeLayer()  // shading where the supply was limiting the current
    private let eventLayer = CAShapeLayer()
    private let cutOffLayer = CAShapeLayer()
    private let selectionLayer = CAShapeLayer()      // the stretch being measured
    private let selectionEdgeLayer = CAShapeLayer()
    private let rangeLayer = CAShapeLayer()          // saved ranges: a bar along the bottom
    private let markerLayer = CAShapeLayer()
    private var tagLayers: [CALayer] = []            // the measurement, and the names of markers and ranges
    private var symbolLayers: [CALayer] = []
    private var textLayers: [CATextLayer] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        for shape in [gridLayer, timeLayer, traceLayer, dotLayer, eventLayer, cutOffLayer, selectionEdgeLayer, markerLayer] {
            shape.fillColor = nil
            shape.lineWidth = 1
        }
        timeLayer.lineDashPattern = [3, 3]
        traceLayer.lineJoin = .round
        clipLayer.masksToBounds = true
        layer?.addSublayer(gridLayer)
        layer?.addSublayer(timeLayer)
        layer?.addSublayer(clipLayer)
        for inside in [limitLayer, selectionLayer, eventLayer, cutOffLayer, traceLayer, dotLayer, rangeLayer, markerLayer, selectionEdgeLayer] {
            clipLayer.addSublayer(inside)
        }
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
    private static let lineHeight = ceil(NSAttributedString(string: "0", attributes: [.font: labelFont]).size().height)
    /// How much of a plot's top the measurement of a selection covers.
    static var badgeHeight: CGFloat { 2 * lineHeight + 12 }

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
        var labelsEnd = -CGFloat.infinity
        for mark in data.marks.sorted() {  // left to right (live marks count back from now)
            let x = l.x(mark).rounded() + 0.5
            guard x >= plot.minX - 1, x <= plot.maxX + 1 else { continue }
            vertical.move(to: CGPoint(x: x, y: plot.minY))
            vertical.addLine(to: CGPoint(x: x, y: plot.maxY + 4))
            let text = data.time.label(mark)
            let made: Label
            if x > plot.maxX - 24 {
                made = label(text, at: CGPoint(x: x - 3, y: plot.maxY + 4), .topTrailing)
            } else if x < plot.minX + 24 {
                made = label(text, at: CGPoint(x: x + 3, y: plot.maxY + 4), .topLeading)
            } else {
                made = label(text, at: CGPoint(x: x, y: plot.maxY + 4), .top)
            }
            // In a narrow plot a label tucked in at the edge can run into its neighbour: the
            // line stays, the label is left out.
            guard made.frame.minX >= labelsEnd + 4 else { continue }
            labelsEnd = made.frame.maxX
            labels.append(made)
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
        updateMarks()
    }

    // MARK: The selection, saved ranges and markers

    private struct Tag {
        let lines: [String]
        var frame: CGRect
        let border: CGColor
    }

    private func tag(_ lines: [String], border: CGColor) -> Tag {
        let width = lines.map { label($0, at: .zero, .topLeading).frame.width }.max() ?? 0
        return Tag(lines: lines, frame: CGRect(x: 0, y: 0, width: width + 10, height: CGFloat(lines.count) * Self.lineHeight + 6), border: border)
    }

    /// What was measured in the selection, as this chart shows it: the duration, charge or
    /// energy (whichever belongs to the chart's quantity), then the lowest, average and highest.
    private func measurement(_ stats: RangeStats?) -> [String] {
        guard let s = stats else { return ["No readings"] }
        let q = quantity.quantity
        let (head, of): (String, QuantityStats)
        switch quantity {
        case .volts: (head, of) = (Fmt.duration(s.duration), s.volts)
        case .amps: (head, of) = (Fmt.value(s.ampHours, .ampHours), s.amps)
        case .watts: (head, of) = (Fmt.energy(wattHours: s.wattHours), s.watts)
        }
        return [head, "min \(Fmt.value(of.min, q, unit: false))   avg \(Fmt.value(of.mean, q, unit: false))   max \(Fmt.value(of.max, q))"]
    }

    private func updateMarks() {
        guard bounds.width > 1, bounds.height > 1, let marks = followed?.marks else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let l = PlotLayout(size: bounds.size, frame: data, quantity: quantity)
        let clip = l.plot.insetBy(dx: 0, dy: -3)
        let top: CGFloat = 3, bottom = clip.height - 3  // the plot's own edges inside the clip layer
        func x(_ time: Double) -> CGFloat { l.x(time) - clip.minX }
        var colors = (accent: CGColor.clear, note: CGColor.clear, card: CGColor.clear, text: CGColor.clear, faint: CGColor.clear)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            colors.accent = NSColor(Brand.accent).cgColor
            colors.note = NSColor.systemPurple.cgColor
            // The glass look: more of the chart shows through, as through glass.
            colors.card = NSColor(Brand.card).withAlphaComponent(Look.shared.glass ? 0.75 : 0.94).cgColor
            colors.text = NSColor.labelColor.cgColor
            colors.faint = NSColor.secondaryLabelColor.cgColor
        }
        var tags: [Tag] = []

        // The selection: a band with an edge either side, and what was measured at its top.
        let band = CGMutablePath(), edges = CGMutablePath()
        if let s = marks.selection {
            let x0 = x(s.lowerBound), x1 = x(s.upperBound)
            if x1 >= 0, x0 <= clip.width {
                band.addRect(CGRect(x: x0, y: 0, width: max(x1 - x0, 1), height: clip.height))
                for edge in [x0, x1] {
                    edges.move(to: CGPoint(x: edge.rounded() + 0.5, y: 0))
                    edges.addLine(to: CGPoint(x: edge.rounded() + 0.5, y: clip.height))
                }
                var t = tag(measurement(marks.stats), border: colors.accent.copy(alpha: 0.6) ?? colors.accent)
                // Over the middle of the part in view, kept inside the plot.
                let middle = (max(x0, 0) + min(x1, clip.width)) / 2
                t.frame.origin = CGPoint(x: max(min(middle - t.frame.width / 2, clip.width - t.frame.width - 2), 2), y: top + 3)
                tags.append(t)
            }
        }
        selectionLayer.path = band
        selectionLayer.fillColor = colors.accent.copy(alpha: strong ? 0.26 : 0.13)
        selectionLayer.strokeColor = nil
        selectionEdgeLayer.path = edges
        selectionEdgeLayer.strokeColor = colors.accent

        // Saved ranges: a bar along the bottom. Markers: a line. Their names are on the voltage
        // chart (the top one), in one row above the bar; a name that would run into the one
        // before it is left out.
        let bars = CGMutablePath(), lines = CGMutablePath()
        var names: [(x: CGFloat, text: String)] = []
        for range in marks.notes.ranges {
            let x0 = max(x(range.start), 0), x1 = min(x(range.end), clip.width)
            guard x1 >= 0, x0 <= clip.width, x1 >= x0 else { continue }
            bars.addRect(CGRect(x: x0, y: bottom - 3, width: max(x1 - x0, 2), height: 3))
            names.append((x0 + 2, range.name))
        }
        for marker in marks.notes.markers {
            let mx = x(marker.time).rounded() + 0.5
            guard mx >= 0, mx <= clip.width else { continue }
            lines.move(to: CGPoint(x: mx, y: 0))
            lines.addLine(to: CGPoint(x: mx, y: clip.height))
            names.append((mx + 3, marker.name))
        }
        rangeLayer.path = bars
        rangeLayer.fillColor = colors.note.copy(alpha: 0.75)
        rangeLayer.strokeColor = nil
        markerLayer.path = lines
        markerLayer.strokeColor = colors.note
        if quantity == .volts {
            var free = -CGFloat.infinity
            for name in names.sorted(by: { $0.x < $1.x }) where !name.text.isEmpty {
                var t = tag([name.text], border: colors.note.copy(alpha: 0.6) ?? colors.note)
                // To the right of its line; to the left where the plot ends first.
                var at = name.x
                if at + t.frame.width > clip.width { at = name.x - 6 - t.frame.width }
                guard at >= free, at + t.frame.width <= clip.width else { continue }
                t.frame.origin = CGPoint(x: at, y: bottom - 6 - t.frame.height)
                free = t.frame.maxX + 4
                tags.append(t)
            }
        }
        show(tags, card: colors.card, text: colors.text, faint: colors.faint)
    }

    /// The glass look draws the tags in the shape and spirit of Liquid Glass (rounder, see-through,
    /// a soft rim and shadow) but as plain layers: real glass views cost about 3% of a CPU core
    /// while the charts follow live data, as each reading moves them.
    private func show(_ tags: [Tag], card: CGColor, text: CGColor, faint: CGColor) {
        let scale = window?.backingScaleFactor ?? 2
        let glass = Look.shared.glass
        while tagLayers.count < tags.count {
            let layer = CALayer()
            layer.borderWidth = 1
            layer.zPosition = 10  // over the trace and the event symbols
            clipLayer.addSublayer(layer)
            tagLayers.append(layer)
        }
        for (k, layer) in tagLayers.enumerated() {
            guard k < tags.count else {
                layer.isHidden = true
                continue
            }
            let tag = tags[k]
            layer.isHidden = false
            layer.frame = CGRect(x: tag.frame.minX.rounded(), y: tag.frame.minY.rounded(), width: tag.frame.width, height: tag.frame.height)
            layer.backgroundColor = card
            layer.borderColor = glass ? tag.border.copy(alpha: 0.35) : tag.border
            layer.cornerRadius = glass ? 7 : 4
            layer.shadowOpacity = glass ? 0.15 : 0
            if glass {
                layer.shadowRadius = 4
                layer.shadowOffset = CGSize(width: 0, height: 1)
                layer.shadowPath = CGPath(roundedRect: layer.bounds, cornerWidth: 7, cornerHeight: 7, transform: nil)
            }
            var texts = (layer.sublayers ?? []).compactMap { $0 as? CATextLayer }
            while texts.count < tag.lines.count {
                let line = CATextLayer()
                line.font = Self.labelFont
                line.fontSize = Self.labelFont.pointSize
                line.alignmentMode = .left
                layer.addSublayer(line)
                texts.append(line)
            }
            for (n, line) in texts.enumerated() {
                guard n < tag.lines.count else {
                    line.isHidden = true
                    continue
                }
                if line.string as? String != tag.lines[n] { line.string = tag.lines[n] }
                line.frame = CGRect(x: 5, y: 3 + CGFloat(n) * Self.lineHeight, width: tag.frame.width - 10, height: Self.lineHeight)
                // The first line of a measurement stands out; a name is a single line.
                line.foregroundColor = n == 0 ? text : faint
                line.contentsScale = scale
                line.isHidden = false
            }
        }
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
