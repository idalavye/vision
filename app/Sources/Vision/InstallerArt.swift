import AppKit
import SwiftUI

/// `Vision --installer-art <folder>` draws the disk image's art: the window background at 1x and 2x, and the volume
/// icon as an .iconset folder. `app/scripts/make-installer-art.sh` runs it; like the app icon, the results are
/// committed. Fixed colours throughout: a disk image does not follow the appearance.
extension Snapshotter {
    static var installerArtFolder: URL? {
        let arguments = CommandLine.arguments
        guard let flag = arguments.firstIndex(of: "--installer-art"), arguments.indices.contains(flag + 1) else { return nil }
        return URL(fileURLWithPath: arguments[flag + 1])
    }

    static func writeInstallerArt(to folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for scale in [1, 2] {
            let renderer = ImageRenderer(content: InstallerBackgroundArt())
            renderer.scale = CGFloat(scale)
            guard let image = renderer.cgImage else { continue }
            let bitmap = NSBitmapImageRep(cgImage: image)
            // The size in points gives the 2x file its 144 dpi.
            bitmap.size = InstallerBackgroundArt.canvas
            let name = scale == 2 ? "background@2x.png" : "background.png"
            try? bitmap.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name))
        }
        writeIconset(VolumeIconArt(), to: folder.appendingPathComponent("VolumeIcon.iconset"))
    }
}

private func hex(_ value: UInt32) -> Color {
    Color(.sRGB, red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
}

private let ink = hex(0x0369A1)

/// The window behind the two icons: Vision's dot skips across the water from the app to Applications.
/// The icon positions are the ones `app/scripts/dmg/layout.py` writes; change them together.
struct InstallerBackgroundArt: View {
    /// Taller than the window's content, so a shorter title bar never shows a bare strip.
    static let canvas = CGSize(width: 660, height: 440)
    private static let app = CGPoint(x: 170, y: 200)
    private static let applications = CGPoint(x: 490, y: 200)
    private static let horizon: CGFloat = 224
    /// Finder draws the names in the system's label colour, black or white. This tone (Theme's light textSecondary)
    /// keeps both above 4.4:1.
    private static let plate = hex(0x4A7A96)
    private static let labelY: CGFloat = 283

    var body: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(colors: [hex(0xFBFDFF), hex(0xE7F2F9)], startPoint: .top, endPoint: .bottom)
                .frame(width: Self.canvas.width, height: Self.horizon)
            LinearGradient(colors: [hex(0xD3E7F3), hex(0xBCD7E9)], startPoint: .top, endPoint: .bottom)
                .frame(width: Self.canvas.width, height: Self.canvas.height - Self.horizon)
                .offset(y: Self.horizon)

            Canvas { context, _ in
                water(in: &context)
                skip(in: &context)
            }
            .frame(width: Self.canvas.width, height: Self.canvas.height)

            Text("Drag Vision to Applications")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(hex(0x0A2540))
                .position(x: Self.canvas.width / 2, y: 62)

            ForEach([Self.app.x, Self.applications.x], id: \.self) { x in
                Capsule()
                    .fill(Self.plate)
                    .frame(width: 128, height: 24)
                    .position(x: x, y: Self.labelY)
            }
        }
        .frame(width: Self.canvas.width, height: Self.canvas.height, alignment: .topLeading)
        .clipped()
    }

    private func ring(_ context: inout GraphicsContext, _ centre: CGPoint, width: CGFloat, opacity: Double, line: CGFloat = 1.5) {
        let height = width * 0.24
        let oval = Path(ellipseIn: CGRect(x: centre.x - width / 2, y: centre.y - height / 2, width: width, height: height))
        context.stroke(oval, with: .color(ink.opacity(opacity)), lineWidth: line)
    }

    private func water(in context: inout GraphicsContext) {
        context.fill(Path(CGRect(x: 0, y: Self.horizon, width: Self.canvas.width, height: 1)), with: .color(ink.opacity(0.12)))
        for x in [Self.app.x, Self.applications.x] {
            for (width, opacity) in [(CGFloat(172), 0.34), (232, 0.2), (300, 0.1)] {
                ring(&context, CGPoint(x: x, y: 272), width: width, opacity: opacity)
            }
        }
        // A few quiet ripples further out.
        ring(&context, CGPoint(x: 330, y: 352), width: 120, opacity: 0.14)
        ring(&context, CGPoint(x: 330, y: 352), width: 64, opacity: 0.2)
    }

    /// Three hops, each smaller than the last, as a skipped stone makes them.
    private func skip(in context: inout GraphicsContext) {
        let touches = [CGPoint(x: 247, y: 216), CGPoint(x: 316, y: 232), CGPoint(x: 369, y: 232), CGPoint(x: 408, y: 214)]
        let heights: [CGFloat] = [62, 40, 26]
        var control = CGPoint.zero
        for (index, height) in heights.enumerated() {
            let from = touches[index], to = touches[index + 1]
            control = CGPoint(x: (from.x + to.x) / 2, y: min(from.y, to.y) - height * 2 + 12)
            var hop = Path()
            hop.move(to: from)
            hop.addQuadCurve(to: to, control: control)
            // The last hop stops short of the arrowhead.
            let drawn = index == heights.count - 1 ? hop.trimmedPath(from: 0, to: 0.82) : hop
            context.stroke(drawn, with: .color(ink), style: StrokeStyle(lineWidth: 4, lineCap: .round, dash: [0.1, 10]))
        }
        for (index, touch) in touches[1...2].enumerated() {
            let size = CGFloat(1) - CGFloat(index) * 0.25
            ring(&context, touch, width: 34 * size, opacity: 0.55)
            ring(&context, touch, width: 58 * size, opacity: 0.24)
            context.fill(Path(ellipseIn: CGRect(x: touch.x - 4 * size, y: touch.y - 3 * size, width: 8 * size, height: 6 * size)), with: .color(ink))
        }

        let tip = touches[3]
        let angle = atan2(tip.y - control.y, tip.x - control.x)
        var head = Path()
        for (index, turn) in [CGFloat.pi * 0.8, 0, -CGFloat.pi * 0.8].enumerated() {
            let point = turn == 0 ? tip : CGPoint(x: tip.x + cos(angle + turn) * 14, y: tip.y + sin(angle + turn) * 14)
            if index == 0 { head.move(to: point) } else { head.addLine(to: point) }
        }
        context.stroke(head, with: .color(ink), style: StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round))
    }
}

/// The mounted volume's icon: a drive seen from the front and above, with Vision's mark lying on its lid.
struct VolumeIconArt: View {
    private static let lid = [CGPoint(x: 226, y: 170), CGPoint(x: 798, y: 170), CGPoint(x: 920, y: 690), CGPoint(x: 104, y: 690)]

    /// A polygon with rounded corners.
    private static func rounded(_ points: [CGPoint], _ radius: CGFloat) -> Path {
        var path = Path()
        let last = points[points.count - 1]
        path.move(to: CGPoint(x: (last.x + points[0].x) / 2, y: (last.y + points[0].y) / 2))
        for (index, corner) in points.enumerated() {
            path.addArc(tangent1End: corner, tangent2End: points[(index + 1) % points.count], radius: radius)
        }
        path.closeSubpath()
        return path
    }

    var body: some View {
        ZStack {
            // The body, reaching below the lid to make the front face.
            Self.rounded([CGPoint(x: 104, y: 590), CGPoint(x: 920, y: 590), CGPoint(x: 920, y: 854), CGPoint(x: 104, y: 854)], 72)
                .fill(LinearGradient(colors: [hex(0x7FA9C4), hex(0x3F6B87)], startPoint: UnitPoint(x: 0.5, y: 0.66), endPoint: UnitPoint(x: 0.5, y: 0.84)))
                .shadow(color: .black.opacity(0.28), radius: 20, y: 16)
            Self.rounded(Self.lid, 76)
                .fill(LinearGradient(colors: [hex(0xF9FDFF), hex(0xD0E4F0)], startPoint: UnitPoint(x: 0.5, y: 0.17), endPoint: UnitPoint(x: 0.5, y: 0.68)))
                .shadow(color: hex(0x0A2540).opacity(0.25), radius: 6, y: 6)
            Self.rounded(Self.lid, 76)
                .stroke(.white.opacity(0.9), lineWidth: 6)

            // The app icon's rings, flattened onto the lid.
            ZStack {
                Circle().strokeBorder(ink.opacity(0.22), lineWidth: 30).frame(width: 520, height: 520)
                Circle().strokeBorder(ink.opacity(0.55), lineWidth: 30).frame(width: 336, height: 336)
                Circle().fill(ink).frame(width: 140, height: 140)
            }
            .scaleEffect(x: 1, y: 0.68)
            .position(x: 512, y: 432)

            Capsule().fill(hex(0x0A2540).opacity(0.45)).frame(width: 300, height: 26).position(x: 360, y: 772)
            Circle().fill(hex(0x58D391)).frame(width: 40, height: 40)
                .shadow(color: hex(0x58D391).opacity(0.9), radius: 14)
                .position(x: 812, y: 772)
        }
        .frame(width: AppIconArt.canvas, height: AppIconArt.canvas)
    }
}
