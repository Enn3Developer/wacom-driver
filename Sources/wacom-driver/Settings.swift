// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI
import notify

/// What opening the app does: makes sure the driver is running, then shows a window for
/// its settings.
enum SettingsApp {
    private static let delegate = AppDelegate()

    /// `installing` is false for `--settings`, which only shows the window: for working on it
    /// from a build folder without pointing the login item at that copy.
    static func run(installing: Bool = true) -> Never {
        let app = NSApplication.shared
        // The background driver has no Dock icon; the settings window gets one while it is open.
        app.setActivationPolicy(.regular)
        app.activate(ignoringOtherApps: true)

        // The login item points at this copy, so it has to be one that stays. A freshly downloaded
        // app runs from a random read-only path until it is moved, and one opened straight from
        // the disk image goes away when the image is ejected.
        let volume = try? Bundle.main.bundleURL.resourceValues(forKeys: [.volumeIsReadOnlyKey])
        if !installing {
            // Leave the login item alone.
        } else if Bundle.main.bundlePath.contains("/AppTranslocation/") || volume?.volumeIsReadOnly == true {
            alert("Move WacomDriver to Applications first",
                  "WacomDriver starts itself when you log in, so it has to stay where it is. Drag it into your Applications folder, then open it from there.")
            exit(0)
        } else if LoginItem.isCurrent {
            // A driver still running from before an update takes this as its cue to restart.
            notify_post(Config.changedNotification)
        } else {
            do {
                try LoginItem.install()
            } catch {
                alert("WacomDriver could not start", error.localizedDescription)
                exit(1)
            }
        }

        app.delegate = delegate
        app.mainMenu = mainMenu()
        app.run()
        exit(0)
    }

    static func alert(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }

    private static func mainMenu() -> NSMenu {
        let menu = NSMenu()
        let appMenu = NSMenu()
        // Not "Quit": the driver itself keeps running.
        appMenu.addItem(withTitle: "Quit WacomDriver Settings", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        for submenu in [appMenu, windowMenu] {
            let item = NSMenuItem()
            item.submenu = submenu
            menu.addItem(item)
        }
        return menu
    }
}

/// Owns the settings window and the menu bar icon. Closing the window keeps the icon, so the
/// pen's state and the driver are a click away; quitting removes both, and the driver itself
/// keeps running either way.
private final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private let model = SettingsModel()
    private var window: NSWindow?
    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The menu bar icon outlives the window, so this process can run for days. When the app on
        // disk is replaced, opening it again would only bring this old copy forward: start the new
        // one and step aside.
        let stamp = executableStamp()
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            guard executableStamp() != stamp else { return }
            self?.relaunch()
        }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "applepencil.tip", accessibilityDescription: "WacomDriver")
            ?? NSImage(systemSymbolName: "pencil", accessibilityDescription: "WacomDriver")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
        showWindow()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let driver = LoginItem.status
        let state = menu.addItem(withTitle: model.tabletName.map { "\($0) connected" } ?? "No supported tablet connected",
                                 action: nil, keyEquivalent: "")
        state.isEnabled = false
        let running = menu.addItem(withTitle: driver.pid != nil ? "Driver running" : "Driver not running",
                                   action: nil, keyEquivalent: "")
        running.isEnabled = false
        menu.addItem(.separator())
        menu.addItem(withTitle: "Open Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "Restart Driver", action: #selector(restartDriver), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Show Log", action: #selector(showLog), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit WacomDriver Settings", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc private func openSettings() { showWindow() }

    private func relaunch() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
    @objc private func restartDriver() { model.restartDriver() }
    @objc private func showLog() { NSWorkspace.shared.open(LoginItem.log) }

    private func showWindow() {
        NSApp.setActivationPolicy(.regular)
        if window == nil {
            let controller = NSHostingController(rootView: MainView(model: model))
            // Left to SwiftUI, the window's minimum size follows the content, and a pane whose
            // content changes size while dragging sends AppKit's constraint pass round in circles
            // until it gives up and crashes. The window sets its own minimum instead.
            controller.sizingOptions = []
            let window = NSWindow(contentViewController: controller)
            window.contentMinSize = NSSize(width: 820, height: 560)
            window.title = "WacomDriver"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            // A toolbar lets the sidebar run up under the title bar, as in System Settings.
            window.toolbar = NSToolbar()
            window.toolbarStyle = .unified
            // Each pane shows its own title.
            window.titleVisibility = .hidden
            window.setContentSize(NSSize(width: 900, height: 700))
            window.isReleasedWhenClosed = false
            window.setFrameAutosaveName("WacomDriverSettings")
            window.delegate = self
            window.center()
            self.window = window
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        model.cancelCalibration()
        // Back to a menu bar icon only, without a Dock icon.
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Never leave the driver paused behind us.
        model.cancelCalibration()
    }
}

final class SettingsModel: ObservableObject {
    @Published var config = SettingsModel.loadConfig()
    /// Bitmask of the tablet buttons held right now.
    @Published private(set) var pressed: UInt8 = 0
    /// The tablet button whose shortcut is being recorded.
    @Published private(set) var recording: Int?
    @Published private(set) var tabletName: String?
    @Published private(set) var trusted = LoginItem.isTrusted
    /// The displays the tablet can map to, main first.
    @Published private(set) var displays = SettingsModel.displayList()
    /// The driver's process while launchd has it running.
    @Published private(set) var driverPID: Int?
    /// The pen as the tablet reports it, refreshed at screen rate rather than report rate.
    @Published private(set) var pen = PenState()
    /// The corner the wizard is waiting for, 0–3, or nil when it is not running.
    @Published var calibrationStep: Int?
    @Published var calibrationMessage: String?

    var livePen = PenState()
    var corners: [CGPoint] = []
    var pauseTimer: Timer?

    /// Slider stops either side of the middle of the tip feel slider.
    static let tipFeelSteps = 3.0
    /// The pressure curve exponent at the firm end; the soft end is its inverse.
    private static let firmestGamma = 2.5

    // Our own connection to the tablet, for the button lights, the Debug tab and the corner wizard.
    // It only listens; the driver is the one that moves the cursor.
    private let tablet = Tablet()
    private var monitor: Any?

    init() {
        tablet.onKeys = { [weak self] in self?.pressed = $0 }
        tablet.onConnection = { [weak self] in self?.tabletName = $0 }
        tablet.onPen = { [weak self] in self?.received($0) }
        tablet.switchMode = false
        tablet.start()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            self?.displays = SettingsModel.displayList()
        }
        // Recording stops when the window loses focus, or the first key typed on coming back would
        // become the shortcut.
        NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            self?.stopRecording()
        }
        // Shortcut labels show what the keys type on the current layout.
        KeyLayout.observe { [weak self] in self?.objectWillChange.send() }
        if !trusted {
            Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
                guard LoginItem.isTrusted else { return }
                self?.trusted = true
                timer.invalidate()
            }
        }
        refreshDriver()
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.refreshDriver() }
        // Publishing every report would redraw the window 200 times a second.
        Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            guard let self, self.pen != self.livePen else { return }
            self.pen = self.livePen
        }
    }

    func refreshDriver() {
        let pid = LoginItem.status.pid
        if pid != driverPID { driverPID = pid }
    }

    /// Reread the file, after something other than this window changed it.
    func reloadConfig() {
        config = Config.load()
    }

    func expressKey(_ index: Int) -> String {
        index < config.expressKeys.count ? config.expressKeys[index] : ""
    }

    func setExpressKey(_ index: Int, _ spec: String) {
        var keys = config.expressKeys
        keys += Array(repeating: "", count: max(0, index + 1 - keys.count))
        keys[index] = spec
        config.expressKeys = keys
        save()
    }

    func penButton(_ index: Int) -> Binding<String> {
        Binding(
            get: { index < self.config.penButtons.count ? self.config.penButtons[index].lowercased() : "none" },
            set: { action in
                var buttons = self.config.penButtons
                buttons += Array(repeating: "none", count: max(0, index + 1 - buttons.count))
                buttons[index] = action
                self.config.penButtons = buttons
                self.save()
            })
    }

    /// A control's connection to one setting, saved whenever the control changes it.
    func setting<Value>(_ key: WritableKeyPath<Config, Value>) -> Binding<Value> {
        Binding(get: { self.config[keyPath: key] }, set: { self.config[keyPath: key] = $0; self.save() })
    }

    /// The display the driver is using: the main one while the chosen display is unplugged.
    var display: Binding<String> {
        Binding(get: {
            let uuids = self.displays.map(\.uuid)
            switch self.config.displayUUID {
            case Config.allDisplays?: return Config.allDisplays
            case let uuid? where uuids.contains(uuid): return uuid
            case nil where uuids.indices.contains(self.config.display): return uuids[self.config.display]
            default: return uuids.first ?? ""
            }
        }, set: {
            self.config.displayUUID = $0
            self.save()
        })
    }

    /// The pressure curve as a slider position, from soft at `-tipFeelSteps` to firm at `tipFeelSteps`.
    var tipFeel: Binding<Double> {
        let gamma = setting(\.pressureGamma)
        let steps = SettingsModel.tipFeelSteps, firmest = SettingsModel.firmestGamma
        return Binding(get: { min(max((steps * log(max(gamma.wrappedValue, 0.01)) / log(firmest)).rounded(), -steps), steps) },
                       set: { gamma.wrappedValue = (pow(firmest, $0 / steps) * 100).rounded() / 100 })
    }

    /// Starts or cancels recording a shortcut for a tablet button.
    func toggleRecording(_ index: Int) {
        let wasRecording = recording == index
        stopRecording()
        guard !wasRecording else { return }
        recording = index

        // A modifier pressed and released on its own becomes a binding that holds it.
        var modifiers: CGEventFlags = []
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            // Pressing a tablet button mid-recording must not record that button's own shortcut.
            if event.cgEvent?.getIntegerValueField(.eventSourceUserData) == Pointer.eventMarker { return nil }
            let flags = CGEventFlags(event.modifierFlags)
            var spec: String?
            if event.type == .keyDown {
                // Plain Esc cancels; with a modifier it can still be recorded.
                if event.keyCode == KeyBinding.namedKeys["escape"], flags.isEmpty {
                    self?.stopRecording()
                    return nil
                }
                // Plain Delete clears the button, as in every shortcut recorder on the Mac.
                if event.keyCode == KeyBinding.namedKeys["delete"], flags.isEmpty {
                    self?.setExpressKey(index, "")
                    self?.stopRecording()
                    return nil
                }
                // A modifier held through a key that was refused must not end up as "Hold ⌘".
                modifiers = []
                spec = KeyBinding.spec(flags: flags, key: event.keyCode)
                if spec == nil { NSSound.beep() }
            } else if flags.isEmpty {
                spec = KeyBinding.spec(flags: modifiers, key: nil)
            } else {
                modifiers.formUnion(flags)
            }
            if let spec {
                self?.setExpressKey(index, spec)
                self?.stopRecording()
            }
            return nil
        }
    }

    func openAccessibilitySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    func uninstall() {
        let confirm = NSAlert()
        confirm.messageText = "Uninstall WacomDriver?"
        confirm.informativeText = "The driver stops and no longer starts when you log in. Your settings are kept."
        confirm.addButton(withTitle: "Uninstall")
        confirm.addButton(withTitle: "Cancel")
        guard confirm.runModal() == .alertFirstButtonReturn else { return }
        LoginItem.uninstall()
        SettingsApp.alert("WacomDriver is uninstalled",
                          "You can now move it to the Trash. Unplug the tablet and plug it back in to use it as a basic mouse.")
        NSApp.terminate(nil)
    }

    struct DisplayInfo {
        let uuid: String
        var name: String
        /// Global display coordinates, as `CGDisplayBounds` gives them.
        let frame: CGRect
        let isMain: Bool
    }

    private static func displayList() -> [DisplayInfo] {
        let displays = Pointer.displays.compactMap { display -> DisplayInfo? in
            guard let uuid = Pointer.uuid(of: display) else { return nil }
            let name = NSScreen.screens.first {
                $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID == display
            }?.localizedName ?? (CGDisplayIsInMirrorSet(display) != 0 ? "Mirrored display" : "Display")
            return DisplayInfo(uuid: uuid, name: name, frame: CGDisplayBounds(display), isMain: CGDisplayIsMain(display) != 0)
        }
        // Two monitors of the same model would otherwise read the same.
        return displays.enumerated().map { index, display in
            var display = display
            if displays.filter({ $0.name == display.name }).count > 1 { display.name += " (\(index + 1))" }
            return display
        }
    }

    /// The settings file as it is. A file that cannot be read is put aside rather than overwritten
    /// by the first change made here.
    private static func loadConfig() -> Config {
        do {
            return try Config.read()
        } catch {
            let backup = Config.url.resolvingSymlinksInPath().appendingPathExtension("bad")
            try? FileManager.default.removeItem(at: backup)
            let moved = (try? FileManager.default.copyItem(at: Config.url.resolvingSymlinksInPath(), to: backup)) != nil
            SettingsApp.alert("The settings file could not be read",
                              "\(error.localizedDescription)\n\nWacomDriver is using its defaults."
                                  + (moved ? " The file was copied to \(backup.path) so you can fix it." : ""))
            return Config()
        }
    }

    func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = nil
    }

    func save() {
        do {
            try config.save()
        } catch {
            SettingsApp.alert("The settings could not be saved", error.localizedDescription)
        }
    }
}

private extension CGEventFlags {
    init(_ flags: NSEvent.ModifierFlags) {
        self = []
        if flags.contains(.control) { insert(.maskControl) }
        if flags.contains(.option) { insert(.maskAlternate) }
        if flags.contains(.shift) { insert(.maskShift) }
        if flags.contains(.command) { insert(.maskCommand) }
    }
}
