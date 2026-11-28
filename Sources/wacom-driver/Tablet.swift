// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import IOKit.hid
import IOKit.pwr_mgt

let wacomVendorID = 0x056A

struct Model {
    let name: String
    let maxX: Double
    let maxY: Double
    let maxPressure: Double
}

/// The 2015 Intuos family ("INTUOSHT2" in the Linux wacom driver), which all share one
/// protocol. Only 0x033B has been tested.
let models: [Int: Model] = [
    0x033B: Model(name: "Intuos Draw S (CTL-490)", maxX: 15200, maxY: 9500, maxPressure: 2047),
    0x033C: Model(name: "Intuos Art S (CTH-490)", maxX: 15200, maxY: 9500, maxPressure: 2047),
    0x033D: Model(name: "Intuos Draw M (CTL-690)", maxX: 21600, maxY: 13500, maxPressure: 2047),
    0x033E: Model(name: "Intuos Art M (CTH-690)", maxX: 21600, maxY: 13500, maxPressure: 2047),
]

/// Width over height of the active area; the same for every model above.
let tabletAspect = 1.6

enum PenEvent {
    case enter(eraser: Bool, toolID: Int, serial: Int)
    case leave
    /// x, y and pressure are normalised to 0–1; x and y originate at the top-left corner.
    case sample(x: Double, y: Double, pressure: Double, lower: Bool, upper: Bool)
}

/// Finds the tablet, switches it out of mouse emulation and decodes its reports.
final class Tablet {
    var onPen: (PenEvent) -> Void = { _ in }
    /// Bitmask of the ExpressKeys currently held.
    var onKeys: (UInt8) -> Void = { _ in }
    /// The model's name when a tablet connects, nil when it is unplugged.
    var onConnection: (String?) -> Void = { _ in }
    var dump = false
    /// Whether to take the tablet out of mouse emulation. The settings window only listens:
    /// switching from there would kill the pen while the driver is still waiting for
    /// Accessibility, which is exactly when the person needs it to click through System Settings.
    var switchMode = true

    static let expressKeyCount = 4

    private enum Interface { case pen, pad }
    private struct Device {
        let model: Model
        let interface: Interface
    }

    private let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    // Keyed per interface, so two tablets of different sizes are each scaled by their own model.
    private var devices: [IOHIDDevice: Device] = [:]
    /// The last position reported with the tip down, to lift it if the pen leaves too fast to send
    /// a sample at zero pressure.
    private var lastSample: (x: Double, y: Double, lower: Bool, upper: Bool)?
    private var rootPort: io_connect_t = 0

    // Interface 0 carries the pen, interface 1 the ExpressKeys (and touch on CTH models).
    private static let penUsagePage = 0xFF0D
    private static let padUsagePage = 0xFF00
    // Feature report 2 selects the mode: 2 sends pen reports instead of emulating a mouse.
    // Reading the report back does not return the mode, so there is nothing to restore on
    // exit; the tablet goes back to mouse emulation when it is replugged.
    private static let penMode: [UInt8] = [2, 2]
    private static let modeSwitchAttempts = 5

    func start() {
        let matching = [Tablet.penUsagePage, Tablet.padUsagePage].map {
            [kIOHIDVendorIDKey: wacomVendorID, kIOHIDPrimaryUsagePageKey: $0]
        }
        IOHIDManagerSetDeviceMatchingMultiple(manager, matching as CFArray)

        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, _, _, device in
            Unmanaged<Tablet>.fromOpaque(context!).takeUnretainedValue().attached(device)
        }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, _, _, device in
            Unmanaged<Tablet>.fromOpaque(context!).takeUnretainedValue().removed(device)
        }, context)
        IOHIDManagerRegisterInputReportCallback(manager, { context, _, sender, _, _, report, length in
            guard let sender else { return }
            let device = Unmanaged<IOHIDDevice>.fromOpaque(sender).takeUnretainedValue()
            Unmanaged<Tablet>.fromOpaque(context!).takeUnretainedValue()
                .received(device, UnsafeBufferPointer(start: report, count: length))
        }, context)

        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        let result = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        if result != kIOReturnSuccess {
            print("Could not open every Wacom interface (\(hex(result))). Is another tablet driver holding it?")
        }
        if switchMode { watchSleep() }
    }

    /// The tablet can drop back to mouse emulation across sleep without macOS reporting it as
    /// unplugged; Linux switches the mode again on every resume for the same reason.
    private func watchSleep() {
        var port: IONotificationPortRef?
        var notifier: io_object_t = 0
        let context = Unmanaged.passUnretained(self).toOpaque()
        rootPort = IORegisterForSystemPower(context, &port, { context, _, message, argument in
            let tablet = Unmanaged<Tablet>.fromOpaque(context!).takeUnretainedValue()
            switch message {
            case Tablet.canSystemSleep, Tablet.systemWillSleep:
                IOAllowPowerChange(tablet.rootPort, Int(bitPattern: argument))
            case Tablet.systemHasPoweredOn:
                // Give USB a moment to come back; a tablet that re-enumerates goes through attached().
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { tablet.resumed() }
            default:
                break
            }
        }, &notifier)
        guard rootPort != 0, let port else {
            print("Could not watch for sleep; replug the tablet if the pen stops working after waking.")
            return
        }
        IONotificationPortSetDispatchQueue(port, .main)
    }

    // iokit_common_msg() values, which Swift does not import.
    private static let canSystemSleep: natural_t = 0xE000_0270
    private static let systemWillSleep: natural_t = 0xE000_0280
    private static let systemHasPoweredOn: natural_t = 0xE000_0300

    private func resumed() {
        for (device, entry) in devices where entry.interface == .pen {
            switchToPenMode(device, entry.model, attempt: 1)
        }
    }

    private func attached(_ device: IOHIDDevice) {
        let productID = IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? Int ?? 0
        guard let model = models[productID] else {
            print("Unsupported Wacom device \(hex(productID)), ignoring it.")
            return
        }
        let interface: Interface
        switch IOHIDDeviceGetProperty(device, kIOHIDPrimaryUsagePageKey as CFString) as? Int {
        case Tablet.penUsagePage: interface = .pen
        case Tablet.padUsagePage: interface = .pad
        default: return
        }
        devices[device] = Device(model: model, interface: interface)
        guard interface == .pen else { return }

        if switchMode {
            switchToPenMode(device, model, attempt: 1)
        } else {
            onConnection(model.name)
        }
    }

    /// Linux retries the mode switch too: right after enumeration the tablet does not always
    /// take it.
    private func switchToPenMode(_ device: IOHIDDevice, _ model: Model, attempt: Int) {
        guard devices[device] != nil else { return }
        let mode = Tablet.penMode
        let result = IOHIDDeviceSetReport(device, kIOHIDReportTypeFeature, CFIndex(mode[0]), mode, mode.count)
        if result == kIOReturnSuccess {
            print("\(model.name) connected.")
            onConnection(model.name)
        } else if attempt < Tablet.modeSwitchAttempts {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2 * Double(attempt)) { [weak self] in
                self?.switchToPenMode(device, model, attempt: attempt + 1)
            }
        } else {
            print("Could not switch the tablet to pen mode (\(hex(result))). Replug it to try again.")
        }
    }

    private func removed(_ device: IOHIDDevice) {
        guard let removed = devices.removeValue(forKey: device) else { return }
        guard removed.interface == .pen else { return }
        lastSample = nil
        onPen(.leave)
        onKeys(0)
        let remaining = devices.values.first { $0.interface == .pen }
        onConnection(remaining?.model.name)
        print("Tablet disconnected.")
    }

    private func received(_ device: IOHIDDevice, _ report: UnsafeBufferPointer<UInt8>) {
        guard let entry = devices[device], let id = report.first else { return }
        if dump {
            print(report.map { String(format: "%02x", $0) }.joined(separator: " "))
        }
        switch (entry.interface, id, report.count) {
        case (.pen, 0x10, 10...): penReport(report, entry.model)
        case (.pad, 0x02, 64...): padReport(report)
        default: break
        }
    }

    // Same layout as wacom_intuos_inout / wacom_intuos_general in the Linux driver.
    private func penReport(_ d: UnsafeBufferPointer<UInt8>, _ model: Model) {
        let status = d[1]
        if status & 0xFC == 0xC0 {
            let toolID = Int(d[2]) << 4 | Int(d[3]) >> 4 | Int(d[7] & 0x0F) << 16 | Int(d[8] & 0xF0) << 8
            let serial = Int(d[3] & 0x0F) << 28 | Int(d[4]) << 20 | Int(d[5]) << 12 | Int(d[6]) << 4 | Int(d[7]) >> 4
            // Every Wacom eraser ID has this bit set and no pen tip does.
            onPen(.enter(eraser: toolID & 0x008 != 0, toolID: toolID, serial: serial))
        } else if status & 0xFE == 0x80 {
            lastSample = nil
            onPen(.leave)
        } else if status & 0xFE == 0x20 {
            // In range but too far away to report a position. Linux lifts the tip here ("in range
            // while exiting"): a fast flick can skip the sample at zero pressure, and the button
            // would otherwise stay down until the pen comes back somewhere else.
            if let last = lastSample {
                lastSample = nil
                onPen(.sample(x: last.x, y: last.y, pressure: 0, lower: last.lower, upper: last.upper))
            }
        } else if (status >> 1) & 0x0F <= 3 {
            let x = (Int(d[2]) << 8 | Int(d[3])) << 1 | Int(d[9] >> 1) & 1
            let y = (Int(d[4]) << 8 | Int(d[5])) << 1 | Int(d[9]) & 1
            let pressure = Int(d[6]) << 3 | Int(d[7] & 0xC0) >> 5 | Int(status & 1)
            let sample = (x: min(Double(x) / model.maxX, 1), y: min(Double(y) / model.maxY, 1),
                          lower: status & 0x02 != 0, upper: status & 0x04 != 0)
            lastSample = pressure > 0 ? sample : nil
            onPen(.sample(x: sample.x, y: sample.y, pressure: min(Double(pressure) / model.maxPressure, 1),
                          lower: sample.lower, upper: sample.upper))
        }
    }

    // Up to seven 8-byte messages; message 128 carries the ExpressKey state.
    private func padReport(_ d: UnsafeBufferPointer<UInt8>) {
        for i in 0..<Int(d[1] & 0x07) where d[2 + i * 8] == 128 {
            onKeys(d[3 + i * 8] & 0x0F)
        }
    }
}

func hex<T: BinaryInteger>(_ value: T) -> String {
    "0x" + String(UInt32(truncatingIfNeeded: value), radix: 16)
}
