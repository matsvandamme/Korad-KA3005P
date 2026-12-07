// Text that changes with every reading (the readouts, the totals, a chart's latest value),
// drawn by a Core Animation text layer and fed straight from a publisher.
//
// A SwiftUI Text would do, but every change to one makes SwiftUI update the window's whole
// view graph, which cost several percent of a CPU core at five readings a second. Here a new
// value only replaces a layer's string. The label has a fixed size (that of the widest text
// it will show), so a new value never moves anything around it either.

import AppKit
import Combine
import SwiftUI

struct LiveLabel: View {
    let text: AnyPublisher<String, Never>
    /// Shown until the publisher sends its first value.
    var initial = ""
    /// The widest text this label will show; it sets the label's size.
    let widest: String
    let font: NSFont
    var color = NSColor.labelColor
    var alignment = CATextLayerAlignmentMode.left
    /// For VoiceOver: what the label is, and how to say a value. Without a name the label is
    /// left out (something around it speaks for it).
    var name: String?
    var spoken: (String) -> String = { $0 }

    var body: some View {
        let size = LiveLabelView.size(of: widest, font: font)
        Host(label: self)
            .frame(width: size.width, height: size.height)
            // So it lines up with SwiftUI text beside it.
            .alignmentGuide(.firstTextBaseline) { _ in LiveLabelView.baseline(font) }
            .alignmentGuide(.lastTextBaseline) { _ in LiveLabelView.baseline(font) }
    }

    private struct Host: NSViewRepresentable {
        let label: LiveLabel

        func makeNSView(context: Context) -> LiveLabelView { LiveLabelView() }

        func updateNSView(_ view: LiveLabelView, context: Context) { view.show(label) }
    }
}

final class LiveLabelView: NSView {
    private let textLayer = CATextLayer()
    private var watch: AnyCancellable?
    private var color = NSColor.labelColor
    private var current = ""
    private var name: String?
    private var spoken: (String) -> String = { $0 }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        textLayer.isWrapped = false
        layer?.addSublayer(textLayer)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }  // just a label: clicks pass through

    static func size(of text: String, font: NSFont) -> CGSize {
        let s = NSAttributedString(string: text, attributes: [.font: font]).size()
        return CGSize(width: ceil(s.width) + 1, height: ceil(s.height))
    }

    /// Distance from the top of the label to the text's baseline.
    static func baseline(_ font: NSFont) -> CGFloat {
        let height = size(of: "0", font: font).height
        return height + font.descender  // descender is negative
    }

    fileprivate func show(_ label: LiveLabel) {
        color = label.color
        name = label.name
        spoken = label.spoken
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        textLayer.font = label.font
        textLayer.fontSize = label.font.pointSize
        textLayer.alignmentMode = label.alignment
        textLayer.frame = bounds
        applyColor()
        if current.isEmpty { set(label.initial) }
        CATransaction.commit()
        // A @Published source sends its current value at once; a timer sends its first later.
        watch = label.text.sink { [weak self] in self?.set($0) }
    }

    private func set(_ string: String) {
        guard string != current || textLayer.string == nil else { return }
        current = string
        CATransaction.begin()
        CATransaction.setDisableActions(true)  // no cross-fade between values
        textLayer.string = string
        CATransaction.commit()
    }

    private func applyColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance { textLayer.foregroundColor = color.cgColor }
        textLayer.contentsScale = window?.backingScaleFactor ?? 2
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        textLayer.frame = bounds
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColor()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        applyColor()
    }

    // MARK: VoiceOver

    override func isAccessibilityElement() -> Bool { name != nil }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityLabel() -> String? { name }
    override func accessibilityValue() -> Any? { spoken(current) }
}
