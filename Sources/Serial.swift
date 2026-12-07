// Serial transport and KA3005P wire protocol.
//
// Same protocol as ka3005p.py: 9600 8N1, no command terminator, fixed-length
// replies, a stray trailing byte on some replies, and the firmware needs a
// short gap between commands.

import Foundation

enum PSUError: LocalizedError {
    case open(String, Int32)
    case io(String)
    case timeout(String)
    case notKorad(String)

    var errorDescription: String? {
        switch self {
        case let .open(path, err):
            let hint = err == EBUSY ? " (in use by another program)" : ""
            return "Can't open \(path): \(String(cString: strerror(err)))\(hint)"
        case let .io(msg): return msg
        case let .timeout(cmd): return "No reply to \(cmd)"
        case let .notKorad(idn): return "Not a Korad supply (replied \"\(idn)\")"
        }
    }
}

final class SerialPort {
    private static let TIOCEXCL: UInt = 0x2000_740D

    private let fd: Int32

    init(path: String) throws {
        fd = open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        if fd < 0 { throw PSUError.open(path, errno) }
        // Exclusive access: a second opener (CLI, MCP server) gets EBUSY instead of garbling the wire.
        _ = ioctl(fd, SerialPort.TIOCEXCL)
        var t = termios()
        tcgetattr(fd, &t)
        cfmakeraw(&t)
        cfsetspeed(&t, speed_t(B9600))
        t.c_cflag |= tcflag_t(CLOCAL | CREAD)
        if tcsetattr(fd, TCSANOW, &t) != 0 {
            let err = errno
            close(fd)
            throw PSUError.open(path, err)
        }
    }

    deinit { close(fd) }

    /// Waits up to `timeout` seconds for input; throws if the device went away.
    private func readable(_ timeout: Double) throws -> Bool {
        var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let r = poll(&p, 1, Int32(max(0, timeout) * 1000))
        if r < 0 { if errno == EINTR { return false }; throw PSUError.io("poll failed (\(errno))") }
        if p.revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0 { throw PSUError.io("Device disconnected") }
        return r > 0
    }

    private func readChunk() throws -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: 256)
        let n = Darwin.read(fd, &buf, buf.count)
        if n < 0 { if errno == EAGAIN { return [] }; throw PSUError.io("read failed (\(errno))") }
        if n == 0 { throw PSUError.io("Device disconnected") }
        return Array(buf[0..<n])
    }

    func flushInput() { tcflush(fd, TCIFLUSH) }

    /// Discards input until the line has been quiet for `idle` seconds.
    func drain(idle: Double = 0.05) throws {
        while try readable(idle) { _ = try readChunk() }
    }

    func write(_ s: String) throws {
        let bytes = Array(s.utf8)
        let n = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        if n != bytes.count { throw PSUError.io("write failed (\(errno))") }
    }

    /// Reads `length` bytes, or (if nil) until the line goes quiet.
    func read(length: Int?, timeout: Double) throws -> [UInt8] {
        var out: [UInt8] = []
        let deadline = Date().addingTimeInterval(timeout)
        while length == nil || out.count < length! {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { break }
            guard try readable(out.isEmpty || length != nil ? remaining : min(remaining, 0.1)) else { break }
            out += try readChunk()
        }
        return out
    }
}

struct Reading {
    var vset: Double?
    var iset: Double?
    var vout: Double
    var iout: Double
    var status: UInt8
}

/// What the app asks of a supply: the real one over its serial port, or the simulated one of
/// demo mode (Simulator.swift). Called on the serial queue only.
protocol PSUDevice: AnyObject {
    func identify() throws -> String
    func measure() throws -> Reading
    func measure(stepping volts: () -> Double) throws -> Reading
    func readAll() throws -> Reading
    func setpoints() throws -> (Double, Double)
    func setVoltage(_ v: Double) throws
    func setCurrent(_ a: Double) throws
    func setOutput(_ on: Bool) throws
    func setOVP(_ on: Bool) throws
    func setOCP(_ on: Bool) throws
    func recall(_ slot: Int) throws
    func save(_ slot: Int) throws
}

final class KA3005P: PSUDevice {
    static let maxVolts = 30.0
    static let maxAmps = 5.0  // rated maximum (the firmware would accept up to 5.100 A)

    private let port: SerialPort

    init(path: String) throws {
        port = try SerialPort(path: path)
        try port.drain()
    }

    private func send(_ cmd: String) throws {
        try port.write(cmd)
        usleep(50_000)  // firmware drops back-to-back commands
    }

    /// `numeric`: the reply must start with a digit, so a late stray byte from the
    /// previous reply can be skipped instead of corrupting this one.
    private func query(_ cmd: String, length: Int? = nil, numeric: Bool = false) throws -> [UInt8] {
        port.flushInput()
        try port.write(cmd)
        var reply = try port.read(length: length, timeout: 0.5)
        if numeric, let length {
            var skipped = 0
            while let first = reply.first, !(0x30...0x39).contains(first), skipped < 2 {
                reply.removeFirst()
                reply += try port.read(length: length - reply.count, timeout: 0.2)
                skipped += 1
            }
        }
        // Stray trailing byte ("0.050K"): on a KA3005P V2.0 only ISET1? sends one, about
        // 1 ms after the ~29 ms reply, so 10 ms of quiet is ample and keeps the poll rate up.
        try port.drain(idle: 0.01)
        if let length, reply.count < length { throw PSUError.timeout(cmd) }
        return length.map { Array(reply.prefix($0)) } ?? reply
    }

    private func number(_ cmd: String) throws -> Double {
        let s = String(decoding: try query(cmd, length: 5, numeric: true), as: UTF8.self)
        guard let v = Double(s) else { throw PSUError.io("Bad reply to \(cmd): \(s)") }
        return v
    }

    func identify() throws -> String {
        String(decoding: try query("*IDN?"), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
    }

    func measure() throws -> Reading {
        Reading(vout: try number("VOUT1?"), iout: try number("IOUT1?"),
                status: try query("STATUS?", length: 1)[0])
    }

    /// A reading with a voltage step sent before each of its three queries, so a ramp keeps
    /// stepping evenly (~95 ms apart) instead of pausing while it's read. `volts` gives each step.
    func measure(stepping volts: () -> Double) throws -> Reading {
        var v = volts()
        try setVoltage(v)
        let vout = try number("VOUT1?")
        v = volts()
        try setVoltage(v)
        let iout = try number("IOUT1?")
        v = volts()
        try setVoltage(v)
        let status = try query("STATUS?", length: 1)[0]
        return Reading(vset: v, vout: vout, iout: iout, status: status)
    }

    func readAll() throws -> Reading {
        var r = try measure()
        (r.vset, r.iset) = try setpoints()
        return r
    }

    func setpoints() throws -> (Double, Double) {
        (try number("VSET1?"), try number("ISET1?"))
    }

    func setVoltage(_ v: Double) throws { try send(String(format: "VSET1:%05.2f", v)) }
    func setCurrent(_ a: Double) throws { try send(String(format: "ISET1:%05.3f", a)) }
    func setOutput(_ on: Bool) throws { try send(on ? "OUT1" : "OUT0") }
    func setOVP(_ on: Bool) throws { try send(on ? "OVP1" : "OVP0") }
    func setOCP(_ on: Bool) throws { try send(on ? "OCP1" : "OCP0") }
    func recall(_ slot: Int) throws { try send("RCL\(slot)") }
    func save(_ slot: Int) throws { try send("SAV\(slot)") }
}
