// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI

enum Pane: String, CaseIterable, Identifiable {
    case buttons, pen, area, diagnostics

    var id: Self { self }
    var title: String {
        switch self {
        case .buttons: "Buttons"
        case .pen: "Pen"
        case .area: "Area"
        case .diagnostics: "Diagnostics"
        }
    }
    var icon: String {
        switch self {
        case .buttons: "keyboard"
        case .pen: "applepencil"
        case .area: "rectangle.dashed"
        case .diagnostics: "stethoscope"
        }
    }
}

struct MainView: View {
    @ObservedObject var model: SettingsModel
    @State private var pane: Pane? = .buttons

    var body: some View {
        NavigationSplitView {
            List(selection: $pane) {
                ForEach(Pane.allCases) { pane in
                    Label(pane.title, systemImage: pane.icon).tag(pane)
                }
            }
            .safeAreaInset(edge: .top) { TabletStatus(model: model).padding(.horizontal, 10).padding(.bottom, 6) }
            .safeAreaInset(edge: .bottom) { DriverStatus(model: model).padding(12) }
            .navigationSplitViewColumnWidth(min: 200, ideal: 214, max: 260)
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text((pane ?? .buttons).title)
                        .font(.largeTitle.weight(.bold))
                    if !model.trusted {
                        AccessibilityBanner(model: model)
                    }
                    switch pane ?? .buttons {
                    case .buttons: ButtonsPane(model: model)
                    case .pen: PenPane(model: model)
                    case .area: AreaPane(model: model)
                    case .diagnostics: DiagnosticsPane(model: model)
                    }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 22)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
        .sheet(isPresented: Binding(get: { model.calibrationStep != nil },
                                    set: { if !$0 { model.cancelCalibration() } })) {
            CalibrationSheet(model: model)
        }
    }
}

// MARK: - Sidebar

private struct TabletStatus: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(LinearGradient(colors: [Color(white: 0.3), Color(white: 0.12)], startPoint: .top, endPoint: .bottom))
                RoundedRectangle(cornerRadius: 2).strokeBorder(Color.white.opacity(0.35), lineWidth: 1)
                    .padding(EdgeInsets(top: 11, leading: 6, bottom: 4, trailing: 6))
            }
            .frame(width: 40, height: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.tabletName.map(SettingsModel.shortName) ?? "No tablet")
                    .font(.headline)
                    .lineLimit(1)
                Text(model.tabletName == nil ? "Plug in a supported Intuos" : "Connected")
                    .font(.caption)
                    .foregroundStyle(model.tabletName == nil ? Color.secondary : Color.green)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.secondary.opacity(0.1)))
    }
}

private struct DriverStatus: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(model.driverPID != nil ? (model.trusted ? Color.green : Color.orange) : Color.red)
                .frame(width: 7, height: 7)
            Text(model.driverPID == nil ? "Driver stopped" : model.trusted ? "Driver running" : "Driver waiting")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
    }
}

private struct AccessibilityBanner: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "hand.raised.fill")
                .font(.title2)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Turn on WacomDriver in Accessibility").font(.headline)
                Text("Until then the pen can't move the cursor.").font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Open Settings", action: model.openAccessibilitySettings)
                .controlSize(.large)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.orange.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.orange.opacity(0.35)))
    }
}

// MARK: - Building blocks

struct Card<Content: View>: View {
    var title: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                Text(title).font(.headline)
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color(nsColor: .separatorColor).opacity(0.6)))
    }
}

private struct Hint: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.callout).foregroundStyle(.secondary)
    }
}

private struct Row<Control: View>: View {
    let title: String
    @ViewBuilder var control: Control

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            control
        }
        .frame(minHeight: 24)
    }
}

// MARK: - Buttons

private struct ButtonsPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Hint("Click a button to change its shortcut. Press Delete while recording to clear it.")
        TabletDrawing(model: model, interactiveKeys: true, showLegends: true) { frame in
            if let point = model.penPoint {
                PenDot(point: point, frame: frame, down: model.penDown, eraser: model.pen.eraser)
            }
        }
        // Fixed sizes throughout: a drawing that sizes itself from its container makes the
        // container re-measure, and dragging on it then shakes the whole layout.
        .frame(width: 470, height: 470 / TabletGeometry.aspect)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)

        if let index = model.recording {
            HStack(spacing: 10) {
                Image(systemName: "keyboard").foregroundStyle(Color.accentColor)
                Text("Type the shortcut for button \(index + 1), or tap a modifier on its own to hold it.")
                Spacer()
                Button("Do Nothing") {
                    model.setExpressKey(index, "")
                    model.stopRecording()
                }
                Button("Cancel", action: model.stopRecording)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.accentColor.opacity(0.12)))
        }
    }
}

// MARK: - Pen

private struct PenPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Card {
            PenDrawing(lower: model.pen.lower, upper: model.pen.upper, inRange: model.pen.inRange,
                       pressure: model.pen.pressure)
                .frame(height: 96)
                .padding(.horizontal, 12)
            Divider()
            Row(title: "Upper button") { SidePicker(selection: model.penButton(1)) }
            Row(title: "Lower button") { SidePicker(selection: model.penButton(0)) }
        }
        Card(title: "Pressure") {
            HStack(alignment: .top, spacing: 18) {
                PressureCurve(model: model)
                    .frame(width: 200, height: 200)
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Tip feel")
                        Slider(value: model.tipFeel, in: -SettingsModel.tipFeelSteps...SettingsModel.tipFeelSteps, step: 1) {
                            EmptyView()
                        } minimumValueLabel: {
                            Text("Soft").font(.caption).foregroundStyle(.secondary)
                        } maximumValueLabel: {
                            Text("Firm").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Click threshold")
                            Spacer()
                            Text(String(format: "%.0f%%", model.config.tipThreshold * 100))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        // Rounded here rather than with a step, which would draw 40 tick marks.
                        Slider(value: Binding(get: { model.config.tipThreshold },
                                              set: { model.setting(\.tipThreshold).wrappedValue = ($0 * 200).rounded() / 200 }),
                               in: 0.005...0.2)
                    }
                    Hint("Press on the tablet to see your pen on the curve. Left of the red line is hovering.")
                }
            }
        }
    }
}

private struct SidePicker: View {
    let selection: Binding<String>

    var body: some View {
        Picker("", selection: selection) {
            Text("Right click").tag("right")
            Text("Middle click").tag("middle")
            Text("Scroll").tag("scroll")
            Text("Eraser").tag("eraser")
            Text("Nothing").tag("none")
        }
        .labelsHidden()
        .fixedSize()
    }
}

// MARK: - Area

private struct AreaPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Card {
            HStack(alignment: .center, spacing: 18) {
                TabletDrawing(model: model) { frame in
                    AreaEditor(model: model, frame: frame)
                    if let point = model.penPoint {
                        PenDot(point: point, frame: frame, down: model.penDown, eraser: model.pen.eraser)
                    }
                }
                .frame(width: 320, height: 320 / TabletGeometry.aspect)
                Image(systemName: "arrow.right")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                ScreenMap(model: model)
                    .frame(maxWidth: .infinity)
                    .frame(height: 200)
            }
            Hint("Drag the blue area or its corners. Click a display to map the tablet to it.")
        }
        Card {
            Row(title: "Keep proportions") {
                Toggle("", isOn: model.setting(\.keepAspect)).labelsHidden().toggleStyle(.switch)
            }
            Divider()
            Row(title: "Left-handed") {
                Toggle("", isOn: model.setting(\.leftHanded)).labelsHidden().toggleStyle(.switch)
            }
            if model.displays.count > 1 {
                Divider()
                Row(title: "Cover every display") {
                    Toggle("", isOn: model.allDisplays).labelsHidden().toggleStyle(.switch)
                }
            }
            Divider()
            Row(title: "Area") {
                Button("Use Whole Tablet", action: model.resetArea)
                    .disabled(model.config.area == nil)
            }
            Divider()
            Row(title: model.isCalibrated ? "Edges calibrated" : "Edges not calibrated") {
                if model.isCalibrated {
                    Button("Reset", action: model.resetCalibration)
                }
                Button("Calibrate…", action: model.startCalibration)
                    .disabled(model.tabletName == nil)
            }
            if let message = model.calibrationMessage {
                Hint(message)
            }
        }
    }
}

struct CalibrationSheet: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        let step = model.calibrationStep ?? 0
        VStack(spacing: 18) {
            VStack(spacing: 6) {
                Text("Press the \(SettingsModel.cornerNames[step]) corner")
                    .font(.title3.weight(.semibold))
                Text("Push the tip into the corner of the marked area. \(step + 1) of 4.")
                    .foregroundStyle(.secondary)
            }
            TabletDrawing(model: model) { frame in
                ForEach(0..<4, id: \.self) { corner in
                    // Named as the person holds the tablet, which the drawing already shows.
                    let right = corner == 1 || corner == 2, bottom = corner >= 2
                    let point = CGPoint(x: frame.minX + (right ? frame.width : 0), y: frame.minY + (bottom ? frame.height : 0))
                    ZStack {
                        if corner == step {
                            Circle().fill(Color.accentColor.opacity(0.3)).frame(width: 34, height: 34)
                        }
                        Image(systemName: corner < step ? "checkmark.circle.fill" : "circle.fill")
                            .font(.system(size: corner == step ? 16 : 11))
                            .foregroundStyle(corner < step ? Color.green : corner == step ? Color.accentColor : Color.white.opacity(0.3))
                    }
                    .position(point)
                }
                if let raw = model.pen.raw {
                    // Uncalibrated on purpose: this is what is being measured.
                    let seen = model.config.leftHanded ? CGPoint(x: 1 - raw.x, y: 1 - raw.y) : raw
                    PenDot(point: seen, frame: frame, down: model.penDown, eraser: model.pen.eraser)
                }
            }
            .frame(width: 380, height: 380 / TabletGeometry.aspect)
            HStack {
                Hint("The pen won't move the cursor until you finish.")
                Spacer()
                Button("Cancel", role: .cancel, action: model.cancelCalibration)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 440)
    }
}

// MARK: - Diagnostics

private struct DiagnosticsPane: View {
    @ObservedObject var model: SettingsModel
    @StateObject private var log = LogTail()

    var body: some View {
        let pen = model.pen
        Card {
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 10) {
                GridRow {
                    Stat(title: "Tablet", value: model.tabletName.map(SettingsModel.shortName) ?? "None", ok: model.tabletName != nil)
                    Stat(title: "Driver", value: model.driverPID.map { "Running · \($0)" } ?? "Stopped", ok: model.driverPID != nil)
                    Stat(title: "Accessibility", value: model.trusted ? "Granted" : "Off", ok: model.trusted)
                }
                GridRow {
                    Stat(title: "Pen", value: !pen.inRange ? "Out of range" : pen.eraser ? "Eraser" : "Tip", ok: nil)
                    Stat(title: "Position", value: pen.raw.map { String(format: "%.3f, %.3f", $0.x, $0.y) } ?? "—", ok: nil)
                    Stat(title: "Pressure", value: pen.inRange ? String(format: "%.0f%%", pen.pressure * 100) : "—", ok: nil)
                }
            }
        }
        Card(title: "Log") {
            ScrollViewReader { proxy in
                ScrollView {
                    Text(log.text.isEmpty ? "Nothing logged yet." : log.text)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Color.clear.frame(height: 1).id("end")
                }
                .frame(height: 220)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
                .onChange(of: log.text) { _ in proxy.scrollTo("end") }
                .onAppear { proxy.scrollTo("end") }
            }
            HStack {
                Button("Restart Driver", action: model.restartDriver)
                Button("Open Log") { NSWorkspace.shared.open(LoginItem.log) }
                Spacer()
                Button("Uninstall…", role: .destructive, action: model.uninstall)
            }
        }
        .onAppear(perform: log.start)
        .onDisappear(perform: log.stop)
    }
}

private struct Stat: View {
    let title: String
    let value: String
    let ok: Bool?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 5) {
                if let ok {
                    Circle().fill(ok ? Color.green : Color.orange).frame(width: 6, height: 6)
                }
                Text(value).font(.body.weight(.medium)).monospacedDigit().lineLimit(1)
            }
        }
        .frame(minWidth: 150, alignment: .leading)
    }
}

/// The end of the driver's log, refreshed while Diagnostics is showing.
private final class LogTail: ObservableObject {
    @Published private(set) var text = ""
    private var timer: Timer?

    private static let bytes = 16_384
    private static let lines = 150

    func start() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func refresh() {
        guard let handle = try? FileHandle(forReadingFrom: LoginItem.log) else { return }
        defer { try? handle.close() }
        let end = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: end > UInt64(LogTail.bytes) ? end - UInt64(LogTail.bytes) : 0)
        let data = (try? handle.readToEnd()) ?? Data()
        let tail = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
            .suffix(LogTail.lines).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if tail != text { text = tail }
    }
}
