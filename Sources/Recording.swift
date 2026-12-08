// Recordings: saving the chart history (or a stretch of it) as a file, and opening such a
// file, or any log, in a window of its own with the same charts and measuring tools.

import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

// MARK: - The charts the menus act on

/// The charts of the window in front: the main window's, or a recording's. The Timeline,
/// File and Edit menus act on these.
struct ChartSceneKey: FocusedValueKey {
    typealias Value = ChartScene
}

extension FocusedValues {
    var chartScene: ChartScene? {
        get { self[ChartSceneKey.self] }
        set { self[ChartSceneKey.self] = newValue }
    }
}

// MARK: - Opening and saving

/// The recordings opened or saved lately, for File › Open Recent. Kept by macOS, which also
/// shows them in the Dock icon's menu. (A test copy keeps its own list, for as long as it
/// runs: macOS files the list under the app's name, which it shares with the installed app.)
final class RecentRecordings: ObservableObject {
    @Published private(set) var urls: [URL] = Prefs.testCopy ? [] : NSDocumentController.shared.recentDocumentURLs

    func note(_ url: URL) {
        guard !Prefs.testCopy else {
            urls = Array(([url] + urls.filter { $0 != url }).prefix(10))
            return
        }
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        // The list is brought up to date a moment later.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.urls = NSDocumentController.shared.recentDocumentURLs }
    }

    func clear() {
        if !Prefs.testCopy { NSDocumentController.shared.clearRecentDocuments(nil) }
        urls = []
    }
}

enum Recordings {
    static let recents = RecentRecordings()
    /// Files asked for before any window existed to open them from (the app was started by
    /// opening a file).
    private static var waiting: [URL] = []
    private static var writing = false
    /// The Open panel while it is showing, so choosing Open… again brings it forward instead
    /// of showing a second one.
    private static weak var openPanel: NSOpenPanel?

    // MARK: Opening

    /// File › Open…
    static func choose() {
        if let showing = openPanel, showing.isVisible { return showing.makeKeyAndOrderFront(nil) }
        let panel = NSOpenPanel()
        openPanel = panel
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.allowsMultipleSelection = true
        panel.message = "Choose a recording or a log."
        // The first time, start where the logs are; after that macOS remembers the folder.
        if Prefs.store.object(forKey: "openedRecording") == nil, FileManager.default.fileExists(atPath: PSUModel.logDirectory.path) {
            panel.directoryURL = PSUModel.logDirectory
        }
        // Not a modal panel: the app goes on reading the supply and watching its limits.
        panel.begin { answer in
            guard answer == .OK else { return }
            Prefs.store.set(true, forKey: "openedRecording")
            open(panel.urls)
        }
    }

    /// Opens each file in a window of its own. (A file that's open already comes to the front.)
    static func open(_ urls: [URL]) {
        guard let openWindow = Shared.openWindow else {
            waiting += urls
            return
        }
        for url in urls { openWindow(id: "recording", value: url.standardizedFileURL) }
        if !urls.isEmpty { NSApp.activate(ignoringOtherApps: true) }
    }

    /// Files dropped on a window: the CSV files among them are opened. False if there are none.
    static func open(dropped urls: [URL]) -> Bool {
        let files = urls.filter { $0.pathExtension.lowercased() == "csv" }
        open(files)
        return !files.isEmpty
    }

    /// Once a window can be opened: the files that were waiting for that.
    static func openWaiting() {
        guard !waiting.isEmpty, Shared.openWindow != nil else { return }
        let urls = waiting
        waiting = []
        open(urls)
    }

    // MARK: Saving

    /// File › Save Recording…: everything the charts hold, with its markers and ranges.
    static func save(_ scene: ChartScene) {
        guard let first = scene.store.first, let last = scene.store.last else { return }
        write(scene, first.time...last.time, name: RecordingFile.name(for: Date(timeIntervalSince1970: first.time)), title: "Save Recording")
    }

    /// File › Export Selection…: the selected stretch, or what the charts show when nothing is
    /// selected, as a recording of its own.
    static func exportStretch(_ scene: ChartScene) {
        let span = scene.marks.selection ?? scene.frame.start...scene.frame.end
        guard scene.store.range(from: span.lowerBound, to: span.upperBound).count > 0 else {
            scene.complain?("There are no readings in that stretch to export")
            return
        }
        let name = RecordingFile.name(for: Date(timeIntervalSince1970: span.lowerBound), suffix: scene.marks.selection == nil ? "" : " selection")
        write(scene, span, name: name, title: scene.marks.selection == nil ? "Export Visible Range" : "Export Selection")
    }

    private static func write(_ scene: ChartScene, _ span: ClosedRange<Double>, name: String, title: String) {
        let panel = NSSavePanel()
        panel.title = title
        panel.nameFieldStringValue = name + ".csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        let chosen: (NSApplication.ModalResponse) -> Void = { answer in
            guard answer == .OK, let url = panel.url else { return }
            write(scene, span, to: url)
        }
        // A sheet on the window whose charts are being saved. Not modal for the app, which
        // goes on reading the supply and watching its limits.
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            guard window.sheets.isEmpty else { return NSSound.beep() }  // it is asking something already
            panel.beginSheetModal(for: window, completionHandler: chosen)
        } else {
            panel.begin(completionHandler: chosen)
        }
    }

    /// Writes a stretch of a scene's readings, with the notes that fall in it, as a recording.
    static func write(_ scene: ChartScene, _ span: ClosedRange<Double>, to url: URL) {
        guard !writing else {
            scene.complain?("Another recording is still being written")
            return
        }
        // What the charts hold now. The rows are formatted and written off the main thread:
        // a full day of readings takes seconds to write.
        let store = scene.store
        let samples = store.copy(store.range(from: span.lowerBound, to: span.upperBound))
        var notes = scene.marks.notes
        notes.cutOffs = store.events(from: span.lowerBound, to: span.upperBound)
            .filter { $0.kind == .cutOff }
            .map { CutOffNote(time: $0.time, text: $0.text ?? "") }
        notes = notes.clipped(to: span)
        writing = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try RecordingFile.write(samples, notes: notes, to: url) }
            DispatchQueue.main.async {
                writing = false
                switch result {
                case .success:
                    scene.announce?("Saved \(samples.count) readings to \(url.lastPathComponent)")
                    recents.note(url)
                case .failure(let error):
                    scene.complain?("The recording wasn't saved: \(error.localizedDescription)")
                }
            }
        }
    }
}

// MARK: - A recording's window

/// A recording that is open: its readings, and the charts and marks over them.
final class RecordingDocument: ObservableObject {
    enum Phase: Equatable {
        case reading, ready
        case failed(String)
    }

    struct Notice: Equatable {
        var text: String
        var problem = false
    }

    /// The recordings that are open, for the test hook (see DebugInput).
    static let all = NSHashTable<RecordingDocument>.weakObjects()

    let url: URL
    let store = SampleStore()
    let scene: ChartScene
    @Published private(set) var phase = Phase.reading
    @Published var notice: Notice?
    @Published var showMeasure = true
    private var started = false
    private var noticeNumber = 0

    init(url: URL) {
        self.url = url
        // The markers and ranges live in a file beside the recording; changes are saved there.
        let marks = ChartMarks(store: store, file: RecordingFile.notesURL(for: url))
        scene = ChartScene(store: store, ticks: ReadingTicks(), prefs: ChartPrefs(saved: false), marks: marks, recorded: true)
        scene.title = url.deletingPathExtension().lastPathComponent
        scene.announce = { [weak self] in self?.say($0, problem: false) }
        scene.complain = { [weak self] in self?.say($0, problem: true) }
        Self.all.add(self)
    }

    /// Reads the file, off the main thread: a day of readings is tens of megabytes.
    func open() {
        guard !started else { return }
        started = true
        let url = self.url
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try HistoryCSV.read(url) }
            DispatchQueue.main.async {
                guard let self else { return }  // the window was closed meanwhile
                switch result {
                case .success(let samples):
                    self.store.replaceAll(samples)
                    for cutOff in self.scene.marks.notes.cutOffs ?? [] { self.store.addCutOff(at: cutOff.time, text: cutOff.text) }
                    self.scene.fit()
                    self.phase = .ready
                    Recordings.recents.note(url)  // it opened: worth finding again
                case .failure(let error):
                    self.phase = .failed(error.localizedDescription)
                }
            }
        }
    }

    /// Word that something was done goes away by itself; a problem stays until dismissed.
    private func say(_ text: String, problem: Bool) {
        notice = Notice(text: text, problem: problem)
        noticeNumber += 1
        let number = noticeNumber
        guard !problem else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            if self?.noticeNumber == number { self?.notice = nil }
        }
    }

    /// What the recording holds, for the line under its charts.
    var summary: String {
        guard let first = store.first, let last = store.last else { return "" }
        // The count without separators: a point between its thousands would read as a decimal
        // point, which is what a point means everywhere else in the app.
        return "\(store.count) readings   \(MeasureText.clock(first.time)) – \(MeasureText.clock(last.time))   \(Fmt.duration(last.time - first.time))"
    }
}

struct RecordingWindow: View {
    @StateObject private var doc: RecordingDocument
    @Environment(\.undoManager) private var undoManager

    init(url: URL) {
        _doc = StateObject(wrappedValue: RecordingDocument(url: url))
    }

    var body: some View {
        Group {
            switch doc.phase {
            case .reading:
                ProgressView("Reading \(doc.url.lastPathComponent)…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let why):
                ContentUnavailableView {
                    Label("Can't Open \(doc.url.lastPathComponent)", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(why)
                }
            case .ready:
                VStack(spacing: 0) {
                    ChartStack(scene: doc.scene, prefs: doc.scene.prefs)
                        .padding(12)
                    RecordingStatus(doc: doc)
                }
            }
        }
        .frame(minWidth: 480, minHeight: 520)
        // The Measure panel and the toolbar are for a recording that could be read.
        .inspector(isPresented: Binding(get: { doc.showMeasure && doc.phase == .ready }, set: { doc.showMeasure = $0 })) {
            MeasurePanel(scene: doc.scene, marks: doc.scene.marks, empty: doc.phase != .ready)
                .inspectorColumnWidth(min: 320, ideal: 380, max: 540)
        }
        .toolbar {
            ToolbarItemGroup(placement: .principal) {
                Group {
                    RangePicker(scene: doc.scene, view: doc.scene.view)
                    Button { doc.scene.fit() } label: { Label("Zoom to Fit", systemImage: "arrow.left.and.right") }
                        .help("Show the whole recording")
                    MeasureButtons(state: doc.scene.marks.state, enabled: true)
                }
                .disabled(doc.phase != .ready)
            }
            ToolbarItem(placement: .primaryAction) {
                Button { doc.showMeasure.toggle() } label: { Label("Measure", systemImage: "sidebar.trailing") }
                    .help(doc.showMeasure ? "Hide the Measure panel" : "Show the Measure panel")
                    .disabled(doc.phase != .ready)
            }
        }
        .navigationTitle(doc.url.deletingPathExtension().lastPathComponent)
        .navigationDocument(doc.url)
        .focusedSceneValue(\.chartScene, doc.scene)
        .dropDestination(for: URL.self) { urls, _ in Recordings.open(dropped: urls) }
        .onAppear {
            doc.scene.marks.undoManager = undoManager
            doc.open()
        }
        .onChange(of: undoManager) { _, new in doc.scene.marks.undoManager = new }
        .onDisappear { doc.scene.marks.flush() }
        .tint(Brand.accent)
    }
}

/// Under a recording's charts: what it holds, or word of something done or gone wrong.
private struct RecordingStatus: View {
    @ObservedObject var doc: RecordingDocument

    var body: some View {
        HStack(spacing: 8) {
            if let notice = doc.notice {
                Image(systemName: notice.problem ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(notice.problem ? Color.orange : Color.green)
                Text(notice.text).lineLimit(2).textSelection(.enabled)
                Spacer(minLength: 8)
                if notice.problem { Button("Dismiss") { doc.notice = nil }.controlSize(.small) }
            } else {
                Image(systemName: "waveform.path.ecg").foregroundStyle(.secondary).accessibilityHidden(true)
                Text(doc.summary).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).textSelection(.enabled)
                Spacer(minLength: 8)
            }
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background((doc.notice.map { $0.problem ? Color.orange : Color.green } ?? Color.secondary).opacity(0.10))
        .accessibilityElement(children: .combine)
    }
}
