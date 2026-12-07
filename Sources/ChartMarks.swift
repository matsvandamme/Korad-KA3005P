// What's marked on a set of charts: the stretch being measured (the selection), saved ranges
// and markers. The plots draw them, the Measure panel lists them, and they are kept in a file
// beside the history they belong to.

import Combine
import Foundation

/// The little of the marks that menus and the toolbar show. Apart from the rest, so they
/// aren't rebuilt with every step of a drag that stretches the selection.
final class MeasureState: ObservableObject {
    /// The Measure tool: a plain drag on the charts selects a stretch instead of moving through
    /// time. (Shift-drag always selects.) Not remembered: a drag that no longer scrolls the
    /// charts would be a puzzle the next day.
    @Published var dragSelects = false
    /// The toolbar's flag was clicked: the next click on a chart puts a marker there.
    @Published var placingMarker = false
    @Published fileprivate(set) var hasSelection = false
    /// The selection holds readings: there is a measurement to copy.
    @Published fileprivate(set) var measured = false
}

final class ChartMarks: ObservableObject {
    let store: SampleStore
    let state = MeasureState()
    /// Where the markers and ranges are kept; nil: only in memory.
    private let file: URL?
    /// The history keeps a day of readings: marks older than that have nothing left under them.
    private let dropsOld: Bool
    /// The window's undo manager: adding and deleting markers and ranges can be undone.
    weak var undoManager: UndoManager?

    /// The stretch being measured, and what was measured in it (nil: it holds no readings).
    @Published private(set) var selection: ClosedRange<Double>?
    @Published private(set) var stats: RangeStats?
    @Published private(set) var notes = Notes()
    /// Sent after something the plots draw has changed.
    let changed = PassthroughSubject<Void, Never>()

    /// Measurements of the saved ranges, worked out once.
    private var rangeStats: [UUID: RangeStats] = [:]
    /// The real history's markers and ranges, while demo mode shows simulated readings.
    private var stash: Notes?
    private var saveScheduled = false
    private static let disk = DispatchQueue(label: "be.vmat.ka3005p.notes", qos: .utility)

    init(store: SampleStore, file: URL? = nil, dropsOld: Bool = false) {
        self.store = store
        self.file = file
        self.dropsOld = dropsOld
        if let file { notes = Notes.load(from: file) }
        if dropOld() { wrote() }
    }

    private func dropOld() -> Bool {
        dropsOld && notes.prune(before: Date().timeIntervalSince1970 - SampleStore.maxAge)
    }

    // MARK: The selection

    func select(_ range: ClosedRange<Double>?) {
        guard range != selection else { return }
        selection = range
        stats = range.flatMap { store.stats(from: $0.lowerBound, to: $0.upperBound) }
        told()
    }

    /// After the selection or its measurement changed.
    private func told() {
        if state.hasSelection != (selection != nil) { state.hasSelection = selection != nil }
        if state.measured != (stats != nil) { state.measured = stats != nil }
        changed.send()
    }

    // MARK: Markers and ranges

    func stats(of range: SavedRange) -> RangeStats? {
        if let known = rangeStats[range.id] { return known }
        let s = store.stats(from: range.start, to: range.end)
        rangeStats[range.id] = s
        return s
    }

    /// The reading at a marker; none if the marker stands in a break in the readings.
    func reading(at marker: Marker) -> Sample? {
        guard let s = store.nearest(to: marker.time), abs(s.time - marker.time) < SampleStore.gapSeconds else { return nil }
        return s
    }

    @discardableResult
    func addMarker(at time: Double, name: String? = nil) -> Marker? {
        guard let marker = notes.addMarker(at: time, name: name) else { return nil }
        undo("Add Marker") { $0.removeMarker(marker.id) }
        wrote()
        return marker
    }

    func removeMarker(_ id: UUID) {
        guard let marker = notes.removeMarker(id) else { return }
        undo("Delete Marker") { $0.restore(marker) }
        wrote()
    }

    private func restore(_ marker: Marker) {
        notes.insert(marker)
        undo("Add Marker") { $0.removeMarker(marker.id) }
        wrote()
    }

    /// Moves a marker as it is dragged. `markerMoved`, once the drag is over, makes the whole
    /// move one step to undo.
    func moveMarker(_ id: UUID, to time: Double) {
        notes.move(marker: id, to: time)
        wrote()
    }

    func markerMoved(_ id: UUID, from old: Double) {
        guard let time = notes.markers.first(where: { $0.id == id })?.time, time != old else { return }
        undo("Move Marker") { $0.putBack(id, at: old) }
    }

    private func putBack(_ id: UUID, at time: Double) {
        guard let was = notes.markers.first(where: { $0.id == id })?.time else { return }
        notes.move(marker: id, to: time)
        undo("Move Marker") { $0.putBack(id, at: was) }
        wrote()
    }

    /// Keeps the selection as a named range.
    @discardableResult
    func saveSelection() -> SavedRange? {
        guard let selection, let range = notes.addRange(selection) else { return nil }
        rangeStats[range.id] = stats
        undo("Save Range") { $0.removeRange(range.id) }
        wrote()
        return range
    }

    func removeRange(_ id: UUID) {
        guard let range = notes.removeRange(id) else { return }
        rangeStats[id] = nil
        undo("Delete Range") { $0.restore(range) }
        wrote()
    }

    private func restore(_ range: SavedRange) {
        notes.insert(range)
        undo("Save Range") { $0.removeRange(range.id) }
        wrote()
    }

    func rename(marker id: UUID, to name: String) {
        notes.rename(marker: id, to: name)
        wrote()
    }

    func rename(range id: UUID, to name: String) {
        notes.rename(range: id, to: name)
        wrote()
    }

    private func undo(_ name: String, _ action: @escaping (ChartMarks) -> Void) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self, handler: action)
        // Undoing and redoing keep the name of what was done first ("Redo Save Range").
        if !undoManager.isUndoing, !undoManager.isRedoing { undoManager.setActionName(name) }
    }

    /// What could be undone was about marks that are gone now. The whole list goes, setpoint
    /// changes too: removing only the marks' steps leaves them in the Edit menu as steps that
    /// do nothing, and the Undo after such a dud would change a setpoint out of the blue.
    private func forgetUndo() { undoManager?.removeAllActions() }

    // MARK: Following the history

    /// Readings were removed, replaced or read in: what was measured may have changed. (Marks
    /// aren't dropped for lying before the oldest reading: at launch the first live readings
    /// are here before the saved history is.)
    func historyChanged() {
        rangeStats.removeAll()
        let pruned = dropOld()
        if let selection {
            stats = store.stats(from: selection.lowerBound, to: selection.upperBound)
        }
        if pruned { wrote() }
        told()
    }

    /// The history was cleared.
    func removeAll() {
        forgetUndo()
        rangeStats.removeAll()
        selection = nil
        stats = nil
        notes = Notes()
        wrote()
        told()
    }

    /// Demo mode swaps the readings on the charts; the marks go with them.
    func setDemo(_ on: Bool) {
        forgetUndo()
        rangeStats.removeAll()
        selection = nil
        stats = nil
        if on {
            stash = notes
            notes = Notes()
        } else {
            notes = stash ?? Notes()
            stash = nil
        }
        told()
    }

    // MARK: On disk

    private func wrote() {
        changed.send()
        // Simulated readings' marks aren't kept (the real ones wait in `stash`).
        guard let file, stash == nil, !saveScheduled else { return }
        saveScheduled = true
        // Typing a name changes it with every key: write once it has been quiet for a moment.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            self.saveScheduled = false
            guard self.stash == nil else { return }
            let notes = self.notes
            Self.disk.async { try? notes.save(to: file) }
        }
    }

    /// Writes any change still waiting; waits for it. For quitting.
    func flush() {
        guard let file, stash == nil else { return }
        let notes = self.notes
        Self.disk.sync { try? notes.save(to: file) }
    }
}
