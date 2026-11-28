// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

/// Where things sit on a CTL-490, as fractions of the whole tablet: 200 × 160 mm, with a
/// 152 × 95 mm active area below a strip holding the four ExpressKeys. Rotated 180° for
/// Left-handed, so the drawing matches the tablet on the desk.
struct TabletGeometry {
    static let aspect = 200.0 / 160.0
    static let space = "tablet"

    let size: CGSize
    let flipped: Bool

    var activeArea: CGRect { place(CGRect(x: 0.12, y: 0.30, width: 0.76, height: 0.594)) }
    var logo: CGRect { place(CGRect(x: 0.42, y: 0.12, width: 0.16, height: 0.055)) }

    func key(_ index: Int) -> CGRect {
        let centres = [0.215, 0.335, 0.665, 0.785]
        return place(CGRect(x: centres[index] - 0.045, y: 0.12, width: 0.09, height: 0.055))
    }

    /// Under each key, where a real tablet would have nothing and this one shows the shortcut.
    func legend(_ index: Int) -> CGPoint {
        let key = key(index)
        return CGPoint(x: key.midX, y: key.midY + (flipped ? -1 : 1) * size.height * 0.085)
    }

    private func place(_ unit: CGRect) -> CGRect {
        let rect = flipped ? CGRect(x: 1 - unit.maxX, y: 1 - unit.maxY, width: unit.width, height: unit.height) : unit
        return CGRect(x: rect.minX * size.width, y: rect.minY * size.height,
                      width: rect.width * size.width, height: rect.height * size.height)
    }
}

/// The tablet itself, with whatever the pane puts on its active area.
struct TabletDrawing<Overlay: View>: View {
    @ObservedObject var model: SettingsModel
    var interactiveKeys = false
    var showLegends = false
    @ViewBuilder var overlay: (CGRect) -> Overlay

    var body: some View {
        GeometryReader { proxy in
            let geometry = TabletGeometry(size: proxy.size, flipped: model.config.leftHanded)
            let width = proxy.size.width
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: width * 0.05, style: .continuous)
                    .fill(LinearGradient(colors: [Color(white: 0.23), Color(white: 0.12)], startPoint: .top, endPoint: .bottom))
                    .overlay(RoundedRectangle(cornerRadius: width * 0.05, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
                    .shadow(color: .black.opacity(0.25), radius: 10, y: 5)

                surface(geometry.activeArea)

                Text("wacom")
                    .font(.system(size: max(8, width * 0.028), weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.3))
                    .rotationEffect(.degrees(model.config.leftHanded ? 180 : 0))
                    .position(x: geometry.logo.midX, y: geometry.logo.midY)

                ForEach(0..<Tablet.expressKeyCount, id: \.self) { index in
                    expressKey(index, geometry)
                }

                overlay(geometry.activeArea)
            }
            // Drags measure against the tablet, not against the handle being dragged, which
            // moves under the pointer and would feed its own movement back in.
            .coordinateSpace(name: TabletGeometry.space)
        }
        .aspectRatio(TabletGeometry.aspect, contentMode: .fit)
    }

    private func surface(_ rect: CGRect) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.035))
            CornerMarks().stroke(Color.white.opacity(0.35), lineWidth: 1.5)
        }
        .frame(width: rect.width, height: rect.height)
        .position(x: rect.midX, y: rect.midY)
    }

    @ViewBuilder
    private func expressKey(_ index: Int, _ geometry: TabletGeometry) -> some View {
        let rect = geometry.key(index)
        let held = model.pressed & (1 << UInt8(index)) != 0
        let recording = model.recording == index
        Capsule()
            .fill(held ? Color.accentColor : Color(white: 0.33))
            .overlay(Capsule().strokeBorder(recording ? Color.accentColor : Color.white.opacity(0.1), lineWidth: recording ? 2 : 1))
            .shadow(color: held ? Color.accentColor.opacity(0.6) : .clear, radius: 6)
            .frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)
            .onTapGesture { if interactiveKeys { model.toggleRecording(index) } }
            .animation(.easeOut(duration: 0.12), value: held)
        if showLegends {
            let point = geometry.legend(index)
            let label = recording ? "Type…" : KeyBinding(model.expressKey(index))?.label ?? "—"
            Text(label)
                .font(.system(size: max(10, geometry.size.width * 0.024), weight: .medium, design: .rounded))
                .foregroundStyle(recording ? Color.accentColor : Color.white.opacity(0.85))
                .lineLimit(1)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.white.opacity(recording ? 0.14 : 0.07)))
                .fixedSize()
                .position(point)
                .onTapGesture { if interactiveKeys { model.toggleRecording(index) } }
                .contextMenu {
                    Button("Record Shortcut") { model.toggleRecording(index) }
                    Button("Do Nothing") { model.setExpressKey(index, "") }
                }
        }
    }
}

/// The L-shaped marks printed at the corners of the active area.
private struct CornerMarks: Shape {
    func path(in rect: CGRect) -> Path {
        let length = min(rect.width, rect.height) * 0.08
        var path = Path()
        for (corner, dx, dy) in [(CGPoint(x: rect.minX, y: rect.minY), 1.0, 1.0), (CGPoint(x: rect.maxX, y: rect.minY), -1.0, 1.0),
                                 (CGPoint(x: rect.maxX, y: rect.maxY), -1.0, -1.0), (CGPoint(x: rect.minX, y: rect.maxY), 1.0, -1.0)] {
            path.move(to: CGPoint(x: corner.x + dx * length, y: corner.y))
            path.addLine(to: corner)
            path.addLine(to: CGPoint(x: corner.x, y: corner.y + dy * length))
        }
        return path
    }
}

/// The pen's position on the active area.
struct PenDot: View {
    let point: CGPoint
    let frame: CGRect
    let down: Bool
    let eraser: Bool

    var body: some View {
        Circle()
            .fill(eraser ? Color.orange : Color.white)
            .frame(width: down ? 11 : 7, height: down ? 11 : 7)
            .shadow(color: (eraser ? Color.orange : Color.accentColor).opacity(0.8), radius: down ? 6 : 3)
            .position(x: frame.minX + point.x * frame.width, y: frame.minY + point.y * frame.height)
            .allowsHitTesting(false)
    }
}

/// The chosen area on the active area, moved by dragging it and resized by its corners.
struct AreaEditor: View {
    @ObservedObject var model: SettingsModel
    let frame: CGRect
    @State private var draft: CGRect?
    @State private var dragStart: CGRect?

    private static let minimumSize = 0.1

    var body: some View {
        let area = draft ?? model.areaRect
        let used = usedArea(area)
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(Color.accentColor.opacity(0.22))
                .overlay(Rectangle().strokeBorder(Color.accentColor, lineWidth: 1.5))
                .frame(width: area.width * frame.width, height: area.height * frame.height)
                .position(place(CGPoint(x: area.midX, y: area.midY)))
                .gesture(drag { start, delta in
                    start.offsetBy(dx: min(max(delta.width, -start.minX), 1 - start.maxX),
                                   dy: min(max(delta.height, -start.minY), 1 - start.maxY))
                })
            if model.config.keepAspect, abs(used.width - area.width) + abs(used.height - area.height) > 0.002 {
                Rectangle()
                    .stroke(Color.white.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .frame(width: used.width * frame.width, height: used.height * frame.height)
                    .position(place(CGPoint(x: used.midX, y: used.midY)))
                    .allowsHitTesting(false)
            }
            ForEach(0..<4, id: \.self) { corner in
                Circle()
                    .fill(Color.white)
                    .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: 2))
                    .frame(width: 12, height: 12)
                    .position(place(CGPoint(x: corner == 1 || corner == 2 ? area.maxX : area.minX,
                                            y: corner >= 2 ? area.maxY : area.minY)))
                    .gesture(drag { start, delta in resized(start, corner: corner, by: delta) })
            }
        }
    }

    private func place(_ point: CGPoint) -> CGPoint {
        CGPoint(x: frame.minX + point.x * frame.width, y: frame.minY + point.y * frame.height)
    }

    private func usedArea(_ area: CGRect) -> CGRect {
        var config = model.config
        config.area = Config.values(area)
        return Pointer.usedArea(config, Pointer.bounds(for: config))
    }

    private func drag(_ change: @escaping (CGRect, CGSize) -> CGRect) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named(TabletGeometry.space))
            .onChanged { value in
                let start = dragStart ?? model.areaRect
                dragStart = start
                draft = change(start, CGSize(width: value.translation.width / frame.width,
                                             height: value.translation.height / frame.height))
            }
            .onEnded { _ in
                if let draft { model.setArea(draft) }
                draft = nil
                dragStart = nil
            }
    }

    private func resized(_ start: CGRect, corner: Int, by delta: CGSize) -> CGRect {
        let minimum = AreaEditor.minimumSize
        var minX = start.minX, minY = start.minY, maxX = start.maxX, maxY = start.maxY
        if corner == 1 || corner == 2 {
            maxX = min(max(start.maxX + delta.width, minX + minimum), 1)
        } else {
            minX = max(min(start.minX + delta.width, maxX - minimum), 0)
        }
        if corner >= 2 {
            maxY = min(max(start.maxY + delta.height, minY + minimum), 1)
        } else {
            minY = max(min(start.minY + delta.height, maxY - minimum), 0)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

/// The displays as macOS arranges them; click one to map the tablet to it.
struct ScreenMap: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        GeometryReader { proxy in
            let displays = model.displays
            let desktop = displays.map(\.frame).reduce(CGRect.null) { $0.union($1) }
            let scale = desktop.isNull ? 1 : min(proxy.size.width / desktop.width, proxy.size.height / desktop.height)
            let origin = CGPoint(x: (proxy.size.width - desktop.width * scale) / 2,
                                 y: (proxy.size.height - desktop.height * scale) / 2)
            let place = { (point: CGPoint) in
                CGPoint(x: origin.x + (point.x - desktop.minX) * scale, y: origin.y + (point.y - desktop.minY) * scale)
            }
            ZStack(alignment: .topLeading) {
                ForEach(displays, id: \.uuid) { display in
                    let selected = model.mapsTo(display.uuid)
                    let rect = display.frame
                    let topLeft = place(rect.origin)
                    ZStack(alignment: .top) {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(selected ? Color.accentColor.opacity(0.28) : Color.secondary.opacity(0.15))
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.4), lineWidth: selected ? 2 : 1)
                        if display.isMain {
                            // The menu bar, to tell the main display apart as macOS does.
                            Rectangle().fill(Color.primary.opacity(0.25)).frame(height: 4).padding(.horizontal, 2).padding(.top, 2)
                        }
                        Text(display.name)
                            .font(.caption2)
                            .foregroundStyle(selected ? Color.primary : Color.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                            .padding(6)
                            .frame(maxHeight: .infinity)
                    }
                    .frame(width: rect.width * scale - 3, height: rect.height * scale - 3)
                    .position(x: topLeft.x + rect.width * scale / 2, y: topLeft.y + rect.height * scale / 2)
                    .onTapGesture { model.setDisplay(display.uuid) }
                }
                if let cursor = model.screenPoint {
                    Image(systemName: "cursorarrow")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Color.primary)
                        .shadow(color: Color(nsColor: .windowBackgroundColor), radius: 1)
                        .position(place(cursor))
                        .offset(x: 4, y: 6)
                        .allowsHitTesting(false)
                }
            }
        }
    }
}

/// How pressure on the tip becomes pressure in apps: the Tip feel curve, where clicking starts,
/// and the pen's live pressure on it.
struct PressureCurve: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        let threshold = model.config.tipThreshold
        let live = model.pen.inRange ? model.pen.pressure : nil
        Canvas { context, size in
            let place = { (x: Double, y: Double) in CGPoint(x: x * size.width, y: (1 - y) * size.height) }
            for step in 1..<4 {
                let t = Double(step) / 4
                var grid = Path()
                grid.move(to: place(t, 0)); grid.addLine(to: place(t, 1))
                grid.move(to: place(0, t)); grid.addLine(to: place(1, t))
                context.stroke(grid, with: .color(.secondary.opacity(0.15)), lineWidth: 1)
            }
            var linear = Path()
            linear.move(to: place(0, 0)); linear.addLine(to: place(1, 1))
            context.stroke(linear, with: .color(.secondary.opacity(0.35)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))

            var curve = Path()
            for step in 0...100 {
                let x = Double(step) / 100
                let point = place(x, model.curved(x))
                if step == 0 { curve.move(to: point) } else { curve.addLine(to: point) }
            }
            var fill = curve
            fill.addLine(to: place(1, 0)); fill.addLine(to: place(0, 0)); fill.closeSubpath()
            context.fill(fill, with: .linearGradient(Gradient(colors: [Color.accentColor.opacity(0.25), Color.accentColor.opacity(0.02)]),
                                                     startPoint: place(0, 1), endPoint: place(0, 0)))
            context.stroke(curve, with: .color(.accentColor), lineWidth: 2.5)

            var line = Path()
            line.move(to: place(threshold, 0)); line.addLine(to: place(threshold, 1))
            context.stroke(line, with: .color(.red.opacity(0.7)), style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))

            if let live {
                let point = place(live, model.curved(live))
                let dot = Path(ellipseIn: CGRect(x: point.x - 6, y: point.y - 6, width: 12, height: 12))
                context.fill(dot, with: .color(live > threshold ? .accentColor : .secondary))
                context.stroke(dot, with: .color(.white), lineWidth: 2)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            Text("Pressure").font(.caption2).foregroundStyle(.secondary).padding(4)
        }
        .overlay(alignment: .topLeading) {
            Text("Output").font(.caption2).foregroundStyle(.secondary).padding(4)
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.06)))
    }
}

/// The Intuos pen (LP-190K) lying on its side: tapered grip, the long rocker switch whose front
/// half is the lower button, and no eraser, as the real one has none.
struct PenDrawing: View {
    let lower: Bool
    let upper: Bool
    let inRange: Bool
    let pressure: Double

    var body: some View {
        GeometryReader { proxy in
            // The real pen is about 13 times as long as it is thick.
            let length = min(proxy.size.width, proxy.size.height * 13)
            let thickness = length / 13
            let frame = CGRect(x: (proxy.size.width - length) / 2, y: (proxy.size.height - thickness) / 2,
                               width: length, height: thickness)
            ZStack(alignment: .topLeading) {
                // Contact shadow on the desk.
                Ellipse()
                    .fill(Color.black.opacity(0.22))
                    .frame(width: length * 0.9, height: thickness * 0.35)
                    .blur(radius: 6)
                    .position(x: frame.midX + length * 0.03, y: frame.maxY + thickness * 0.25)

                PenShape.nib(in: frame)
                    .fill(LinearGradient(colors: [Color(white: 0.75), Color(white: 0.42), Color(white: 0.6)],
                                         startPoint: .top, endPoint: .bottom))
                PenShape.body(in: frame)
                    .fill(LinearGradient(stops: [.init(color: Color(white: 0.36), location: 0),
                                                 .init(color: Color(white: 0.16), location: 0.38),
                                                 .init(color: Color(white: 0.07), location: 0.8),
                                                 .init(color: Color(white: 0.17), location: 1)],
                                         startPoint: .top, endPoint: .bottom))
                PenShape.body(in: frame)
                    .stroke(Color.white.opacity(0.08), lineWidth: 0.75)
                // Specular streak along the barrel.
                Capsule()
                    .fill(LinearGradient(colors: [.white.opacity(0), .white.opacity(0.22), .white.opacity(0)],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: length * 0.62, height: thickness * 0.09)
                    .position(x: frame.minX + length * 0.6, y: frame.minY + thickness * 0.24)

                rocker(frame, thickness)

                // The nib lights up with pressure while the pen is over the tablet.
                Circle()
                    .fill(inRange ? Color.accentColor : Color(white: 0.5))
                    .frame(width: thickness * 0.22, height: thickness * 0.22)
                    .shadow(color: inRange ? Color.accentColor.opacity(0.4 + pressure * 0.6) : .clear, radius: 4 + pressure * 8)
                    .position(x: frame.minX + thickness * 0.08, y: frame.midY)
            }
        }
    }

    private func rocker(_ frame: CGRect, _ thickness: Double) -> some View {
        let width = frame.width * 0.15, height = thickness * 0.26
        let x = frame.minX + frame.width * 0.215, y = frame.minY + thickness * 0.02
        return ZStack(alignment: .topLeading) {
            Capsule()
                .fill(Color(white: 0.05))
                .frame(width: width + 3, height: height + 3)
                .position(x: x + width / 2, y: y + height / 2)
            HStack(spacing: 1.5) {
                half(lower, leading: true)
                half(upper, leading: false)
            }
            .frame(width: width, height: height)
            .clipShape(Capsule())
            .position(x: x + width / 2, y: y + height / 2)
            Text("Lower")
                .font(.caption2)
                .foregroundStyle(lower ? Color.accentColor : .secondary)
                .position(x: x + width * 0.25, y: y - 11)
            Text("Upper")
                .font(.caption2)
                .foregroundStyle(upper ? Color.accentColor : .secondary)
                .position(x: x + width * 0.75, y: y - 11)
        }
    }

    private func half(_ held: Bool, leading: Bool) -> some View {
        Rectangle()
            .fill(held ? AnyShapeStyle(Color.accentColor)
                       : AnyShapeStyle(LinearGradient(colors: [Color(white: 0.42), Color(white: 0.2)], startPoint: .top, endPoint: .bottom)))
            .shadow(color: held ? Color.accentColor.opacity(0.8) : .clear, radius: 5)
            .animation(.easeOut(duration: 0.12), value: held)
    }
}

/// The pen's outline in a frame as long as the pen and as tall as it is thick, nib on the left.
private enum PenShape {
    static func nib(in f: CGRect) -> Path {
        var path = Path()
        let r = f.height / 2
        path.move(to: CGPoint(x: f.minX, y: f.midY))
        path.addLine(to: CGPoint(x: f.minX + f.width * 0.045, y: f.midY - r * 0.26))
        path.addLine(to: CGPoint(x: f.minX + f.width * 0.045, y: f.midY + r * 0.26))
        path.closeSubpath()
        return path
    }

    static func body(in f: CGRect) -> Path {
        let r = f.height / 2
        let x = { (t: Double) in f.minX + f.width * t }
        var path = Path()
        // Top edge: from the collar round the nib, along the tapered grip, down the barrel.
        path.move(to: CGPoint(x: x(0.045), y: f.midY - r * 0.26))
        path.addQuadCurve(to: CGPoint(x: x(0.2), y: f.midY - r * 0.9), control: CGPoint(x: x(0.11), y: f.midY - r * 0.5))
        path.addQuadCurve(to: CGPoint(x: x(0.86), y: f.midY - r), control: CGPoint(x: x(0.5), y: f.midY - r * 1.04))
        // Rounded back end.
        path.addQuadCurve(to: CGPoint(x: x(1), y: f.midY), control: CGPoint(x: x(0.995), y: f.midY - r * 0.92))
        path.addQuadCurve(to: CGPoint(x: x(0.86), y: f.midY + r), control: CGPoint(x: x(0.995), y: f.midY + r * 0.92))
        // And back along the bottom edge.
        path.addQuadCurve(to: CGPoint(x: x(0.2), y: f.midY + r * 0.9), control: CGPoint(x: x(0.5), y: f.midY + r * 1.04))
        path.addQuadCurve(to: CGPoint(x: x(0.045), y: f.midY + r * 0.26), control: CGPoint(x: x(0.11), y: f.midY + r * 0.5))
        path.closeSubpath()
        return path
    }
}
