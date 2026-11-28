// SPDX-License-Identifier: GPL-2.0-or-later
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import notify

/// User settings, read from ~/.config/wacom-driver/config.json. Every key is optional.
struct Config: Codable {
    /// The display the tablet covers, by `CGDisplayCreateUUIDFromDisplayID`, or "all" for the
    /// whole desktop. The display list's order changes as screens come and go, so a UUID is the
    /// only way to keep meaning the same screen.
    var displayUUID: String?
    /// Index into the active display list, from before `displayUUID`; only used without one.
    var display = 0
    /// Rotate the tablet 180° (cable on the right).
    var leftHanded = false
    /// Use only the part of the tablet that matches the display's aspect ratio.
    var keepAspect = true
    /// Where the pen actually reaches the edges, as the corner wizard measured it:
    /// [left, top, right, bottom] in the tablet's own 0–1 coordinates, before Left-handed.
    var calibration: [Double]?
    /// The part of the calibrated tablet that maps to the screen: [left, top, right, bottom] in
    /// 0–1, as the person sees the tablet (after Left-handed). Unset means all of it.
    var area: [Double]?
    /// Pressure curve exponent: below 1 is softer, above 1 is firmer.
    var pressureGamma = 1.0
    /// Pressure (0–1) at which the tip counts as pressed.
    var tipThreshold = 0.02
    /// Lower and upper pen side switch: "right", "middle", "scroll", "eraser" or "none".
    var penButtons = ["right", "middle"]
    /// The four ExpressKeys, in the order the tablet reports them (see --dump).
    var expressKeys = ["cmd+z", "cmd+shift+z", "[", "]"]

    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/wacom-driver/config.json")
    /// Darwin notification that tells the running driver to read the file again.
    static let changedNotification = "com.cadenburleson.wacom-driver.config-changed"
    static let allDisplays = "all"
    /// Darwin notifications that stop the driver from moving the cursor while the corner wizard
    /// has the person tap the tablet's corners, which would otherwise click the screen's.
    static let pauseNotification = "com.cadenburleson.wacom-driver.pause"
    static let resumeNotification = "com.cadenburleson.wacom-driver.resume"

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // One mistyped value costs only that setting, not the whole file.
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            do {
                return try c.decodeIfPresent(T.self, forKey: key) ?? fallback
            } catch {
                print("Ignoring \(key.stringValue) in \(Config.url.path): expected \(T.self).")
                return fallback
            }
        }
        displayUUID = value(.displayUUID, displayUUID)
        display = value(.display, display)
        leftHanded = value(.leftHanded, leftHanded)
        keepAspect = value(.keepAspect, keepAspect)
        calibration = value(.calibration, calibration)
        area = value(.area, area)
        pressureGamma = value(.pressureGamma, pressureGamma)
        tipThreshold = value(.tipThreshold, tipThreshold)
        penButtons = value(.penButtons, penButtons)
        expressKeys = value(.expressKeys, expressKeys)
    }

    enum CodingKeys: String, CodingKey {
        case displayUUID, display, leftHanded, keepAspect, calibration, area, pressureGamma, tipThreshold, penButtons,
             expressKeys
    }

    /// A [left, top, right, bottom] rectangle from the file, or nil when it is missing, has the
    /// wrong number of values or is too small to draw with.
    static func rect(_ values: [Double]?) -> CGRect? {
        guard let values, values.count == 4, values.allSatisfy(\.isFinite) else { return nil }
        let rect = CGRect(x: values[0], y: values[1], width: values[2] - values[0], height: values[3] - values[1])
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        return rect.width >= 0.05 && rect.height >= 0.05 ? rect : nil
    }

    static func values(_ rect: CGRect) -> [Double] {
        [rect.minX, rect.minY, rect.maxX, rect.maxY].map { (Double($0) * 10000).rounded() / 10000 }
    }

    /// Where a raw pen position lands in the person's view of the tablet: calibrated, then
    /// rotated for Left-handed. The settings window draws the pen and area in these coordinates.
    func tabletPoint(_ x: Double, _ y: Double) -> CGPoint {
        var (u, v) = (x, y)
        if let edges = Config.rect(calibration) {
            u = (u - edges.minX) / edges.width
            v = (v - edges.minY) / edges.height
        }
        if leftHanded { (u, v) = (1 - u, 1 - v) }
        return CGPoint(x: min(max(u, 0), 1), y: min(max(v, 0), 1))
    }

    /// The settings, or an error when the file exists but is not a JSON object.
    static func read() throws -> Config {
        guard let data = try? Data(contentsOf: url) else { return Config() }
        return try JSONDecoder().decode(Config.self, from: data)
    }

    static func load() -> Config {
        do {
            return try read()
        } catch {
            print("Ignoring \(url.path): \(error.localizedDescription)")
            return Config()
        }
    }

    /// Writes the file and has the running driver pick it up.
    func save() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        // Write through a symlink, as dotfile managers keep the real file elsewhere; an atomic
        // write would replace the link with a plain file.
        let target = Config.url.resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(self).write(to: target, options: .atomic)
        notify_post(Config.changedNotification)
    }
}

/// A key combination such as "cmd+shift+z", or bare modifiers such as "shift" that are held
/// for as long as the ExpressKey is down.
struct KeyBinding {
    var flags: CGEventFlags = []
    var key: CGKeyCode?
    /// Key code reported in the flagsChanged event of a modifier-only binding.
    var modifierKey: CGKeyCode = 0
    /// Modifiers the layout needs to type the character, which the label leaves out: a binding
    /// for "[" reads "[", not "⌥È".
    private var layoutFlags: CGEventFlags = []
    private var character: String?

    init?(_ spec: String) {
        var parts = spec.lowercased().split(separator: "+", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        // "cmd++" and "+" bind the plus key itself.
        if parts.count >= 2, parts.suffix(2).allSatisfy(\.isEmpty) {
            parts.removeLast(2)
            parts.append("+")
        }
        for part in parts {
            switch part {
            case "cmd", "command": flags.insert(.maskCommand); modifierKey = 55
            case "shift": flags.insert(.maskShift); modifierKey = 56
            case "opt", "option", "alt": flags.insert(.maskAlternate); modifierKey = 58
            case "ctrl", "control": flags.insert(.maskControl); modifierKey = 59
            default:
                // "a+b" is a typo, not a combination; binding only B would hide it.
                guard key == nil, let (code, extra) = KeyBinding.resolve(part) else { return nil }
                key = code
                layoutFlags = extra.subtracting(flags)
                flags.formUnion(extra)
                if !layoutFlags.isEmpty { character = part }
            }
        }
        if key == nil && flags.isEmpty { return nil }
    }

    /// The key that types `name` on the current layout, plus any modifiers it needs there (on
    /// an Italian keyboard "[" is ⌥è).
    private static func resolve(_ name: String) -> (CGKeyCode, CGEventFlags)? {
        let name = aliases[name] ?? name
        if let code = namedKeys[name] { return (code, []) }
        if let found = KeyLayout.keys[name] { return found }
        return ansiKeys[name].map { ($0, []) }
    }

    /// The text `init` parses for a combination, or nil when the key has no name here.
    static func spec(flags: CGEventFlags, key: CGKeyCode?) -> String? {
        var parts = modifiers.filter { flags.contains($0.flag) }.map(\.name)
        if let key {
            guard let name = name(of: key) else { return nil }
            parts.append(name)
        }
        return parts.isEmpty ? nil : parts.joined(separator: "+")
    }

    /// How the binding reads in the settings window, such as "⇧⌘Z" or "Hold ⇧".
    var label: String {
        let shown = flags.subtracting(layoutFlags)
        let symbols = KeyBinding.modifiers.filter { shown.contains($0.flag) }.map(\.symbol).joined()
        if let character { return symbols + character.uppercased() }
        guard let key, let name = KeyBinding.name(of: key) else { return "Hold " + symbols }
        let isShort = name.count == 1 || (name.hasPrefix("f") && Int(name.dropFirst()) != nil)
        return symbols + (KeyBinding.keyLabels[name] ?? (isShort ? name.uppercased() : name.capitalized))
    }

    private static func name(of key: CGKeyCode) -> String? {
        namedKeyNames[key] ?? KeyLayout.characters[key] ?? ansiKeyNames[key]
    }

    // In the order macOS draws them.
    private static let modifiers: [(flag: CGEventFlags, name: String, symbol: String)] = [
        (.maskControl, "ctrl", "⌃"), (.maskAlternate, "opt", "⌥"), (.maskShift, "shift", "⇧"), (.maskCommand, "cmd", "⌘"),
    ]

    /// Keys that sit in the same place on every layout.
    static let namedKeys: [String: CGKeyCode] = [
        "return": 36, "tab": 48, "space": 49, "delete": 51, "escape": 53,
        "left": 123, "right": 124, "down": 125, "up": 126,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100,
        "f9": 101, "f10": 109, "f11": 103, "f12": 111, "home": 115, "end": 119, "pageup": 116,
        "pagedown": 121, "forwarddelete": 117,
    ]
    private static let aliases = [
        "esc": "escape", "enter": "return", "backspace": "delete", "del": "forwarddelete",
        "pgup": "pageup", "pgdn": "pagedown",
    ]
    // ANSI virtual key codes, for when the current layout cannot be read.
    private static let ansiKeys: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11,
        "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21,
        "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31,
        "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40,
        ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50,
    ]
    private static let namedKeyNames = Dictionary(uniqueKeysWithValues: namedKeys.map { ($1, $0) })
    private static let ansiKeyNames = Dictionary(uniqueKeysWithValues: ansiKeys.map { ($1, $0) })
    private static let keyLabels = [
        "left": "←", "right": "→", "up": "↑", "down": "↓", "escape": "Esc",
        "pageup": "Page Up", "pagedown": "Page Down", "forwarddelete": "Forward Delete",
    ]
}

/// What each key types on the current keyboard layout. Apps match shortcuts by character, so
/// "cmd+z" has to press whichever key types z: on a French keyboard the ANSI Z key types w,
/// and ⌘W closes the window.
enum KeyLayout {
    private static var table = load()
    private static var observer: NSObjectProtocol?

    static var keys: [String: (CGKeyCode, CGEventFlags)] { table.keys }
    static var characters: [CGKeyCode: String] { table.characters }

    /// Reads the layout again whenever the person switches it, then calls `changed`.
    static func observe(_ changed: @escaping () -> Void) {
        observer = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil, queue: .main) { _ in
            table = load()
            changed()
        }
    }

    private static func load() -> (keys: [String: (CGKeyCode, CGEventFlags)], characters: [CGKeyCode: String]) {
        var keys: [String: (CGKeyCode, CGEventFlags)] = [:]
        var characters: [CGKeyCode: String] = [:]
        // The ASCII-capable layout is the one macOS itself uses for shortcuts under Cyrillic,
        // Greek and the like.
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return ([:], [:]) }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        let named = Set(KeyBinding.namedKeys.values)
        let keypad: ClosedRange<CGKeyCode> = 65...92
        // Plain keys first, so a character reachable both ways uses the key without modifiers.
        let layers: [(state: Int, flags: CGEventFlags)] = [
            (0, []), (shiftKey >> 8, .maskShift), (optionKey >> 8, .maskAlternate),
            ((shiftKey | optionKey) >> 8, [.maskShift, .maskAlternate]),
        ]
        data.withUnsafeBytes { buffer in
            guard let layout = buffer.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return }
            for layer in layers {
                for code in CGKeyCode(0)..<128 where !named.contains(code) && !keypad.contains(code) {
                    var deadKeys: UInt32 = 0
                    var length = 0
                    var text = [UniChar](repeating: 0, count: 4)
                    let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), UInt32(layer.state),
                                                UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                                                &deadKeys, text.count, &length, &text)
                    guard status == noErr, length > 0 else { continue }
                    let character = String(utf16CodeUnits: text, count: length).lowercased()
                    guard character.count == 1, let scalar = character.unicodeScalars.first,
                          scalar.value > 0x20, scalar.value != 0x7F else { continue }
                    if keys[character] == nil { keys[character] = (code, layer.flags) }
                    if layer.state == 0, characters[code] == nil { characters[code] = character }
                }
            }
        }
        return (keys, characters)
    }
}
