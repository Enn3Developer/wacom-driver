// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import notify

setvbuf(stdout, nil, _IOLBF, 0)

let usage = """
usage: wacom-driver <command>

  --run         run the driver in the foreground
  --dump        print the tablet's raw reports and what they decode to
  --install     start the driver now and at every login
  --uninstall   stop the driver and remove it from login
  --settings    show the settings window without installing anything

Opening WacomDriver.app installs the driver and shows its settings.
The settings are stored in \(Config.url.path).
"""

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "--run", "--dump":
    break
case "--install":
    do {
        try LoginItem.install()
        print("WacomDriver is running and will start at login.")
        exit(0)
    } catch {
        print(error.localizedDescription)
        exit(1)
    }
case "--uninstall":
    LoginItem.uninstall()
    print("WacomDriver is uninstalled.")
    exit(0)
case "--trusted":
    // Internal: lets the settings window ask a fresh process whether Accessibility is granted.
    exit(AXIsProcessTrusted() ? 0 : 1)
case nil where Bundle.main.bundleURL.pathExtension == "app":
    SettingsApp.run()
case "--settings":
    SettingsApp.run(installing: false)
default:
    print(usage)
    exit(arguments.first == "--help" ? 0 : 64)
}

/// Changes when the app on disk is replaced by an update.
func executableStamp() -> String {
    let attributes = try? FileManager.default.attributesOfItem(atPath: Bundle.main.executablePath ?? "")
    return "\(attributes?[.systemFileNumber] ?? 0) \(attributes?[.modificationDate] ?? 0)"
}

let tablet = Tablet()
// Kept here rather than in the block below, which would release it and stop the handler.
let terminate = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
tablet.dump = arguments.first == "--dump"

if tablet.dump {
    // Show what each report decodes to, so a decoder can be checked without Accessibility.
    tablet.onPen = { print("  \($0)") }
    tablet.onKeys = { print("  keys \($0)") }
} else {
    // Posting events needs Accessibility. A running process never sees the grant arrive, so
    // re-exec until a fresh check passes, prompting only the first time round.
    let waiting = arguments.contains("--waiting")
    let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: !waiting] as CFDictionary
    if !AXIsProcessTrustedWithOptions(options) {
        if !waiting {
            print("Waiting for permission: System Settings → Privacy & Security → Accessibility.")
        }
        let path = Bundle.main.executablePath ?? CommandLine.arguments[0]
        while true {
            sleep(2)
            execv(path, [strdup(path), strdup("--run"), strdup("--waiting"), nil])
            // Exiting instead would have launchd start a fresh copy that prompts all over again.
            print("Could not restart \(path): \(String(cString: strerror(errno))). Trying again.")
        }
    }
    if waiting { print("Permission granted.") }
    let pointer = Pointer(config: Config.load())
    // While the corner wizard runs, the pen must not click whatever sits in the screen's corners.
    // The pause lapses on its own, so a settings window that crashes cannot leave the pen dead;
    // the wizard renews it while it is open.
    var pausedUntil = 0.0
    tablet.onPen = { event in
        if ProcessInfo.processInfo.systemUptime < pausedUntil { return }
        pointer.handle(event)
    }
    tablet.onKeys = pointer.handleKeys
    var pauseToken: Int32 = 0, resumeToken: Int32 = 0
    notify_register_dispatch(Config.pauseNotification, &pauseToken, .main) { _ in
        if ProcessInfo.processInfo.systemUptime >= pausedUntil {
            pointer.handle(.leave)
            print("Paused for calibration.")
        }
        pausedUntil = ProcessInfo.processInfo.systemUptime + 15
    }
    notify_register_dispatch(Config.resumeNotification, &resumeToken, .main) { _ in
        guard pausedUntil > 0 else { return }
        pausedUntil = 0
        print("Resumed.")
    }

    // launchd stops the driver with SIGTERM on uninstall and logout. A tip or a held Shift that
    // never gets its release would stay down in whatever app has it.
    signal(SIGTERM, SIG_IGN)
    terminate.setEventHandler {
        pointer.releaseAll()
        exit(0)
    }
    terminate.resume()

    // Key bindings name characters, and which key types them depends on the layout.
    KeyLayout.observe {
        pointer.apply(Config.load())
        print("Keyboard layout changed; key bindings updated.")
    }

    // Sent by the settings window whenever it opens or saves a change.
    let stamp = executableStamp()
    var token: Int32 = 0
    notify_register_dispatch(Config.changedNotification, &token, .main) { _ in
        // Make way for an updated app; launchd starts the new copy straight away.
        if executableStamp() != stamp {
            pointer.releaseAll()
            exit(0)
        }
        pointer.apply(Config.load())
        print("Settings reloaded.")
    }
}

tablet.start()
CFRunLoopRun()
