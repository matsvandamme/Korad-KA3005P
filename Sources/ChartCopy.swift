// The charts for the Clipboard: a measurement as text, or the charts as a picture.

import AppKit

enum ChartCopy {
    /// The selection's measurement as text. False if nothing is selected or it holds no readings.
    @discardableResult
    static func measurement(_ scene: ChartScene) -> Bool {
        guard let stats = scene.marks.stats else { return false }
        // A selection that is a saved range goes by its name.
        let name = scene.marks.notes.ranges.first { $0.span == scene.marks.selection }?.name
        return text(MeasureText.report(stats, name: name), then: "Measurement copied", scene)
    }

    @discardableResult
    static func measurement(of range: SavedRange, _ scene: ChartScene) -> Bool {
        guard let stats = scene.marks.stats(of: range) else { return false }
        return text(MeasureText.report(stats, name: range.name), then: "Measurement copied", scene)
    }

    private static func text(_ string: String, then said: String, _ scene: ChartScene) -> Bool {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(string, forType: .string)
        scene.announce?(said)
        return true
    }

    /// The charts as they are on screen, with the time they span written underneath (the marks
    /// under a chart that follows live data only say "−1 min", which means nothing later).
    @discardableResult
    static func image(_ scene: ChartScene) -> Bool {
        guard let png = picture(scene)?.png else { return false }
        let board = NSPasteboard.general
        board.clearContents()
        board.setData(png, forType: .png)
        scene.announce?("Charts copied as an image")
        return true
    }

    /// The picture and its size in points. The plots are drawn from their own layers, each
    /// under its title, on the window's background colour: so the picture has the selection
    /// and the markers, but not the pointer's crosshair.
    static func picture(_ scene: ChartScene) -> (png: Data, size: CGSize)? {
        let plots = scene.plotViews.allObjects
            .filter { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor && $0.bounds.width > 1 && $0.layer != nil }
            .sorted { $0.quantity.rawValue < $1.quantity.rawValue }
        guard let window = plots.first?.window, !scene.frame.points.isEmpty else { return nil }

        let frame = scene.frame
        let day = Date(timeIntervalSince1970: frame.start).formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year())
        let clock = Date.FormatStyle.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits)
        let caption = "\(scene.title)  ·  \(day), \(Date(timeIntervalSince1970: frame.start).formatted(clock)) – \(Date(timeIntervalSince1970: frame.end).formatted(clock))"

        let margin: CGFloat = 14, titleHeight: CGFloat = 18, gap: CGFloat = 10, captionHeight: CGFloat = 18
        let width = plots.map(\.bounds.width).max() ?? 0
        let height = plots.reduce(0) { $0 + titleHeight + $1.bounds.height + gap } + captionHeight
        let size = CGSize(width: width + 2 * margin, height: height + 2 * margin)
        let scale = max(window.backingScaleFactor, 2)  // sharp when pasted, also from a 1× display
        guard let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        out.size = size  // before the context is made: this is what makes a point two pixels
        guard let context = NSGraphicsContext(bitmapImageRep: out) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        // The window's own colours, light or dark as it is now.
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            NSColor.windowBackgroundColor.setFill()
            NSRect(origin: .zero, size: size).fill()
            let small = NSFont.preferredFont(forTextStyle: .caption1).pointSize
            let title = NSFont.systemFont(ofSize: small, weight: .semibold)
            let digits = NSFont.monospacedDigitSystemFont(ofSize: small, weight: .regular)
            var top = size.height - margin  // measured from the bottom, as the context does
            for plot in plots {
                let q = plot.quantity
                let name = NSAttributedString(string: q.title, attributes: [.font: title, .foregroundColor: NSColor.labelColor])
                name.draw(at: NSPoint(x: margin, y: top - titleHeight + 3))
                if let latest = frame.latest {
                    NSAttributedString(string: Fmt.value(q.value(latest), q.quantity), attributes: [.font: digits, .foregroundColor: NSColor.secondaryLabelColor])
                        .draw(at: NSPoint(x: margin + name.size().width + 8, y: top - titleHeight + 3))
                }
                top -= titleHeight + plot.bounds.height
                let cg = context.cgContext
                cg.saveGState()
                // The plot's layers count down from their top-left corner, as the view does.
                cg.translateBy(x: margin, y: top + plot.bounds.height)
                cg.scaleBy(x: 1, y: -1)
                plot.layer?.render(in: cg)
                cg.restoreGState()
                top -= gap
            }
            NSAttributedString(string: caption, attributes: [.font: digits, .foregroundColor: NSColor.secondaryLabelColor])
                .draw(at: NSPoint(x: margin, y: margin))
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let png = out.representation(using: .png, properties: [:]) else { return nil }
        return (png, size)
    }
}
