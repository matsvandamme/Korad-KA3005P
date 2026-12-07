// One reading as kept in the chart history: 40 bytes of plain data, so a day of readings is
// about 23 MB and can be copied or written to disk as it is. Foundation only, so the tests can
// compile it alone.

import Foundation

struct Sample: Equatable {
    struct Flags: OptionSet {
        let rawValue: UInt8
        /// The output was on.
        static let on = Flags(rawValue: 1)
        /// The supply was limiting the current (CC); otherwise it held the voltage (CV).
        static let cc = Flags(rawValue: 2)
        /// No reading came just before this one: the supply was connected, the app was started,
        /// or readings stopped for a while. A chart line breaks here.
        static let gapBefore = Flags(rawValue: 4)
        /// The Ah and Wh totals were reset before this reading.
        static let totalsReset = Flags(rawValue: 8)
    }

    /// Seconds since 1970.
    var time: Double
    /// The running charge and energy totals at this reading.
    var ah: Double
    var wh: Double
    // The supply reports hundredths of a volt and thousandths of an amp, so these are exact.
    private var centivolts: UInt16
    private var milliamps: UInt16
    private var setCentivolts: UInt16
    private var setMilliamps: UInt16
    var flags: Flags

    init(t: Date, v: Double, i: Double, vset: Double = 0, iset: Double = 0, on: Bool, cc: Bool = false,
         ah: Double = 0, wh: Double = 0, flags: Flags = []) {
        time = t.timeIntervalSince1970
        centivolts = Self.pack(v, 100)
        milliamps = Self.pack(i, 1000)
        setCentivolts = Self.pack(vset, 100)
        setMilliamps = Self.pack(iset, 1000)
        self.ah = ah
        self.wh = wh
        var f = flags
        if on { f.insert(.on) }
        if on, cc { f.insert(.cc) }
        self.flags = f
    }

    private static func pack(_ x: Double, _ scale: Double) -> UInt16 {
        UInt16(min(max((x * scale).rounded(), 0), Double(UInt16.max)))
    }

    var t: Date { Date(timeIntervalSince1970: time) }
    var v: Double { Double(centivolts) / 100 }
    var i: Double { Double(milliamps) / 1000 }
    var p: Double { v * i }
    /// The setpoints at the time of the reading.
    var vset: Double { Double(setCentivolts) / 100 }
    var iset: Double { Double(setMilliamps) / 1000 }
    var on: Bool { flags.contains(.on) }
    /// "CV", "CC" or "OFF".
    var mode: String { on ? (flags.contains(.cc) ? "CC" : "CV") : "OFF" }

    // MARK: On disk

    /// A reading as stored in a history file: 40 bytes, little-endian, in a fixed order that
    /// doesn't depend on how the compiler lays the struct out in memory.
    static let recordSize = 40

    /// Writes the record at `p`, which must have room for `recordSize` bytes.
    func encode(to p: UnsafeMutableRawPointer) {
        p.storeBytes(of: time.bitPattern.littleEndian, toByteOffset: 0, as: UInt64.self)
        p.storeBytes(of: ah.bitPattern.littleEndian, toByteOffset: 8, as: UInt64.self)
        p.storeBytes(of: wh.bitPattern.littleEndian, toByteOffset: 16, as: UInt64.self)
        p.storeBytes(of: centivolts.littleEndian, toByteOffset: 24, as: UInt16.self)
        p.storeBytes(of: milliamps.littleEndian, toByteOffset: 26, as: UInt16.self)
        p.storeBytes(of: setCentivolts.littleEndian, toByteOffset: 28, as: UInt16.self)
        p.storeBytes(of: setMilliamps.littleEndian, toByteOffset: 30, as: UInt16.self)
        p.storeBytes(of: UInt64(flags.rawValue).littleEndian, toByteOffset: 32, as: UInt64.self)  // flags, then seven spare bytes
    }

    /// Reads a record from `recordSize` bytes at `p`; nil if they can't be a reading.
    init?(decoding p: UnsafeRawPointer) {
        func u64(_ offset: Int) -> UInt64 { UInt64(littleEndian: p.loadUnaligned(fromByteOffset: offset, as: UInt64.self)) }
        func u16(_ offset: Int) -> UInt16 { UInt16(littleEndian: p.loadUnaligned(fromByteOffset: offset, as: UInt16.self)) }
        time = Double(bitPattern: u64(0))
        ah = Double(bitPattern: u64(8))
        wh = Double(bitPattern: u64(16))
        centivolts = u16(24)
        milliamps = u16(26)
        setCentivolts = u16(28)
        setMilliamps = u16(30)
        flags = Flags(rawValue: UInt8(truncatingIfNeeded: u64(32)))
        guard time.isFinite, time > 0, ah.isFinite, wh.isFinite, ah >= 0, wh >= 0 else { return nil }
    }
}
