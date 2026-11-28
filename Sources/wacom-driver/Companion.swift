// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI
import notify

/// What the settings window knows about the pen, from its own listening connection to the tablet.
struct PenState: Equatable {
    var inRange = false
    var eraser = false
    /// The tablet's own 0–1 coordinates, before calibration and Left-handed.
    var raw: CGPoint?
    var pressure = 0.0
    var lower = false
    var upper = false
}

extension SettingsModel {
    /// The pressure at which the corner wizard takes a press as deliberate.
    private static let cornerPressure = 0.1
    private static let fullTablet = CGRect(x: 0, y: 0, width: 1, height: 1)
    static let cornerNames = ["top-left", "top-right", "bottom-right", "bottom-left"]

    func received(_ event: PenEvent) {
        switch event {
        case .enter(let eraser, _, _):
            livePen.inRange = true
            livePen.eraser = eraser
        case .leave:
            livePen = PenState()
        case .sample(let x, let y, let pressure, let lower, let upper):
            let wasDown = livePen.pressure > SettingsModel.cornerPressure
            livePen.inRange = true
            livePen.raw = CGPoint(x: x, y: y)
            livePen.pressure = pressure
            livePen.lower = lower
            livePen.upper = upper
            if !wasDown, pressure > SettingsModel.cornerPressure, calibrationStep != nil {
                recordCorner(CGPoint(x: x, y: y))
            }
        }
    }

    // MARK: Area

    var areaRect: CGRect { Config.rect(config.area) ?? SettingsModel.fullTablet }

    func setArea(_ rect: CGRect) {
        let whole = abs(rect.minX) < 0.005 && abs(rect.minY) < 0.005 && abs(rect.maxX - 1) < 0.005 && abs(rect.maxY - 1) < 0.005
        config.area = whole ? nil : Config.values(rect)
        save()
    }

    func resetArea() {
        config.area = nil
        save()
    }

    /// Where the pen is in the Area tab's drawing, which shows the tablet as the person holds it.
    var penPoint: CGPoint? {
        pen.raw.map { config.tabletPoint($0.x, $0.y) }
    }

    var penDown: Bool { pen.inRange && pen.pressure > config.tipThreshold }

    /// Where the cursor would be for the pen's current position, in global display coordinates.
    var screenPoint: CGPoint? {
        guard let raw = pen.raw, pen.inRange else { return nil }
        return Pointer.map(config.tabletPoint(raw.x, raw.y), config, Pointer.bounds(for: config))
    }

    /// Whether the tablet covers this display, alone or as part of the whole desktop.
    func mapsTo(_ uuid: String) -> Bool {
        if config.displayUUID == Config.allDisplays { return true }
        return display.wrappedValue == uuid
    }

    func setDisplay(_ uuid: String) {
        config.displayUUID = uuid
        save()
    }

    var allDisplays: Binding<Bool> {
        Binding(get: { self.config.displayUUID == Config.allDisplays },
                set: { self.setDisplay($0 ? Config.allDisplays : (self.displays.first?.uuid ?? "")) })
    }

    /// "Intuos Draw S (CTL-490)" reads as "Intuos Draw S" where space is short.
    static func shortName(_ name: String) -> String {
        name.components(separatedBy: " (").first ?? name
    }

    func curved(_ pressure: Double) -> Double {
        let gamma = config.pressureGamma.isFinite ? min(max(config.pressureGamma, 0.1), 10) : 1
        return min(max(pow(pressure, gamma), 0), 1)
    }

    func restartDriver() {
        if !LoginItem.restart() {
            SettingsApp.alert("The driver could not be restarted", "Open WacomDriver again to reinstall it.")
        }
    }

    // MARK: Corner wizard

    var isCalibrated: Bool { Config.rect(config.calibration) != nil }

    func startCalibration() {
        corners = []
        calibrationMessage = nil
        calibrationStep = 0
        // The driver resumes by itself if it stops hearing this, say because this window crashed.
        notify_post(Config.pauseNotification)
        pauseTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            notify_post(Config.pauseNotification)
        }
    }

    func cancelCalibration() {
        calibrationStep = nil
        endPause()
    }

    func resetCalibration() {
        config.calibration = nil
        calibrationMessage = nil
        save()
    }

    private func endPause() {
        guard let pauseTimer else { return }
        pauseTimer.invalidate()
        self.pauseTimer = nil
        notify_post(Config.resumeNotification)
    }

    private func recordCorner(_ raw: CGPoint) {
        guard let step = calibrationStep else { return }
        // A press in the wrong part of the tablet is a slip, not a corner. Judged as the person
        // holds the tablet, which is the way the wizard names the corners.
        let seen = config.leftHanded ? CGPoint(x: 1 - raw.x, y: 1 - raw.y) : raw
        let right = seen.x > 0.5, bottom = seen.y > 0.5
        guard [(false, false), (true, false), (true, true), (false, true)][step] == (right, bottom) else {
            NSSound.beep()
            return
        }
        corners.append(raw)
        guard step == 3 else {
            calibrationStep = step + 1
            return
        }
        cancelCalibration()
        let xs = corners.map(\.x), ys = corners.map(\.y)
        let edges = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        guard edges.width > 0.5, edges.height > 0.5 else {
            calibrationMessage = "Those presses were too close together. Try again, right in each corner."
            return
        }
        config.calibration = Config.values(edges)
        save()
        calibrationMessage = "Calibrated: the tablet's corners now reach the area's corners."
    }
}
