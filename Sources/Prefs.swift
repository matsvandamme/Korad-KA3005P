// Where settings are kept. Foundation only.

import Foundation

enum Prefs {
    private static let demoSetting = ProcessInfo.processInfo.environment["KA3005P_DEMO"]

    /// KA3005P_DEMO makes the app a test copy: its own settings, logs folder and API port, and
    /// it never looks at the serial ports. So it can run beside the installed app without
    /// touching that app's limits, sequences or log files, or the real supply.
    /// KA3005P_DEMO=1 starts in demo mode; any other value starts with no supply found.
    static let testCopy = demoSetting != nil
    static let startInDemo = demoSetting == "1"
    /// KA3005P_DEMO_LOAD=battery (or board, resistor, short, open): what the simulated supply
    /// starts connected to.
    static let startLoad = ProcessInfo.processInfo.environment["KA3005P_DEMO_LOAD"].flatMap(DemoLoad.init(rawValue:)) ?? .board

    static let store: UserDefaults = testCopy ? (UserDefaults(suiteName: "be.vmat.ka3005p.demo") ?? .standard) : .standard

    /// KA3005P_DEMO_HISTORY=24: a test copy starts with that many hours of made-up readings in
    /// the charts, for measuring how the app copes with a full history.
    static let startHistoryHours = testCopy ? Double(ProcessInfo.processInfo.environment["KA3005P_DEMO_HISTORY"] ?? "") : nil

    /// KA3005P_COUNT_REDRAWS=1 counts how often each main view is redrawn; /status then reports
    /// the counts under "redraws". For checking that views only redraw for what they show.
    static let countRedraws = ProcessInfo.processInfo.environment["KA3005P_COUNT_REDRAWS"] == "1"

    /// A test copy keeps its history on disk only with KA3005P_DEMO_PERSIST=1 (in its own
    /// folder), for testing that.
    static let saveHistory = !testCopy || ProcessInfo.processInfo.environment["KA3005P_DEMO_PERSIST"] == "1"

    /// The folder under Application Support for logs.
    static let supportFolder = testCopy ? "KA3005P-Demo" : "KA3005P"
}
