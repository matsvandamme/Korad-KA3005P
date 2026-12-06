// Soft start / soft end voltage ramps, and naming the USB device behind a serial port.

import Foundation
import IOKit
import IOKit.serial

/// A voltage ramp in progress. Time-based, so the step rate doesn't change its length.
struct Ramp {
    let id = UUID()
    let up: Bool
    private(set) var from: Double
    private(set) var to: Double
    /// The setpoint to put back once the output is off (soft end, or a ramp cut short).
    private(set) var restore: Double
    private(set) var start = Date()
    /// False until the output is on (soft start): no steps are sent before then.
    private(set) var started: Bool
    let seconds: Double

    init(up: Bool, from: Double, to: Double, restore: Double, seconds: Double, started: Bool = true) {
        self.up = up
        self.started = started
        self.from = from
        self.to = to
        self.restore = restore
        self.seconds = seconds.clamped(to: PSUModel.rampSeconds)
    }

    var end: Date { start.addingTimeInterval(seconds) }

    func volts(at t: Date) -> Double {
        let f = min(max(t.timeIntervalSince(start) / seconds, 0), 1)
        return from + (to - from) * f
    }

    /// Starts the clock once the output is actually on.
    mutating func begin() {
        start = Date()
        started = true
    }

    /// A new setpoint during soft start: keep the end time and head straight from where the
    /// ramp is now to the new voltage (`from` is moved so the line passes through both).
    mutating func retarget(_ volts: Double) {
        let now = Date()
        let current = self.volts(at: now)
        let f = min(max(now.timeIntervalSince(start) / seconds, 0), 1)
        to = volts
        restore = volts
        from = f < 0.999 ? (current - volts * f) / (1 - f) : volts
    }
}

extension Comparable {
    func clamped(to r: ClosedRange<Self>) -> Self { min(max(self, r.lowerBound), r.upperBound) }
}

/// Vendor and product name of the USB device behind a serial port, e.g.
/// "Espressif USB JTAG/serial debug unit"; nil if it isn't found.
func usbDeviceName(_ path: String) -> String? {
    var iter: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(kIOSerialBSDServiceValue), &iter) == KERN_SUCCESS
    else { return nil }
    defer { IOObjectRelease(iter) }
    while case let service = IOIteratorNext(iter), service != 0 {
        defer { IOObjectRelease(service) }
        let callout = IORegistryEntryCreateCFProperty(service, kIOCalloutDeviceKey as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String
        guard callout == path else { continue }
        // Climb to the USB device itself and read both names there: a device without a vendor
        // name (the Korad has none) mustn't pick up its hub's.
        var entry = service
        IOObjectRetain(entry)
        while entry != 0 {
            if let product = property(entry, "USB Product Name") {
                let vendor = property(entry, "USB Vendor Name")
                IOObjectRelease(entry)
                return [vendor, product].compactMap { $0 }.joined(separator: " ")
            }
            var up: io_registry_entry_t = 0
            let kr = IORegistryEntryGetParentEntry(entry, kIOServicePlane, &up)
            IOObjectRelease(entry)
            entry = kr == KERN_SUCCESS ? up : 0
        }
        return nil
    }
    return nil
}

private func property(_ entry: io_registry_entry_t, _ key: String) -> String? {
    IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
}
