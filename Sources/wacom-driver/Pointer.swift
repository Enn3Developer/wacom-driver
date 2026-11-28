// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit

/// Turns pen samples into the mouse and tablet events macOS apps expect from a pen tablet.
final class Pointer {
    /// Marks the keystrokes sent for ExpressKeys, so the settings window can tell them from typing.
    static let eventMarker: Int64 = 0x5741_4344

    private enum SideAction: Equatable {
        case button(Int)
        /// Dragging with the switch held scrolls, which a pen-only tablet has no other way to do.
        case scroll
        /// The pen is the eraser while the switch is held. The Intuos pen has no eraser end, and
        /// apps pick the eraser from the tool in proximity, so this swaps the tool they see.
        case eraser
    }

    private var config: Config
    private let source = CGEventSource(stateID: .hidSystemState)
    private var sideActions: [SideAction?] = []
    private var bindings: [KeyBinding?] = []
    private var gamma = 1.0
    private var threshold = 0.02

    private var inProximity = false
    /// Set on entering proximity, so the first sample does not report the whole jump from where
    /// the pen last was as movement.
    private var justEntered = false
    /// The tool the tablet reports.
    private var penTool = (eraser: false, id: 0x802, serial: 0)
    /// The tool apps are told about: the pen's, or its eraser while a switch set to Eraser is held.
    private var tool = (eraser: false, id: 0x802, serial: 0)
    private var bounds = CGRect.zero
    private var position = CGPoint.zero
    /// Indexed like `buttons`: tip, right, middle.
    private var down = [false, false, false]
    private var keysDown: UInt8 = 0
    private var heldFlags: CGEventFlags = []
    private var lastClick = (time: 0.0, position: CGPoint.zero, count: 0)
    /// Where the cursor stays while a side switch scrolls.
    private var scrollAnchor: CGPoint?
    private var scrollRemainder = CGPoint.zero

    private static let buttons: [(down: CGEventType, up: CGEventType, drag: CGEventType, button: CGMouseButton)] = [
        (.leftMouseDown, .leftMouseUp, .leftMouseDragged, .left),
        (.rightMouseDown, .rightMouseUp, .rightMouseDragged, .right),
        (.otherMouseDown, .otherMouseUp, .otherMouseDragged, .center),
    ]
    private static let deviceID: Int64 = 1
    // NX_TABLET_CAPABILITY device ID, buttons and pressure. Absolute X and Y are left out
    // because the events carry only screen positions.
    private static let capabilities: Int64 = 0x0441
    /// How far apart, in points, two taps may land and still count as a double-click.
    private static let doubleClickDistance = 6.0

    init(config: Config) {
        self.config = config
        apply(config)
        // A resolution or arrangement change while the pen hovers would otherwise map it to the
        // old shape until it lifts.
        CGDisplayRegisterReconfigurationCallback({ _, flags, context in
            guard !flags.contains(.beginConfigurationFlag), let context else { return }
            let pointer = Unmanaged<Pointer>.fromOpaque(context).takeUnretainedValue()
            pointer.bounds = pointer.targetBounds()
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    /// Adopts new settings while running.
    func apply(_ config: Config) {
        // Let go of whatever the old bindings hold, or a held Shift or Space outlives them.
        handleKeys(0)
        self.config = config
        sideActions = config.penButtons.map {
            switch $0.lowercased() {
            case "right": .button(1)
            case "middle": .button(2)
            case "scroll": .scroll
            case "eraser": .eraser
            default: nil
            }
        }
        bindings = config.expressKeys.map { spec in
            let binding = KeyBinding(spec)
            if binding == nil, !spec.isEmpty { print("Ignoring ExpressKey \"\(spec)\": not a key combination.") }
            return binding
        }
        // A hand-edited file can hold anything; a negative exponent would send pressure above 1.
        gamma = config.pressureGamma.isFinite ? min(max(config.pressureGamma, 0.1), 10) : 1
        threshold = config.tipThreshold.isFinite ? min(max(config.tipThreshold, 0), 0.95) : 0.02
        // The pen may be over the tablet while its display is being changed.
        bounds = targetBounds()
    }

    /// Releases every button and key, for when the driver is about to exit.
    func releaseAll() {
        handle(.leave)
        handleKeys(0)
    }

    func handle(_ event: PenEvent) {
        switch event {
        case .enter(let eraser, let id, let serial):
            // Switching ends of the pen without a leave in between must not leave apps thinking the
            // old tool is still over the tablet.
            if inProximity { handle(.leave) }
            penTool = (eraser, id, serial)
            tool = penTool
            proximity(true)
        case .leave:
            guard inProximity else { return }
            for i in down.indices where down[i] {
                release(i)
            }
            scrollAnchor = nil
            proximity(false)
        case .sample(let x, let y, let rawPressure, let lower, let upper):
            // The driver may start with the pen already over the tablet.
            if !inProximity { proximity(true) }
            let target = screenPoint(x, y)
            let previous = justEntered ? target : position
            justEntered = false
            position = target
            let pressure = min(max(pow(rawPressure, gamma), 0), 1)

            let switches = zip([lower, upper], sideActions).filter(\.0).compactMap(\.1)
            let erasing = penTool.eraser || switches.contains(.eraser)
            if erasing != tool.eraser {
                // Apps only change tool on proximity, so leave as one and come back as the other.
                // A stroke in progress ends first rather than turning into an erase halfway.
                for i in down.indices where down[i] {
                    release(i)
                }
                proximity(false)
                // Every Wacom eraser ID has this bit set; see Tablet.penReport.
                tool = (erasing, erasing ? penTool.id | 0x008 : penTool.id, penTool.serial)
                proximity(true)
            }
            let scrolling = switches.contains(.scroll)
            var want = [!scrolling && rawPressure > threshold * (down[0] ? 0.5 : 1), false, false]
            for case .button(let button) in switches {
                want[button] = true
            }

            var changed = false
            for i in want.indices where want[i] != down[i] {
                changed = true
                if want[i] { press(i, pressure) } else { release(i) }
            }
            if scrolling {
                if scrollAnchor == nil {
                    scrollAnchor = previous
                    scrollRemainder = .zero
                }
                scroll(by: CGPoint(x: position.x - previous.x, y: position.y - previous.y))
                return
            }
            scrollAnchor = nil
            guard !changed else { return }
            let held = down.firstIndex(of: true)
            post(held.map { Pointer.buttons[$0].drag } ?? .mouseMoved,
                 button: held.map { Pointer.buttons[$0].button } ?? .left,
                 pressure: down[0] ? pressure : 0,
                 delta: CGPoint(x: position.x - previous.x, y: position.y - previous.y),
                 clicks: held == nil ? 0 : 1)
        }
    }

    func handleKeys(_ mask: UInt8) {
        let previous = keysDown
        keysDown = mask
        // Worked out from every held binding rather than added and taken away one at a time, so
        // releasing "cmd+shift" keeps the Shift of another button that is still down.
        heldFlags = bindings.enumerated().reduce(into: []) { flags, item in
            guard let binding = item.element, binding.key == nil, mask & (UInt8(1) << item.offset) != 0 else { return }
            flags.formUnion(binding.flags)
        }
        for (i, binding) in bindings.enumerated() {
            let bit = UInt8(1) << i
            guard let binding, mask & bit != previous & bit else { continue }
            key(binding, down: mask & bit != 0)
        }
    }

    private func press(_ i: Int, _ pressure: Double) {
        down[i] = true
        var clicks = 1
        if i == 0 {
            let now = ProcessInfo.processInfo.systemUptime
            let distance = hypot(position.x - lastClick.position.x, position.y - lastClick.position.y)
            let repeated = now - lastClick.time < NSEvent.doubleClickInterval && distance < Pointer.doubleClickDistance
            clicks = repeated ? lastClick.count + 1 : 1
            lastClick = (now, position, clicks)
        }
        post(Pointer.buttons[i].down, button: Pointer.buttons[i].button, pressure: i == 0 ? pressure : 0, clicks: clicks)
    }

    private func release(_ i: Int) {
        down[i] = false
        post(Pointer.buttons[i].up, button: Pointer.buttons[i].button, pressure: 0, clicks: i == 0 ? lastClick.count : 1)
    }

    private func scroll(by delta: CGPoint) {
        // Pixel scrolling takes whole points; keep the fractions so slow drags still move.
        scrollRemainder.x += delta.x
        scrollRemainder.y += delta.y
        let dx = Int32(scrollRemainder.x.rounded(.towardZero)), dy = Int32(scrollRemainder.y.rounded(.towardZero))
        guard dx != 0 || dy != 0 else { return }
        scrollRemainder.x -= Double(dx)
        scrollRemainder.y -= Double(dy)
        // The content follows the pen, as it does under a finger on a trackpad.
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                                  wheel1: dy, wheel2: dx, wheel3: 0) else { return }
        if let scrollAnchor { event.location = scrollAnchor }
        event.flags.formUnion(heldFlags)
        event.post(tap: .cghidEventTap)
    }

    private func screenPoint(_ x: Double, _ y: Double) -> CGPoint {
        Pointer.map(config.tabletPoint(x, y), config, bounds)
    }

    /// Where a point on the tablet (in `Config.tabletPoint` coordinates) puts the cursor.
    static func map(_ point: CGPoint, _ config: Config, _ bounds: CGRect) -> CGPoint {
        let used = usedArea(config, bounds)
        let u = (point.x - used.minX) / used.width, v = (point.y - used.minY) / used.height
        // Stay just inside the display so the cursor cannot slip onto a neighbouring one.
        return CGPoint(x: bounds.minX + min(max(u, 0), 1) * (bounds.width - 1),
                       y: bounds.minY + min(max(v, 0), 1) * (bounds.height - 1))
    }

    /// The part of the tablet that maps to the display, in `Config.tabletPoint` coordinates: the
    /// chosen area, narrowed to the display's shape when Keep proportions is on.
    static func usedArea(_ config: Config, _ bounds: CGRect) -> CGRect {
        var used = Config.rect(config.area) ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        guard config.keepAspect, bounds.height > 0, used.height > 0 else { return used }
        // Centre the largest part of the area that has the display's shape.
        let ratio = (bounds.width / bounds.height) / (tabletAspect * used.width / used.height)
        if ratio > 1 {
            used = used.insetBy(dx: 0, dy: used.height * (1 - 1 / ratio) / 2)
        } else {
            used = used.insetBy(dx: used.width * (1 - ratio) / 2, dy: 0)
        }
        return used
    }

    /// The active displays; the main one comes first.
    static var displays: [CGDirectDisplayID] {
        var displays = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetActiveDisplayList(UInt32(displays.count), &displays, &count)
        return Array(displays.prefix(Int(count)))
    }

    /// The identity `Config.displayUUID` stores, which survives the display list being reordered.
    static func uuid(of display: CGDirectDisplayID) -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String?
    }

    private func targetBounds() -> CGRect {
        Pointer.bounds(for: config)
    }

    /// The part of the desktop the tablet maps to, in global display coordinates.
    static func bounds(for config: Config) -> CGRect {
        let displays = Pointer.displays
        switch config.displayUUID {
        case Config.allDisplays?:
            let desktop = displays.map(CGDisplayBounds).reduce(CGRect.null) { $0.union($1) }
            if !desktop.isNull { return desktop }
        case let uuid?:
            if let display = displays.first(where: { Pointer.uuid(of: $0) == uuid }) { return CGDisplayBounds(display) }
        case nil:
            if displays.indices.contains(config.display) { return CGDisplayBounds(displays[config.display]) }
        }
        // The chosen display is unplugged.
        return CGDisplayBounds(CGMainDisplayID())
    }

    private func post(_ type: CGEventType, button: CGMouseButton, pressure: Double, delta: CGPoint = .zero, clicks: Int) {
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: position, mouseButton: button) else { return }
        event.flags.formUnion(heldFlags)
        event.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
        event.setIntegerValueField(.mouseEventDeltaX, value: Int64(delta.x.rounded()))
        event.setIntegerValueField(.mouseEventDeltaY, value: Int64(delta.y.rounded()))
        // The mouse pressure field holds only 8 bits. Left at zero, AppKit reads the tablet field
        // instead, which carries all 2048 levels.
        event.setDoubleValueField(.mouseEventPressure, value: 0)
        event.setIntegerValueField(.mouseEventSubtype, value: Int64(CGEventMouseSubtype.tabletPoint.rawValue))
        event.setIntegerValueField(.tabletEventDeviceID, value: Pointer.deviceID)
        event.setDoubleValueField(.tabletEventPointPressure, value: pressure)
        event.setIntegerValueField(.tabletEventPointButtons, value: Int64((0..<3).reduce(0) { $0 | (down[$1] ? 1 << $1 : 0) }))
        event.post(tap: .cghidEventTap)
    }

    /// Tells apps which tool is over the tablet, so they can tell the eraser from the tip.
    private func proximity(_ entering: Bool) {
        inProximity = entering
        justEntered = entering
        if entering { bounds = targetBounds() }
        guard let event = CGEvent(source: source) else { return }
        event.type = .tabletProximity
        event.setIntegerValueField(.tabletProximityEventVendorID, value: Int64(wacomVendorID))
        event.setIntegerValueField(.tabletProximityEventDeviceID, value: Pointer.deviceID)
        event.setIntegerValueField(.tabletProximityEventPointerID, value: tool.eraser ? 2 : 1)
        event.setIntegerValueField(.tabletProximityEventVendorPointerType, value: Int64(tool.id))
        event.setIntegerValueField(.tabletProximityEventVendorPointerSerialNumber, value: Int64(tool.serial))
        event.setIntegerValueField(.tabletProximityEventVendorUniqueID, value: Int64(tool.serial))
        event.setIntegerValueField(.tabletProximityEventCapabilityMask, value: Pointer.capabilities)
        event.setIntegerValueField(.tabletProximityEventPointerType,
                                   value: Int64((tool.eraser ? NSEvent.PointingDeviceType.eraser : .pen).rawValue))
        event.setIntegerValueField(.tabletProximityEventEnterProximity, value: entering ? 1 : 0)
        event.post(tap: .cghidEventTap)
    }

    private func key(_ binding: KeyBinding, down: Bool) {
        let event: CGEvent?
        if let code = binding.key {
            event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            event?.flags.formUnion(binding.flags)
        } else {
            // Bare modifiers are held, and applied to the pen's own events as well.
            event = CGEvent(keyboardEventSource: source, virtualKey: binding.modifierKey, keyDown: down)
            event?.type = .flagsChanged
            event?.flags = heldFlags
        }
        event?.setIntegerValueField(.eventSourceUserData, value: Pointer.eventMarker)
        event?.post(tap: .cghidEventTap)
    }
}
