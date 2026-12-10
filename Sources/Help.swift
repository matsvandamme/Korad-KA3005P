// In-app manual (Help › KA3005P Help). The first-run tour is in Tour.swift.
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
    ]
    /// Kept out of the first-run notice (Apple: no licensing details in onboarding); shown in
    /// the manual, the About window (Resources/Credits.html) and the README.
    static let legal = "KA3005P is provided as is, without warranty of any kind, under the MIT License. Korad is a trademark of its owner; this project isn't affiliated with or endorsed by Korad."
}

enum Manual {
    static let topics: [ManualTopic] = [
        ManualTopic(id: "notice", title: SafetyNotice.title, symbol: "exclamationmark.triangle",
                    body: (SafetyNotice.points + [SafetyNotice.legal]).joined(separator: "\n\n")),
        ManualTopic(id: "start", title: "Getting started", symbol: "play.circle", body: """
            1. Connect the KA3005P to your Mac with its USB cable and switch it on. No driver is needed.
            2. Open KA3005P. It finds the supply and connects by itself; the supply's name appears in the toolbar, at the top left, with a green dot.

            **The window.** The controls are on the left, the charts in the middle, and one tool at a time in the panel on the right: **Measure**, **Sequence**, **Charger**, **Memories** or **Safety**, chosen at the top of the panel. The two buttons at the ends of the toolbar hide and show the controls and the tool panel; the charts are always there. Messages from the app appear in a line under the charts.

            The app connects whenever the supply is plugged in, and reconnects by itself if the USB link drops. It only opens a port that belongs to a KA3005P, so other USB devices are left alone.

            **No supply at hand?** Click **Try Demo Mode** (or choose **Supply › Demo Mode**) to use the app with a simulated supply. A **Demo** badge shows while it is on, and you can choose what the simulated supply is connected to: a circuit board, a resistor, a Li-ion cell, a short circuit or nothing. No real supply is controlled in demo mode, and no notifications or webhooks are sent. Demo mode isn't available while a supply is connected.

            While the app is connected it has exclusive use of the USB port. The command-line tool and the MCP server then send their commands through the app, so the app's limits also apply to them.

            Closing the window doesn't quit the app; it keeps running in the menu bar. To quit, choose **KA3005P › Quit KA3005P** or click **Quit** in the menu bar panel.
            """),
        ManualTopic(id: "panel", title: "Setting voltage and current", symbol: "slider.horizontal.3", body: """
            **To set a value**, type it in the Voltage or Current field and press Return, or click **Set**. Nothing changes while you type; Esc forgets what you typed. You can use a decimal point or comma.

            **Nothing is sent to the supply while you type**, anywhere in the app. Setpoints apply on Return or Set, the Safety limits on **Apply Changes**, and the menu bar panel's fields on Return. The other fields (sequence steps, charger settings, the memory editor) only fill in a form: they take effect when you click that form's button, such as **Run Sequence** or **Start Charging**.

            **Quick buttons** set common values with one click. **Max** sets the soft limit; for voltage this only works while the output is off.

            **To switch the output on**, set the current limit first, then click **OUTPUT**, or **Output** in the toolbar. To switch it off, click it again, or press ⌘. (Command-period) to switch off at once. Switching the output on has no keyboard shortcut, so a slip of the finger can't power what's connected.

            **Undo.** **Edit › Undo** (⌘Z) puts the previous voltage or current setpoint back. It never switches the output, and while the output is on it won't raise the voltage or the current limit.

            **CV and CC.** In constant voltage (CV) the supply holds the set voltage. In constant current (CC) it limits the current and the voltage drops. The readout that is in control has a coloured outline.

            **OVP and OCP.** With over-voltage or over-current protection on, the supply switches its output off when the limit is exceeded, instead of regulating. The supply can't report these settings, so the app sends your choice each time it connects.
            """),
        ManualTopic(id: "soft", title: "Soft start and soft end", symbol: "chart.line.uptrend.xyaxis", body: """
            **Soft start** raises the voltage from 0 to the setpoint over 0.2–60 seconds when the output switches on. Use it to limit the inrush current into capacitive loads.

            **Soft end** lowers the voltage to 0 before the output switches off, then restores the setpoint.

            Turn them on below the OVP and OCP buttons, or in the **Supply** menu. During a ramp, readings and cut-offs continue. Clicking **OUTPUT**, pressing ⌘. or a cut-off switches the output off at once.

            Neither can be used with OVP: the supply would trip during the ramp. With OVP on, soft start is refused and soft end is skipped.
            """),
        ManualTopic(id: "memories", title: "Memories", symbol: "memorychip", body: """
            The supply stores five voltage and current pairs, M1 to M5.

            - **Recall:** click M1–M5, or choose **Supply › Recall M1**–**M5** (⌘1–⌘5). The output must be off.
            - **Save:** right-click M1–M5 and choose **Save Current Setpoints**.
            - **View and edit:** show **Memories** in the tool panel and click **Read from Supply**. Edit the values and click **Save to M1**–**M5**. Every save is read back to check it.

            The supply can only show a memory by recalling it, so reading and saving need the output off. Your setpoints are restored afterwards.
            """),
        ManualTopic(id: "sequence", title: "Sequences", symbol: "list.number", body: """
            A sequence is a list of steps, each with a voltage, current, duration and output state.

            1. Show **Sequence** in the tool panel (⌥⌘2).
            2. Click **Add Step** for each step, or use the ramp generator to add one step per voltage.
            3. Choose **Loop** and **Output off at end** if needed.
            4. Click **Run Sequence**.

            Each step starts within a few hundredths of a second of its scheduled time. **Stop** ends the sequence and switches the output off.
            """),
        ManualTopic(id: "charger", title: "Battery charger", symbol: "battery.75percent", body: """
            The charger uses constant current, then constant voltage, and stops when the current falls below the end current. It supports Li-ion/LiPo, LiFePO4 and lead-acid, 1–12 cells in series.

            1. Show **Charger** in the tool panel (⌥⌘3) and choose the chemistry and number of cells.
            2. Enter the capacity in mAh and choose a charge rate. The charge current, end current and time limit are filled in; check them against the battery's datasheet.
            3. Read the checklist in the panel, connect the battery with the output off, and click **Start Charging**.

            **Checks.** Lithium cells below 2.5 V per cell (LiFePO4: 2.0 V) are refused as over-discharged. Deeply discharged cells are pre-charged at a low current first. The time limit always applies.

            **Storage.** Li-ion/LiPo can be charged to 3.80 V per cell for storage. A cell above that level is left as it is, because the supply can't discharge it.

            **Not supported.** Multi-cell lithium packs aren't balanced; use a balance charger. NiMH and NiCd need a different end-of-charge method.

            Stay with the battery while it charges.
            """),
        ManualTopic(id: "safety", title: "Limits and cut-offs", symbol: "shield.lefthalf.filled", body: """
            **Soft limits** set a maximum voltage and current. Nothing in the app, the API or the MCP server can set a higher value. If the front panel is used to go above them, the output is switched off.

            **Cut-offs** switch the output off:
            - after a set time,
            - when the current stays above a threshold for a set time,
            - when a charge (Ah) or energy (Wh) total is reached. Totals count from the last **Reset** below the output button.

            Changes in the **Safety** panel take effect when you click **Apply Changes** or press Return. **Revert** discards them.
            """),
        ManualTopic(id: "logging", title: "Charts and logging", symbol: "chart.xyaxis.line", body: """
            The charts show voltage, current and power, and are always in view. The toolbar has the time range (1 min to 2 h), **Go Live** and **Zoom to Fit**. While the charts are **live**, the right edge is now and new readings scroll in; the marks count back from now.

            - **Look back:** drag a chart to the right, swipe on a trackpad (or Shift-scroll), or press ←. The view stops following and the marks show clock times. → moves forward again.
            - **Zoom:** pinch, or ⌘-scroll, around the pointer, or press ⌘+ and ⌘−. 1 min, 5 min, 30 min and 2 h set the width; **Zoom to Fit** shows everything recorded so far.
            - **Back to live:** click **Go Live**, press End, or double-click a chart.
            - **Details:** hover over a chart for the time, values, mode and totals at that moment.
            - **Keys:** ←, → and End work while the charts have the focus. Click a chart first if they don't respond (after typing in a field, for example). The **Timeline** menu has the same commands, and everything else you can do on a chart with the pointer.
            - **Measure:** see Measuring on the charts.

            **What the charts mark:**

            - **Output on and off:** a thin line on every chart, with a power symbol at its top on the voltage chart (a circle for off).
            - **Current limiting:** a light red band while the supply was limiting the current (CC).
            - **Cut-offs:** a line with a warning triangle.
            - **Breaks:** where there are no readings (the supply was disconnected, or the app wasn't running), the line stops and starts again. It isn't drawn straight across.

            **Vertical scale.** Right-click a chart, or use the **View** menu, to choose how its scale is set: **From Zero** (up to the highest value in view), **Fit to Data** (around the values in view) or **Fixed Range…** (a range you type). While the charts follow live data, a scale grows at once when a value needs it but waits a few seconds before shrinking, so it doesn't jump each time a peak scrolls out of view.

            The lines show the readings averaged over at least half a second, and over longer stretches when zoomed out, which smooths the measurement noise. The hover details, logs and recordings have the exact readings.

            The app keeps the last 24 hours of readings, and saves them on this Mac as they arrive, so they are still there after you quit, update or restart. Where the app wasn't running, the line has a break. **File › Clear History…** (also on a right-click of a chart) removes them from the charts and from disk. The charge and energy totals start from zero each time the app starts.

            To record every reading to a CSV file, choose **File › Start Logging** (⌥⌘L). While a log is being written, **Logging** shows in the toolbar; click it to stop. Files are saved in ~/Library/Application Support/KA3005P/logs (**File › Show Logs in Finder**).

            To keep what the charts hold as a file, or to look at a log again, see Recordings. A log and a recording have the same columns: time, elapsed seconds, the setpoints, volts, amps, watts, mode, the Ah and Wh totals, and the energy in joules.
            """),
        ManualTopic(id: "measure", title: "Measuring on the charts", symbol: "ruler", body: """
            **To measure a stretch of time**, hold Shift and drag across a chart. Or click **Measure** (the ruler) in the toolbar; a plain drag then selects, until you click it again. The stretch is shaded on every chart, and each chart shows the lowest, average and highest value in it. The voltage chart also shows how long it is, the current chart the charge (Ah) and the power chart the energy (Wh and joules) delivered in it.

            The charts stop following the newest readings when you start to select, so what you measure doesn't move. Click **Go Live** to follow again; the selection stays where it is.

            - **Adjust:** drag either edge of the selection.
            - **Everything in view:** **Timeline › Measure Visible Range**, or ⌘A while the charts have the focus.
            - **Let go of it:** press Esc, or choose **Timeline › Clear Selection**.
            - **Look closer:** **Zoom to Selection** makes it fill the charts; **Jump to Selection** (⌘J) brings it back into view.

            The **Measure** tool in the panel on the right (⌥⌘1) shows the measurement in full: the times, the duration, and the lowest, average, highest and peak-to-peak voltage, current and power, with the charge, and the energy in watt-hours and joules. Averages are weighted by time, and every figure comes from the exact readings, not from the smoothed lines. Where the stretch includes a break in the readings, the panel says so, and the time without readings isn't counted.

            **Ranges.** Click **Save as Range** to keep a selection. It gets a name you can change, is marked along the bottom of the charts, and stays in the list in the Measure tool. There, the buttons beside a range select it again and show it, copy its measurement, or delete it.

            **Markers.** A marker names a moment. To put one on a chart, click **Add Marker** (the flag) in the toolbar, then click the chart at the moment to mark; the flag stays lit until you do. Click the flag again, or press Esc, if you don't want one after all. Option-clicking a chart does the same in one step.

            - **Mark now:** press ⇧⌘M, or click **Add Marker** in the Measure tool. That marks the right edge of the charts, which is now while they follow the readings (or the moment under the pointer, if it's over a chart).
            - **Move:** drag a marker to another moment.
            - **Delete:** right-click a marker on a chart, or use the list in the Measure tool.

            The Measure tool lists the markers with the readings at each and the time since the one before.

            Markers and ranges are saved with the chart history and go when it does: after 24 hours, or with **File › Clear History…**. Adding, moving and deleting them can be undone (⌘Z).

            **Jump to Time…** (⇧⌘J in the **Timeline** menu) puts a date and time you type in the middle of the charts.

            **Copying.**

            - **Edit › Copy Measurement** copies the measurement as text, in columns that paste into a spreadsheet.
            - **Edit › Copy Charts as Image** copies the charts as a picture, with the selection and markers, and the date and times they span written underneath.
            - While the charts have the focus, ⌘C copies the measurement if a stretch is selected, and otherwise the picture.
            """),
        ManualTopic(id: "recordings", title: "Recordings", symbol: "doc.text", body: """
            A recording is a file with readings in it: a stretch of the chart history that you saved, or a log. It opens in a window of its own, with the same charts and the same measuring tools as the main window.

            **To save a recording**, choose **File › Save Recording…** (⌘S). Everything the charts hold is saved, up to the last 24 hours, with your markers and ranges and the cut-offs in that time.

            **To save only a part**, select the stretch on a chart and choose **File › Export Selection…** (⇧⌘E). With nothing selected, the command is **Export Visible Range…** and saves what the charts show.

            **To open a recording or a log**, choose **File › Open…** (⌘O), pick it from **File › Open Recent**, or drag the file onto the charts or onto the app's icon in the Dock. In Finder, **Open With › KA3005P** works too; the app doesn't make itself the default for CSV files. **File › Show Logs in Finder** shows where the logs are.

            **In a recording's window** you can do what you do on the live charts: drag or swipe through it, zoom, hover for the exact values, measure a stretch, add markers and ranges, and copy a measurement or the charts as a picture. The **Timeline**, **Edit** and **File** menus act on the window in front. The line under the charts says how many readings the recording has and when it starts and ends. There is no Go Live: nothing arrives in a recording.

            **The files.** A recording is a CSV file with the same columns as a log, so a spreadsheet opens it too. Markers, ranges and cut-offs are kept in a second, small file beside it with the same name, ending in .notes.json; keep the two together when you move a recording. Markers and ranges you add in a recording's window are saved there as you make them. A log has no such file until you add a marker or a range to it.

            Older exports, with only time, volts, amps and watts, open as well. A file from somewhere else opens if it has time, volts and amps columns; if its readings are more than two seconds apart, the charts show each as a point, with a break between them.
            """),
        ManualTopic(id: "menubar", title: "Menu bar", symbol: "menubar.rectangle", body: """
            While the output is on, the menu bar shows the voltage and current. You can choose watts, volts or an icon instead in Settings.

            - **⚠︎** appears while the supply is limiting the current (except during a charge, where that's expected), and after a cut-off.
            - During a charge or sequence, its progress is shown.

            Click the item to open a panel with the readings, a one-minute chart, setpoints, quick buttons, memories and the **OUTPUT** button. A running charge or sequence can be stopped from the panel.

            **Right-click the item to switch the output off immediately** (skipping soft end), from any app.
            """),
        ManualTopic(id: "settings", title: "Settings", symbol: "gearshape", body: """
            Choose **KA3005P › Settings…** (⌘,) to set:

            - **General:** the **Glass look** (Liquid Glass on the buttons, readouts and chart labels, from macOS 26; turn it off for the look of version 3.2), launch at login, and your own **quick buttons**: type the voltages and currents you use most, separated by spaces.
            - **Menu Bar:** what the menu bar item shows, whether it is shown, and whether the app has a Dock icon.
            - **Notifications:** notifications on this Mac, and a webhook that sends events to a URL (see Webhooks).
            - **Integrations:** setting up AI assistants (MCP), and the local API's address and endpoints.
            - **Updates:** automatic checks, or **Check Now**.
            """),
        ManualTopic(id: "updates", title: "Updates", symbol: "arrow.down.circle", body: """
            Once a day, KA3005P checks GitHub for a newer release. If there is one, the KA3005P menu and the menu bar panel show **Update to** followed by the version number. Choose it to read the release notes and install. You can also choose **KA3005P › Check for Updates…** at any time.

            When you click **Install Update**, the app quits, replaces itself and opens again. It won't install while the output is on.

            Apart from a webhook you set up yourself, the update check is the app's only connection outside your Mac. Turn it off in Settings.
            """),
        ManualTopic(id: "keys", title: "Keyboard shortcuts", symbol: "keyboard", body: """
            - ⌘. — Turn output off immediately (skips soft end)
            - Right-click the menu bar item — the same, from any app
            - ⌘Z — Undo a voltage or current setpoint
            - ⌘1 to ⌘5 — Recall memory M1 to M5
            - ⌥⌘1 to ⌥⌘5 — Show Measure, Sequence, Charger, Memories or Safety in the tool panel
            - ⌃⌘S and ⌥⌘I — Show or hide the controls and the tool panel
            - ← and → — Look back and forward in the charts (click a chart first)
            - End — Go back to live in the charts
            - ⌘+ and ⌘− — Zoom the charts in and out
            - Shift-drag — Measure a stretch of a chart; Esc lets go of it
            - ⌘A — Measure everything in view (click a chart first)
            - ⌘J and ⇧⌘J — Jump to the selection, or to a time you type
            - Option-click — Add a marker at that moment
            - ⇧⌘M — Add a marker now
            - ⌘C — Copy the measurement, or the charts as a picture (click a chart first)
            - ⌘O — Open a recording or a log
            - ⌘S — Save the chart history as a recording
            - ⇧⌘E — Export the selection, or what the charts show
            - ⌥⌘L — Start or stop logging
            - ⌘, — Settings
            - ⌘? — KA3005P Help
            """),
        ManualTopic(id: "scripts", title: "Scripts, MCP and API", symbol: "terminal", body: """
            **Command line.** ka3005p.py controls the supply from Terminal (status, set, on, off, watch and more) and can be used as a Python library.

            **MCP server.** The MCP server included in the app lets AI assistants read and control the supply. To set it up, open **Settings › Integrations** and click **Add** next to Claude Code, Codex, Claude Desktop, Cursor or VS Code, then restart that assistant. **Show Setup** shows the command or configuration entry if you prefer to add it yourself. Existing configuration files are backed up first (with the extension .ka3005p-backup).

            **Local API.** The app serves JSON at http://127.0.0.1:53005, reachable only from this Mac. **Settings › Integrations** lists the endpoints.

            While the app is running, all three go through it and its limits and cut-offs apply. See the README on GitHub for details.
            """),
        ManualTopic(id: "webhooks", title: "Webhooks", symbol: "paperplane", body: """
            A webhook sends supply events to a web address, for example to get a message in Slack, Discord or ntfy, or to trigger an automation in Home Assistant.

            1. Choose **KA3005P › Settings…** and find **Webhook**.
            2. Enter the URL and choose the format: JSON, Slack, Discord or ntfy.
            3. Select **Send events to a webhook** and click **Send Test**.

            Events are sent for cut-offs, current limiting, the output switching off unexpectedly, charge and sequence results, and a lost USB connection. You can also include the output switching on and off. In JSON format, each message includes an event name (such as charge_complete) and the current readings.
            """),
        ManualTopic(id: "accuracy", title: "Accuracy", symbol: "ruler", body: """
            - The supply's current reading shows 0 below about 4 mA and reads up to 3 mA low below 30 mA. Low-current readings and charge and energy totals are affected.
            - At a 0 V setpoint the supply still outputs a few millivolts, enough for about 25 mA into a short circuit.
            - The voltage setting isn't calibrated. For battery charging, check the output voltage once with a multimeter.
            """),
        ManualTopic(id: "trouble", title: "Troubleshooting", symbol: "wrench.and.screwdriver", body: """
            **"Resource busy."** Another program is using the port. Quit it; only one program can use the port at a time.

            **The app doesn't connect.** Check that the supply is switched on and that the USB cable is plugged in at both ends. The app keeps looking and connects as soon as the supply appears.

            **The front panel buttons don't respond.** The supply locks its front panel while it is controlled over USB. To use the front panel, quit KA3005P; if the panel stays locked, unplug the USB cable.

            **No notifications.** Turn them on in **Settings › Notifications**, then allow KA3005P in System Settings › Notifications.
            """),
    ]
}

/// Help › KA3005P Help.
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
                            .foregroundStyle(Brand.accent)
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
        .tint(Brand.accent)
    }

    private func markdown(_ s: String) -> AttributedString {
        // Inline markdown only: show "- " list items as bullets.
        let text = s.components(separatedBy: "\n")
            .map { $0.hasPrefix("- ") ? "•  " + $0.dropFirst(2) : $0 }
            .joined(separator: "\n")
        return (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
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
            Text("Please read this before you use KA3005P.")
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
                    Button("I Understand") {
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
        .tint(Brand.accent)
    }
}
