// For testing a test copy (KA3005P_DEMO) without touching the real pointer or keyboard: the
// API route POST /debug/input makes the main window handle a made-up click, drag, scroll or
// key, and reports what the charts show afterwards. Not available in the normal app.

import AppKit

enum DebugInput {
    /// `x`, `y`: points from the top-left corner of the window (a window screenshot's pixels
    /// divided by the screen's scale).
    static func handle(_ body: [String: Any]) -> [String: Any] {
        // "recording": the name of an open recording, to act on its window instead of the main one.
        let recording = (body["recording"] as? String).flatMap { name in
            RecordingDocument.all.allObjects.first { $0.url.lastPathComponent == name }
        }
        if body["recording"] != nil, recording == nil { return ["error": "That recording isn't open"] }
        let scene = recording?.scene ?? Shared.mainChart
        let found = recording.map { doc in NSApp.windows.first { $0.title == doc.url.deletingPathExtension().lastPathComponent && $0.isVisible } }
            ?? Shared.mainReadings.window
        guard let window = found, let content = window.contentView else { return ["error": "The window isn't open"] }
        func number(_ key: String) -> Double { (body[key] as? NSNumber)?.doubleValue ?? 0 }
        let type = body["type"] as? String ?? ""
        let at = NSPoint(x: number("x"), y: window.frame.height - number("y"))
        var flags: NSEvent.ModifierFlags = []
        if body["cmd"] as? Bool == true { flags.insert(.command) }
        if body["shift"] as? Bool == true { flags.insert(.shift) }
        if body["option"] as? Bool == true { flags.insert(.option) }
        let time = ProcessInfo.processInfo.systemUptime

        func mouse(_ kind: NSEvent.EventType, _ p: NSPoint, clicks: Int = 1) {
            if let e = NSEvent.mouseEvent(with: kind, location: p, modifierFlags: flags, timestamp: time, windowNumber: window.windowNumber,
                                          context: nil, eventNumber: 0, clickCount: clicks, pressure: kind == .leftMouseUp ? 0 : 1) {
                window.sendEvent(e)
            }
        }
        var extra: [String: Any] = [:]
        switch type {
        case "click":
            mouse(.leftMouseDown, at)
            mouse(.leftMouseUp, at)
        case "dbl":
            for n in 1...2 {
                mouse(.leftMouseDown, at, clicks: n)
                mouse(.leftMouseUp, at, clicks: n)
            }
        case "drag":
            let to = NSPoint(x: number("x2"), y: at.y)
            mouse(.leftMouseDown, at)
            for k in 1...10 { mouse(.leftMouseDragged, NSPoint(x: at.x + (to.x - at.x) * CGFloat(k) / 10, y: at.y)) }
            mouse(.leftMouseUp, to)
        case "scroll":
            // Delivered straight to the view under the point, as a trackpad scroll in pixels.
            guard let view = content.hitTest(content.convert(at, from: nil)),
                  let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(number("dy")), wheel2: Int32(number("dx")), wheel3: 0) else { break }
            cg.flags = flags.contains(.command) ? .maskCommand : []
            // Screen coordinates with the origin at the top-left of the main display.
            let screen = window.convertPoint(toScreen: at)
            cg.location = CGPoint(x: screen.x, y: (NSScreen.screens.first?.frame.height ?? 0) - screen.y)
            if let e = NSEvent(cgEvent: cg) { view.scrollWheel(with: e) }
            extra["view"] = String(describing: Swift.type(of: view))
        case "key":
            if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: time, windowNumber: window.windowNumber,
                                        context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(number("code"))) {
                window.sendEvent(e)
            }
        case "hover":
            if let view = content.hitTest(content.convert(at, from: nil)) as? ChartEventView {
                scene.hoverMoved(to: view.convert(at, from: nil))
            } else {
                scene.hoverEnded()
            }
        case "menu":
            // The context menu's items at the point; "choose" picks one by title.
            guard let view = content.hitTest(content.convert(at, from: nil)),
                  let e = NSEvent.mouseEvent(with: .rightMouseDown, location: at, modifierFlags: flags, timestamp: time, windowNumber: window.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
                  let menu = view.menu(for: e) else { break }
            extra["menu"] = menu.items.map { $0.isSeparatorItem ? "-" : ($0.state == .on ? "✓ " : "") + $0.title }
            if let choose = body["choose"] as? String, let item = menu.items.first(where: { $0.title == choose }), let action = item.action {
                NSApp.sendAction(action, to: item.target, from: item)
            }
        case "event":
            // An event for the app's event loop, as any real click or key press is. (Undo steps
            // are closed off at the end of each event; without events, as in a test copy in the
            // background, successive changes would count as one step.)
            if let e = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: time, windowNumber: 0,
                                          context: nil, subtype: 0, data1: 0, data2: 0) {
                NSApp.postEvent(e, atStart: false)
            }
        case "undo":
            window.undoManager?.undo()  // what Edit › Undo does
        case "redo":
            window.undoManager?.redo()
        case "clear":
            Shared.model.clearHistory()  // what the Clear… button does once confirmed
        case "measure":
            scene.marks.state.dragSelects = body["on"] as? Bool ?? true  // the toolbar's Measure tool
        case "place":
            scene.marks.state.placingMarker = body["on"] as? Bool ?? true  // the toolbar's flag
        case "picture":
            // What Copy Charts as Image would put on the Clipboard, written to a file instead
            // (a test mustn't replace what the person at the Mac has copied).
            guard let path = body["path"] as? String, let picture = ChartCopy.picture(scene) else { return ["error": "No picture"] }
            try? picture.png.write(to: URL(fileURLWithPath: path))
            extra["picture"] = [picture.size.width, picture.size.height]
        case "report":
            // What Copy Measurement would put on the Clipboard.
            extra["report"] = scene.marks.stats.map { MeasureText.report($0) } ?? ""
        case "jump":
            scene.jump(to: Date().timeIntervalSince1970 - number("ago"))
        case "selectall":
            // What Edit › Select All does while the charts have the focus.
            extra["performed"] = window.firstResponder?.tryToPerform(#selector(NSResponder.selectAll(_:)), with: nil) ?? false
        case "save":
            // What File › Save Recording… does once a place is chosen ("path"); "selection"
            // for Export Selection….
            guard let path = body["path"] as? String, let first = scene.store.first, let last = scene.store.last else { return ["error": "Nothing to save"] }
            let all = first.time...last.time
            Recordings.write(scene, body["selection"] as? Bool == true ? scene.marks.selection ?? all : all, to: URL(fileURLWithPath: path))
        case "open":
            guard let path = body["path"] as? String else { return ["error": "No path"] }
            Recordings.open([URL(fileURLWithPath: path)])
        case "look":
            Look.shared.preferred = body["glass"] as? Bool ?? true  // Settings › General › Glass look
        case "state":
            extra["responds_to_copy"] = window.firstResponder?.responds(to: #selector(NSText.copy(_:))) ?? false
        default:
            return ["error": "Unknown input type \(type)"]
        }
        let f = scene.frame
        var out: [String: Any] = [
            "live": f.live, "span": f.end - f.start, "end_ago": Date().timeIntervalSince1970 - f.end, "points": f.points.count,
            "axes": f.axes.map { [$0.lower, $0.upper, $0.step] }, "events": f.events.count,
            "hover_time_ago": scene.hover.time.map { Date().timeIntervalSince1970 - $0 } as Any? ?? NSNull(),
            "hover_chart": scene.hover.chart?.title as Any? ?? NSNull(),
            "first_responder": window.firstResponder.map { String(describing: Swift.type(of: $0)) } ?? "none",
            "scales": scene.prefs.scales.map { $0.mode.rawValue },
            "undo": Shared.model.undoManager.map { "\($0.canUndo ? $0.undoMenuItemTitle : "nothing to undo") / \($0.canRedo ? $0.redoMenuItemTitle : "nothing to redo")" } ?? "no undo manager",
            "window_undo": window.undoManager.map { $0 === Shared.model.undoManager ? "same" : "different" } ?? "none",
            "markers": scene.marks.notes.markers.map { "\($0.name) @ \(String(format: "%.1f", Date().timeIntervalSince1970 - $0.time)) s ago" },
            "ranges": scene.marks.notes.ranges.map { "\($0.name): \(String(format: "%.1f", $0.end - $0.start)) s" },
            "measure_tool": scene.marks.state.dragSelects,
            "glass": Look.shared.glass,
            "placing": scene.marks.state.placingMarker,
            "recordings": RecordingDocument.all.allObjects.map { "\($0.url.lastPathComponent): \($0.phase), \($0.store.count) readings, \($0.notice?.text ?? "no notice")" },
            "notice": recording?.notice?.text ?? Shared.model.notice?.text ?? "",
        ]
        if let s = scene.marks.selection {
            let now = Date().timeIntervalSince1970
            out["selection"] = ["from_ago": now - s.lowerBound, "to_ago": now - s.upperBound, "width": s.upperBound - s.lowerBound]
        }
        if let s = scene.marks.stats {
            out["measured"] = ["duration": s.duration, "count": s.count, "gaps": s.gaps,
                               "volts": [s.volts.min, s.volts.mean, s.volts.max], "amps": [s.amps.min, s.amps.mean, s.amps.max],
                               "watts": [s.watts.min, s.watts.mean, s.watts.max], "ah": s.ampHours, "wh": s.wattHours]
        }
        out.merge(extra) { a, _ in a }
        return out
    }
}
