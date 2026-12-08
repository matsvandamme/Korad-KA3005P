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

final class ChartEventView: NSView, NSMenuItemValidation {
    var scene: ChartScene
    /// What a press of the mouse button will do if it turns into a drag.
    private enum Intent {
        case pan, select
        case adjust(ChartScene.Edge)
        case move(Marker)
        /// The toolbar's flag is on: the click puts a marker where the button is let go.
        case place
    }
    private var intent = Intent.pan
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
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInActiveApp, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { moved(event) }
    override func mouseMoved(with event: NSEvent) { moved(event) }
    override func cursorUpdate(with event: NSEvent) { setCursor(at: point(event), event.modifierFlags) }
    override func flagsChanged(with event: NSEvent) {
        setCursor(at: point(event), event.modifierFlags)
        super.flagsChanged(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        scene.hoverEnded()
        NSCursor.arrow.set()
    }

    private func moved(_ event: NSEvent) {
        let p = point(event)
        scene.hoverMoved(to: p)
        setCursor(at: p, event.modifierFlags)
    }

    /// What a press at `p` would do, with these keys held: place a marker (the toolbar's flag
    /// is on), stretch the selection by an edge, move a marker, select a stretch (the Measure
    /// tool, or Shift), or move through time.
    private func intent(at p: CGPoint, _ flags: NSEvent.ModifierFlags) -> Intent {
        guard scene.chart(atY: p.y) != nil, p.x >= 0, p.x <= scene.plotWidth else { return .pan }
        if scene.marks.state.placingMarker { return .place }
        if let edge = scene.edge(atX: p.x) { return .adjust(edge) }
        if let marker = scene.marker(atX: p.x) { return .move(marker) }
        return flags.contains(.shift) || scene.marks.state.dragSelects ? .select : .pan
    }

    /// The pointer says what a drag will do.
    private func setCursor(at p: CGPoint, _ flags: NSEvent.ModifierFlags) {
        guard bounds.contains(p) else { return }
        switch intent(at: p, flags) {
        case .adjust, .move: NSCursor.resizeLeftRight.set()
        case .select, .place: NSCursor.crosshair.set()
        case .pan: NSCursor.arrow.set()
        }
    }

    override func mouseDown(with event: NSEvent) {
        focusedByClick = true
        window?.makeFirstResponder(self)
        focusedByClick = false
        if event.clickCount == 2 {
            if !scene.recorded { scene.goLive() }
            return
        }
        let p = point(event)
        intent = intent(at: p, event.modifierFlags)
        downX = p.x
        dragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let downX else { return }
        let x = point(event).x
        // A few points of slack, so a click with a slightly unsteady hand isn't a drag.
        if !dragging, abs(x - downX) >= 3 {
            dragging = true
            switch intent {
            case .pan: scene.dragBegan()
            case .select: scene.selectBegan(atX: downX)
            case .adjust(let edge): scene.adjustBegan(edge)
            case .move(let marker): scene.moveBegan(marker)
            case .place: break  // the marker goes where the button is let go
            }
        }
        guard dragging else { return }
        switch intent {
        case .pan: scene.dragMoved(by: x - downX)
        case .select, .adjust: scene.selectMoved(toX: x)
        case .move: scene.moveMoved(toX: x)
        case .place: scene.hoverMoved(to: point(event))  // the crosshair shows where it will go
        }
    }

    override func mouseUp(with event: NSEvent) {
        let p = point(event)
        if case .place = intent, downX != nil {
            if scene.chart(atY: p.y) != nil, scene.addMarker(at: scene.time(atX: p.x)) != nil {
                scene.marks.state.placingMarker = false  // one marker per click on the flag
            }
        } else if dragging {
            switch intent {
            case .pan: scene.dragEnded()
            case .select, .adjust: scene.selectEnded()
            case .move: scene.moveEnded()
            case .place: break
            }
        } else if downX != nil, scene.chart(atY: p.y) != nil {
            // A click that didn't become a drag.
            if event.modifierFlags.contains(.option) {
                scene.addMarker(at: scene.time(atX: p.x))
            } else if case .select = intent {
                scene.marks.select(nil)  // with the Measure tool, a click elsewhere lets go of the selection
            }
        }
        downX = nil
        dragging = false
        intent = .pan
        scene.hoverMoved(to: p)
        setCursor(at: p, event.modifierFlags)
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
        case 53 where scene.marks.state.placingMarker: // Esc: no marker after all
            scene.marks.state.placingMarker = false
        case 53 where scene.marks.selection != nil:    // Esc lets go of the selection
            scene.marks.select(nil)
        default: super.keyDown(with: event)
        }
    }

    // MARK: Edit menu

    // Edit › Copy, while the charts have the focus: the measurement if a stretch is selected,
    // otherwise the charts as a picture. Edit › Select All measures everything in view.
    @objc func copy(_ sender: Any?) {
        if !ChartCopy.measurement(scene) { ChartCopy.image(scene) }
    }

    override func selectAll(_ sender: Any?) { scene.selectVisible() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)), #selector(selectAll(_:)): return !scene.store.isEmpty
        default: return true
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
        let p = point(event)
        // What the click was on comes first: a marker, the selection, the moment itself.
        if scene.chart(atY: p.y) != nil, !scene.store.isEmpty {
            if let marker = scene.marker(atX: p.x) {
                menu.addItem(ActionItem("Delete “\(marker.name)”") { [scene] in scene.marks.removeMarker(marker.id) })
            } else {
                let time = scene.time(atX: p.x)
                menu.addItem(ActionItem("Add Marker Here") { [scene] in scene.addMarker(at: time) })
            }
            if scene.marks.selection != nil {
                menu.addItem(ActionItem("Zoom to Selection") { [scene] in scene.zoomToSelection() })
                menu.addItem(ActionItem("Save Selection as Range") { [scene] in scene.marks.saveSelection() })
                let copy = ActionItem("Copy Measurement") { [scene] in ChartCopy.measurement(scene) }
                copy.isEnabled = scene.marks.stats != nil
                menu.addItem(copy)
                menu.addItem(ActionItem("Clear Selection") { [scene] in scene.marks.select(nil) })
            } else {
                menu.addItem(ActionItem("Measure Visible Range") { [scene] in scene.selectVisible() })
            }
            menu.addItem(.separator())
        }
        if let chart = scene.chart(atY: p.y) {
            let title = NSMenuItem(title: "\(chart.title) Scale", action: nil, keyEquivalent: "")
            title.isEnabled = false
            menu.addItem(title)
            let mode = scene.prefs.scale(chart).mode
            menu.addItem(ActionItem("From Zero", checked: mode == .fromZero) { [scene] in scene.prefs.setMode(.fromZero, for: chart) })
            menu.addItem(ActionItem("Fit to Data", checked: mode == .fitData) { [scene] in scene.prefs.setMode(.fitData, for: chart) })
            menu.addItem(ActionItem("Fixed Range…", checked: mode == .fixed) { [scene] in scene.prefs.editingScale = chart })
            menu.addItem(.separator())
        }
        if !scene.view.live, !scene.recorded { menu.addItem(ActionItem("Go Live") { [scene] in scene.goLive() }) }
        menu.addItem(ActionItem("Zoom to Fit") { [scene] in scene.fit() })
        menu.addItem(.separator())
        let picture = ActionItem("Copy Charts as Image") { [scene] in ChartCopy.image(scene) }
        picture.isEnabled = !scene.store.isEmpty
        menu.addItem(picture)
        menu.addItem(ActionItem("Show Power Chart", checked: scene.prefs.showPower) { [scene] in scene.prefs.showPower.toggle() })
        if !scene.recorded {
            let clear = ActionItem("Clear History…") { [scene] in scene.prefs.confirmClear = true }
            clear.isEnabled = !scene.store.isEmpty
            menu.addItem(clear)
        }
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
