// The pointer, trackpad and keyboard on the charts: one transparent AppKit view over the chart
// stack. It takes the place of an app-wide event monitor, so the arrow keys move the charts
// only while the charts have the focus, and it handles the pointer without redrawing a trace.

import AppKit
import SwiftUI

struct ChartInteraction: NSViewRepresentable {
    let scene: ChartScene

    func makeNSView(context: Context) -> ChartEventView { ChartEventView(scene: scene) }

    func updateNSView(_ view: ChartEventView, context: Context) { view.scene = scene }
}

final class ChartEventView: NSView {
    var scene: ChartScene
    private var downX: CGFloat?
    private var dragging = false
    private var focusedByClick = false
    private var showsRing = false

    init(scene: ChartScene) {
        self.scene = scene
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // Top-left origin, like the SwiftUI layout the plots report their frames in.
    override var isFlipped: Bool { true }

    // A click on a window in the background only brings it forward, as usual. (A test copy
    // stays in the background and is driven by made-up events, so there it counts.)
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { Prefs.testCopy }

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    // When the window opens, the keyboard goes to the charts (← → End), not to the first text
    // field the system finds, which would be one in the tool panel.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        window.initialFirstResponder = self
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, window.firstResponder is NSText || window.firstResponder === window else { return }
            self.focusedByClick = true  // no focus ring for this, as for a click
            window.makeFirstResponder(self)
            self.focusedByClick = false
        }
    }

    // MARK: Pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { scene.hoverMoved(to: point(event)) }
    override func mouseMoved(with event: NSEvent) { scene.hoverMoved(to: point(event)) }
    override func mouseExited(with event: NSEvent) { scene.hoverEnded() }

    override func mouseDown(with event: NSEvent) {
        focusedByClick = true
        window?.makeFirstResponder(self)
        focusedByClick = false
        if event.clickCount == 2 {
            scene.goLive()
            return
        }
        downX = point(event).x
        dragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let downX else { return }
        let dx = point(event).x - downX
        // A few points of slack, so a click with a slightly unsteady hand isn't a drag.
        if !dragging, abs(dx) >= 3 {
            dragging = true
            scene.dragBegan()
        }
        if dragging { scene.dragMoved(by: dx) }
    }

    override func mouseUp(with event: NSEvent) {
        if dragging { scene.dragEnded() }
        downX = nil
        dragging = false
        scene.hoverMoved(to: point(event))
    }

    // MARK: Trackpad and wheel

    override func scrollWheel(with event: NSEvent) {
        let p = point(event)
        let dx = event.hasPreciseScrollingDeltas ? event.scrollingDeltaX : event.scrollingDeltaX * 10
        let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 10
        if event.modifierFlags.contains(.command) {
            scene.zoom(by: exp(-Double(dy) * 0.005), around: scene.time(atX: p.x))
        } else if abs(dx) > abs(dy) {
            scene.pan(by: -Double(dx / max(scene.plotWidth, 1)) * scene.view.span)
        } else {
            super.scrollWheel(with: event)  // a vertical scroll isn't ours
            return
        }
        scene.hoverMoved(to: p)  // the pointer stayed put, but the moment under it changed
    }

    override func magnify(with event: NSEvent) {
        let p = point(event)
        scene.zoom(by: 1 / max(0.2, 1 + Double(event.magnification)), around: scene.time(atX: p.x))
        scene.hoverMoved(to: p)
    }

    // MARK: Keyboard

    override var acceptsFirstResponder: Bool { true }
    // With Full Keyboard Access (System Settings › Keyboard › Keyboard navigation) the charts can
    // be reached with Tab; without it, Tab keeps to text fields, as everywhere on the Mac.
    override var canBecomeKeyView: Bool { NSApp.isFullKeyboardAccessEnabled }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123: scene.pan(by: -scene.view.span / 4)  // ←
        case 124: scene.pan(by: scene.view.span / 4)   // →
        case 119: scene.goLive()                       // End
        default: super.keyDown(with: event)
        }
    }

    // A focus ring only when the charts were reached with Tab under Full Keyboard Access: not
    // after a click, and not when the window simply opens with the charts in focus.
    override func becomeFirstResponder() -> Bool {
        showsRing = !focusedByClick && NSApp.isFullKeyboardAccessEnabled
        noteFocusRingMaskChanged()
        return true
    }

    override func resignFirstResponder() -> Bool {
        showsRing = false
        noteFocusRingMaskChanged()
        return true
    }

    override var focusRingMaskBounds: NSRect { showsRing ? bounds : .zero }

    override func drawFocusRingMask() {
        if showsRing { NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill() }
    }

    // MARK: Context menu

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if let chart = scene.chart(atY: point(event).y) {
            let title = NSMenuItem(title: "\(chart.title) Scale", action: nil, keyEquivalent: "")
            title.isEnabled = false
            menu.addItem(title)
            let mode = scene.prefs.scale(chart).mode
            menu.addItem(ActionItem("From Zero", checked: mode == .fromZero) { [scene] in scene.prefs.setMode(.fromZero, for: chart) })
            menu.addItem(ActionItem("Fit to Data", checked: mode == .fitData) { [scene] in scene.prefs.setMode(.fitData, for: chart) })
            menu.addItem(ActionItem("Fixed Range…", checked: mode == .fixed) { [scene] in scene.prefs.editingScale = chart })
            menu.addItem(.separator())
        }
        if !scene.view.live { menu.addItem(ActionItem("Go Live") { [scene] in scene.goLive() }) }
        menu.addItem(ActionItem("Zoom to Fit") { [scene] in scene.fit() })
        menu.addItem(.separator())
        menu.addItem(ActionItem("Show Power Chart", checked: scene.prefs.showPower) { [scene] in scene.prefs.showPower.toggle() })
        let clear = ActionItem("Clear History…") { [scene] in scene.prefs.confirmClear = true }
        clear.isEnabled = !scene.store.isEmpty
        menu.addItem(clear)
        return menu
    }

    // The plots underneath speak for the charts; this view is only for input.
    override func isAccessibilityElement() -> Bool { false }
}

/// A menu item that runs a closure.
private final class ActionItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, checked: Bool = false, _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        state = checked ? .on : .off
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func fire() { run() }
}
