// In-app manual (Help › KA3005P Manual). The first-run tour is in Tour.swift.
//
// The text overlaps the README; when a feature changes, update both.

import SwiftUI

struct ManualTopic: Identifiable, Hashable {
    let id: String
    let title: String
    let symbol: String
    let body: String
}

/// Shown once before first use (and from Help › Safety Notice); also the manual's first topic.
enum SafetyNotice {
    static let title = "Safety notice"
    static let points: [String] = [
        "**Bench power supplies can cause fire, burns and damage.** You are responsible for what you connect, the settings you use and the safety of your setup. Set the current limit before switching the output on.",
        "**The app's protections are aids, not safety devices.** Soft limits, cut-offs, the charger's checks and soft start/end are software. They can fail, and they only work while the app is running and connected over USB.",
        "**If the app quits, crashes or loses the USB connection, the supply keeps running** at its last settings, including during a charge or sequence. Use OVP/OCP on the supply, a fuse or other hardware protection where it matters.",
        "**Battery charging carries a risk of fire.** Never leave a charge unattended, check the polarity, follow the battery's datasheet, and don't charge damaged, swollen or deeply discharged cells. Multi-cell lithium packs need a balance charger.",
        "**Readings are not calibrated.** Currents below about 30 mA read a few mA low, and the voltage setting isn't exact. Check critical values with a calibrated meter.",
        "**Scripts and AI assistants (CLI, API, MCP) can switch the output on.** Keep the app open while they drive the supply so its limits apply, and only connect loads that can take the settings they may use.",
        "**This software is provided as is, without warranty of any kind** (MIT License). Korad is a trademark of its owner; this project isn't affiliated with or endorsed by Korad.",
    ]
}

enum Manual {
    static let topics: [ManualTopic] = [
        ManualTopic(id: "notice", title: SafetyNotice.title, symbol: "exclamationmark.triangle",
                    body: SafetyNotice.points.joined(separator: "\n\n")),
        ManualTopic(id: "start", title: "Getting started", symbol: "play.circle", body: """
            Plug the KA3005P into your Mac with its USB cable. No driver is needed. The app finds the supply and connects; if it doesn't, pick the port at the top right of the window and click **Connect**. The port menu names each USB device: the Korad is "USB Virtual COM".

            While the app is connected it owns the USB port. The command-line tool and the MCP server then go through the app, so its limits apply to them too.

            Closing the window keeps the app running in the menu bar. Use **Quit** in the menu bar panel to stop it.
            """),
        ManualTopic(id: "panel", title: "Front panel", symbol: "slider.horizontal.3", body: """
            **Setpoints.** Type a voltage or current and press Return or **Set**. Nothing is applied while you type. A decimal comma works. **Max** jumps to the soft limit (for voltage only while the output is off).

            **Quick voltage and current.** One click sets a common value.

            **OUTPUT.** Switches the output on or off. Set the current limit *before* switching on.

            **OVP and OCP.** With protection on, the supply switches its output off when the set voltage or current is exceeded, instead of regulating. The supply can't report these settings, so the app remembers your choice and sends it every time it connects.

            **CV and CC.** In constant voltage (CV) the supply holds the voltage; in constant current (CC) it's limiting the current. The readout that's in control is outlined, and the menu bar shows ⚠︎ while it's in CC.
            """),
        ManualTopic(id: "soft", title: "Soft start and soft end", symbol: "chart.line.uptrend.xyaxis", body: """
            **Soft start** ramps the voltage up from 0 over 0.2–60 s when the output switches on, to limit the inrush into capacitors. **Soft end** ramps it down to 0 before switching off, then puts your setpoint back.

            Readings and cut-offs keep running during a ramp. Pressing Output during a ramp switches off at once, and so do ⌘. and the cut-offs. Changing the voltage during a soft start makes the ramp head for the new value.

            Neither works with OVP, which would trip during the ramp: soft start is refused and soft end is skipped.
            """),
        ManualTopic(id: "memories", title: "Memories", symbol: "memorychip", body: """
            The supply stores five setpoint pairs, M1–M5. Click M1–M5 on the front panel to recall one (output off), or right-click to save the current setpoints.

            The **Memories** tab shows what each slot holds and lets you edit them. The supply can only show a memory by recalling it, so reading and saving need the output off; your setpoints are put back afterwards, and every save is read back to check it.
            """),
        ManualTopic(id: "sequence", title: "Sequences", symbol: "list.number", body: """
            The **Sequence** tab runs a list of steps: volts, amps, seconds, and whether the output is on. Fill it by hand or with the ramp generator, which adds one step per voltage. Loop and "output off at end" are optional.

            Steps start on time to within a few hundredths of a second. Stop ends the sequence and switches the output off.
            """),
        ManualTopic(id: "charger", title: "Battery charger", symbol: "battery.75percent", body: """
            The **Charger** tab charges Li-ion/LiPo, LiFePO4 and lead-acid batteries (1–12 cells) with constant current, then constant voltage, ending when the current falls below the end current.

            **Sizing.** Enter the capacity in mAh and pick a rate: the charge current, end current and time limit are filled in. You can still change them; the battery's datasheet has the final say.

            **Protection.** Lithium cells below 2.5 V per cell (LiFePO4 2.0 V) are refused as over-discharged. Deeply discharged cells get a gentle pre-charge first. A time limit always applies.

            **Storage.** Li-ion/LiPo can be charged to 3.80 V per cell for storage. A cell already above that is left alone: the supply can't discharge it.

            **Not supported.** Multi-cell lithium packs aren't balanced (use a balance charger), and NiMH/NiCd need a different end-of-charge method.

            Never leave a charge unattended, and check the polarity before you start.
            """),
        ManualTopic(id: "safety", title: "Safety limits and cut-offs", symbol: "shield.lefthalf.filled", body: """
            **Soft limits.** Maximum voltage and current that nothing in the app, its API or the MCP server can exceed. If the front panel goes above them, the output is switched off.

            **Cut-offs.** Switch the output off after a set time, on sustained over-current, or when a charge (Ah) or energy (Wh) total is reached. Charge and energy count from the last **Reset** on the front panel.

            **Applying changes.** Edits in the Safety tab take effect together when you click **Apply changes**, or press Return in a field. This keeps a half-typed value (like "0" on the way to "0.5") from cutting the output.

            **Emergency off.** ⌘. switches the output off at once. \(AppSettings.hotKeyDescription) does the same from any app (Settings › Startup and shortcuts).
            """),
        ManualTopic(id: "menubar", title: "Menu bar and settings", symbol: "menubar.rectangle", body: """
            The menu bar item shows the voltage and current while the output is on, ⚠︎ while the supply is current-limiting or after a cut-off, and the progress of a charge or sequence.

            Click it for a panel with readings, a one-minute chart, setpoints, quick buttons, memories, the charger or sequence status, and the Output button.

            **Settings** (⌘,) chooses what the menu bar shows, whether the app has a Dock icon, launch at login, the global Output Off shortcut, appearance (automatic, light or dark) and update checks.
            """),
        ManualTopic(id: "keys", title: "Keyboard shortcuts", symbol: "keyboard", body: """
            - **⌘.** Output off, at once (skips soft end)
            - **\(AppSettings.hotKeyDescription)** Output off from any app
            - **⌘⇧O** Output on/off
            - **⌘E / ⌘⇧E** Edit voltage / current
            - **⌘1 … ⌘5** Recall M1 … M5 (output off)
            - **⌘,** Settings
            """),
        ManualTopic(id: "scripts", title: "Scripts, MCP and API", symbol: "terminal", body: """
            **Command line.** `ka3005p.py` controls the supply from Terminal (`status`, `set`, `on`, `off`, `watch` and more) and works as a Python library.

            **MCP server.** `ka3005p_mcp.py` lets Claude or another MCP client read and drive the supply, run sequences and charges, and measure resistors and IV curves.

            **Local API.** The app serves JSON on http://127.0.0.1:53005, reachable from this Mac only. The **Log & API** tab lists the endpoints.

            While the app runs, all three go through it, so its soft limits and cut-offs apply. See the README on GitHub for details.
            """),
        ManualTopic(id: "accuracy", title: "Accuracy and limitations", symbol: "ruler", body: """
            - The supply's current reading is 0 below about 4 mA and up to about 3 mA low below 30 mA. Low-current readings and energy totals inherit this.
            - At a 0 V setpoint the supply still drives a few millivolts: enough for about 25 mA through a short.
            - For lithium charging, check once with a multimeter that the terminals really sit at the charge voltage.
            """),
        ManualTopic(id: "trouble", title: "Troubleshooting", symbol: "wrench.and.screwdriver", body: """
            **"Resource busy".** Another program has the port open. Only one connection is allowed at a time.

            **The app doesn't connect.** Check the cable, then pick the "USB Virtual COM" port and click Connect.

            **Notifications don't appear.** Turn them on in the Safety tab, then allow KA3005P in System Settings › Notifications.

            **The front panel doesn't respond after using the app.** The supply locks its panel while it's controlled over USB. Disconnect in the app; if it stays locked, unplug the USB cable.
            """),
    ]
}

/// Help › KA3005P Manual.
final class ManualSelection: ObservableObject {
    @Published var topic: String? = Manual.topics.first?.id
}

struct ManualView: View {
    @StateObject private var selection = ManualSelection()

    var body: some View {
        NavigationSplitView {
            List(Manual.topics, selection: $selection.topic) { t in
                Label(t.title, systemImage: t.symbol).tag(t.id)
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220)
        } detail: {
            if let t = Manual.topics.first(where: { $0.id == selection.topic }) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Label(t.title, systemImage: t.symbol)
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(Brand.blue)
                        ForEach(Array(t.body.components(separatedBy: "\n\n").enumerated()), id: \.offset) { _, para in
                            Text(markdown(para)).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: 640, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(minWidth: 720, minHeight: 480)
        .tint(Brand.blue)
    }

    private func markdown(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}

// MARK: - Safety notice

/// Before first use: "I understand" or Quit. From Help › Safety Notice afterwards: Close.
struct SafetyNoticeView: View {
    @ObservedObject var s: AppSettings
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.title)
                    .foregroundStyle(.orange)
                Text(SafetyNotice.title).font(.title2.weight(.semibold))
                Spacer()
                VMATLockup(height: 16)
            }
            Text("Please read this before you use KA3005P Control.")
                .foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(SafetyNotice.points, id: \.self) { p in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("•")
                            Text((try? AttributedString(markdown: p)) ?? AttributedString(p))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.trailing, 8)
            }
            HStack {
                if s.noticeAccepted {
                    Spacer()
                    Button("Close", action: close).keyboardShortcut(.defaultAction)
                } else {
                    Button("Quit") { NSApp.terminate(nil) }
                    Spacer()
                    Button("I understand") {
                        s.noticeAccepted = true
                        close()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(22)
        .frame(width: 560, height: 600)
        .tint(Brand.blue)
    }
}
