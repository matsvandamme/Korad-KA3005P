// Update check against the GitHub releases, and in-place install with the user's OK.
//
// The app isn't signed by Apple, so there's no signature to verify: a download is only
// accepted from this repository's release assets, and the unpacked app must have this
// app's bundle ID and exactly the release's version.
//
// Testing: KA3005P_VERSION_OVERRIDE pretends to be another version, and KA3005P_UPDATE_DEST
// installs somewhere else instead of replacing (and relaunching) the running app. With both
// that and KA3005P_UPDATE_TEST=1, it checks at launch and installs without asking.

import AppKit
import Foundation
import SwiftUI

final class Updater: ObservableObject {
    static let repo = "matsvandamme/Korad-KA3005P"
    private static let downloadPrefix = "https://github.com/\(repo)/releases/download/"

    struct Release {
        let version: String
        let notes: String
        let zip: URL
        let page: URL
    }

    @Published private(set) var busy = false
    /// Found by the automatic check; shown in the app menu and the menu bar panel, not as a
    /// window at launch ("avoid showing an alert when your app starts").
    @Published private(set) var available: Release?
    @Published private(set) var statusLine = "" {
        didSet { if testRun { fputs("updater: \(statusLine)\n", stderr) } }
    }

    private let env = ProcessInfo.processInfo.environment
    private let d = Prefs.store

    var currentVersion: String {
        env["KA3005P_VERSION_OVERRIDE"] ?? Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    /// At most once a day, if enabled.
    private var testRun: Bool { env["KA3005P_UPDATE_TEST"] == "1" && env["KA3005P_UPDATE_DEST"] != nil }

    func checkOnLaunch() {
        if testRun { return check(userInitiated: false) }
        if Prefs.testCopy { return }  // a test copy doesn't look for updates by itself
        guard Shared.settings.checkForUpdates else { return }
        if let last = d.object(forKey: "lastUpdateCheck") as? Date, Date().timeIntervalSince(last) < 86_400 { return }
        check(userInitiated: false)
    }

    func check(userInitiated: Bool) {
        guard !busy else { return }
        busy = true
        statusLine = "Checking…"
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("KA3005P/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 15
        req.cachePolicy = .reloadIgnoringLocalCacheData  // GitHub allows 60 s caching; a check must be fresh
        URLSession.shared.dataTask(with: req) { data, _, error in
            let result: Result<Release, Error> = Result {
                if let error { throw error }
                return try Self.parse(data ?? Data())
            }
            DispatchQueue.main.async { self.handle(result, userInitiated: userInitiated) }
        }.resume()
    }

    private func handle(_ result: Result<Release, Error>, userInitiated: Bool) {
        busy = false
        d.set(Date(), forKey: "lastUpdateCheck")
        switch result {
        case .failure(let error):
            statusLine = "Couldn't check: \(error.localizedDescription)"
            if userInitiated { alert("Couldn't check for updates", statusLine) }
        case .success(let r):
            guard Self.isNewer(r.version, than: currentVersion) else {
                statusLine = "Up to date (\(currentVersion))"
                if userInitiated { alert("KA3005P is up to date", "Version \(currentVersion) is the latest release.") }
                return
            }
            statusLine = "Version \(r.version) is available"
            if testRun { return install(r) }
            if userInitiated { return offer(r) }
            if d.string(forKey: "skippedVersion") != r.version { available = r }
        }
    }

    static func parse(_ data: Data) throws -> Release {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String,
              let page = (json["html_url"] as? String).flatMap(URL.init(string:)) else {
            throw PSUError.io("Unexpected reply from GitHub")
        }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let assets = json["assets"] as? [[String: Any]] ?? []
        guard let url = assets.first(where: { ($0["name"] as? String) == "KA3005P-\(version).zip" })?["browser_download_url"] as? String,
              url.hasPrefix(downloadPrefix), let zip = URL(string: url) else {
            throw PSUError.io("Release \(version) has no KA3005P-\(version).zip")
        }
        return Release(version: version, notes: json["body"] as? String ?? "", zip: zip, page: page)
    }

    /// Numeric, so 2.10 is newer than 2.9.
    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    // MARK: Asking

    // NSAlert.runModal returned "Install" at once here without showing anything (seen on
    // macOS 27 with this SwiftUI app), which installed an update unasked. So the prompt is an
    // ordinary window that only acts on a click, and Install has no Return shortcut.
    /// "Update to x.y.z…" in the app menu or panel.
    func offerAvailable() {
        if let r = available { offer(r) } else { check(userInitiated: true) }
    }

    private func offer(_ r: Release) {
        UpdateWindow.show(title: "Software Update", UpdatePromptView(release: r, current: currentVersion) { choice in
            UpdateWindow.close()
            switch choice {
            case .install: self.install(r)
            case .skip:
                self.d.set(r.version, forKey: "skippedVersion")
                self.available = nil
            case .later: break
            }
        })
    }

    private func alert(_ title: String, _ text: String) {
        UpdateWindow.show(title: "Software Update", UpdateMessageView(title: title, text: text) { UpdateWindow.close() })
    }

    // MARK: Installing

    func install(_ r: Release) {
        // Same rule as build.sh: the limits and cut-offs would stop watching a live output.
        guard !Shared.model.outputOn || Shared.model.demo else {  // a simulated output needs no watching
            alert("Switch the output off first", "The app's limits and cut-offs can't watch the output while it's being replaced.")
            return
        }
        let dest = URL(fileURLWithPath: env["KA3005P_UPDATE_DEST"] ?? Bundle.main.bundlePath)
        let testing = env["KA3005P_UPDATE_DEST"] != nil
        guard FileManager.default.isWritableFile(atPath: dest.deletingLastPathComponent().path) else {
            alert("Can't replace the app here", "\(dest.deletingLastPathComponent().path) isn't writable for your account. Download the update from GitHub instead.")
            NSWorkspace.shared.open(r.page)
            return
        }
        busy = true
        statusLine = "Downloading \(r.version)…"
        URLSession.shared.downloadTask(with: r.zip) { file, _, error in
            let result = Result<URL, Error> {
                if let error { throw error }
                guard let file else { throw PSUError.io("Download failed") }
                return try Self.unpack(file, expecting: r.version)
            }
            DispatchQueue.main.async {
                self.busy = false
                switch result {
                case .failure(let error):
                    self.statusLine = "Update failed: \(error.localizedDescription)"
                    self.alert("The update couldn't be installed", error.localizedDescription)
                case .success(let app):
                    self.swap(in: app, at: dest, testing: testing)
                }
            }
        }.resume()
    }

    /// Unzips into a fresh folder and checks the bundle ID and version.
    private static func unpack(_ zip: URL, expecting version: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("KA3005P-update-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-x", "-k", zip.path, dir.path]
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw PSUError.io("Couldn't unzip the download") }
        let app = dir.appendingPathComponent("KA3005P.app")
        guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) else {
            throw PSUError.io("The download doesn't contain KA3005P.app")
        }
        guard info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier else {
            throw PSUError.io("The downloaded app has a different bundle ID")
        }
        guard info["CFBundleShortVersionString"] as? String == version else {
            throw PSUError.io("The downloaded app isn't version \(version)")
        }
        return app
    }

    /// A detached script waits for this app to quit, swaps the bundles (putting the old one
    /// back if that fails) and opens the new one.
    private func swap(in new: URL, at dest: URL, testing: Bool) {
        guard testing || !Shared.model.outputOn || Shared.model.demo else {  // switched on during the download
            statusLine = "Update downloaded but not installed: the output is on"
            alert("Switch the output off first", "The update is ready; check for updates again once the output is off.")
            return
        }
        let pid = testing ? 0 : ProcessInfo.processInfo.processIdentifier
        let script = """
            while [ \(pid) -ne 0 ] && kill -0 \(pid) 2>/dev/null; do sleep 0.2; done
            DEST=\(Self.quote(dest.path)); NEW=\(Self.quote(new.path))
            rm -rf "$DEST.old"
            if [ -e "$DEST" ]; then mv "$DEST" "$DEST.old" || exit 1; fi
            if mv "$NEW" "$DEST"; then rm -rf "$DEST.old"; else mv "$DEST.old" "$DEST"; exit 1; fi
            xattr -dr com.apple.quarantine "$DEST" 2>/dev/null
            \(testing ? "" : "open \"$DEST\"")
            """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script]
        do { try p.run() } catch {
            alert("The update couldn't be installed", error.localizedDescription)
            return
        }
        if testing {
            p.waitUntilExit()
            statusLine = p.terminationStatus == 0 ? "Test install done: \(dest.path)" : "Test install failed"
            return
        }
        statusLine = "Relaunching…"
        NSApp.terminate(nil)
    }

    private static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}

// MARK: - Update windows

/// One small window for the update prompt and its messages.
enum UpdateWindow {
    private static var window: NSWindow?

    static func show<V: View>(title: String, _ view: V) {
        close()
        let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = title
        w.isReleasedWhenClosed = false
        w.contentViewController = NSHostingController(rootView: view.tint(Brand.accent))
        w.center()
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        window = w
    }

    static func close() {
        window?.close()
        window = nil
    }
}

enum UpdateChoice { case install, later, skip }

struct UpdatePromptView: View {
    let release: Updater.Release
    let current: String
    let choose: (UpdateChoice) -> Void

    /// Inline markdown only renders bold, code and links: show headings as bold lines, list
    /// items as bullets.
    static func readable(_ notes: String) -> String {
        notes.components(separatedBy: "\n").map { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("#") { return "**" + t.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces) + "**" }
            if t.hasPrefix("- ") { return line.replacingOccurrences(of: "- ", with: "• ", options: .anchored) }
            return line
        }.joined(separator: "\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 6) {
                    Text("A new version of KA3005P is available").font(.headline)
                    Text("KA3005P \(release.version) is available. You have \(current). Would you like to install it now?")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text("Release notes").font(.callout.weight(.semibold))
            ScrollView {
                Text((try? AttributedString(markdown: Self.readable(release.notes),
                                            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                     ?? AttributedString(release.notes))
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(10)
            }
            .frame(height: 220)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.12)))
            Text("The app quits, installs the update and opens again. It won't install while the output is on.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Button("Skip This Version") { choose(.skip) }
                Spacer()
                Button("Remind Me Later") { choose(.later) }
                    .keyboardShortcut(.cancelAction)
                Button("Install Update") { choose(.install) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}

struct UpdateMessageView: View {
    let title: String
    let text: String
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.headline)
                    Text(text).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Spacer()
                Button("OK", action: close).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
