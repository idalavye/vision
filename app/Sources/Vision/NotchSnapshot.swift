import AppKit
import SwiftUI

// The notch panel against screens made of numbers: the measuring, what is drawn, and where the pointer counts as on
// it. Nothing here reads the screen of the machine it runs on.

extension Snapshotter {
    /// A screen as `NSScreen` would describe it. `gap` is 0 for one without a notch.
    private struct MadeUpScreen {
        let name: String
        var frame: CGRect
        var safeTop: CGFloat = 0
        var gap: CGFloat = 0
        var menuBar: CGFloat = 0
        /// The width of the area left of the notch, where it is not half of what the notch leaves.
        var leftWidth: CGFloat?

        var left: CGRect? {
            gap == 0 ? nil : CGRect(x: frame.minX, y: frame.maxY - safeTop, width: leftWidth ?? ((frame.width - gap) / 2).rounded(.up), height: safeTop)
        }

        var right: CGRect? {
            left.map { CGRect(x: $0.maxX + gap, y: $0.minY, width: frame.maxX - $0.maxX - gap, height: safeTop) }
        }

        var metrics: NotchMetrics { .measure(frame: frame, safeTop: safeTop, left: left, right: right, menuBar: menuBar) }

        init(_ name: String, _ width: CGFloat, _ height: CGFloat, notch: CGSize = .zero, menuBar: CGFloat = 0, leftWidth: CGFloat? = nil, origin: CGPoint = .zero) {
            self.name = name
            frame = CGRect(origin: origin, size: CGSize(width: width, height: height))
            safeTop = notch.height
            gap = notch.width
            self.menuBar = menuBar
            self.leftWidth = leftWidth
        }
    }

    /// Screen sizes are real; where the notch sizes come from is said beside each. The ones marked made up have no
    /// published measurement, so only the rules are checked on them, never the numbers themselves.
    private static let screens: [MadeUpScreen] = [
        // Read from NSScreen on a 15-inch MacBook Air (Mac14,15).
        MadeUpScreen("15 Air default", 1710, 1107, notch: CGSize(width: 185, height: 33), menuBar: 33, leftWidth: 763),
        // notchbay.com/blog/macbook-notch-size, which says it measured it.
        MadeUpScreen("14 Pro default", 1512, 982, notch: CGSize(width: 185, height: 32)),
        // crestnotch.app/macbook-notch-dimensions, measured on one machine.
        MadeUpScreen("16 Pro more space", 2056, 1329, notch: CGSize(width: 220, height: 38), menuBar: 39, leftWidth: 918),
        // Made up from here to the screens without a notch.
        MadeUpScreen("16 Pro default", 1728, 1117, notch: CGSize(width: 185, height: 32)),
        MadeUpScreen("16 Pro larger text", 1168, 755, notch: CGSize(width: 125, height: 22)),
        MadeUpScreen("14 Pro more space", 1800, 1169, notch: CGSize(width: 220, height: 38)),
        MadeUpScreen("14 Pro larger text", 1147, 745, notch: CGSize(width: 140, height: 25)),
        MadeUpScreen("13 Air default", 1470, 956, notch: CGSize(width: 185, height: 32)),
        MadeUpScreen("13 Air more space", 1710, 1112, notch: CGSize(width: 215, height: 37)),
        MadeUpScreen("13 Air larger text", 1024, 666, notch: CGSize(width: 129, height: 21)),
        MadeUpScreen("15 Air more space", 1920, 1243, notch: CGSize(width: 208, height: 37)),
        MadeUpScreen("15 Air larger text", 1280, 829, notch: CGSize(width: 139, height: 25)),
        MadeUpScreen("notched, left of the main display", 1512, 982, notch: CGSize(width: 185, height: 32), origin: CGPoint(x: -1512, y: 98)),
        MadeUpScreen("external", 2560, 1440, menuBar: 25),
        MadeUpScreen("below the camera", 1512, 945, menuBar: 24),
        MadeUpScreen("menu bar never seen", 1920, 1080),
    ]

    static func notch(to folder: URL, model: AppModel) async {
        func check(_ ok: Bool, _ what: String) { print("notch: \(ok ? "ok" : "FAIL") \(what)") }

        let air = screens[0].metrics
        check(air.gap == 185 && air.height == 33 && air.centre == 855.5, "a 15-inch Air's notch is 185 by 33, half a point right of the middle")
        let big = screens[2].metrics
        check(big.gap == 220 && big.height == 38 && big.centre == 1028, "a 16-inch Pro with more space has a notch of 220 by 38")
        check(screens.filter { $0.gap > 0 }.allSatisfy { screen in
            let found = screen.metrics
            guard let left = screen.left, let right = screen.right else { return false }
            return found.height == screen.safeTop && found.gap == right.minX - left.maxX && found.centre == (left.maxX + right.minX) / 2 && found.top == screen.frame.maxY
        }, "on every notched screen the height is the safe area's, the width is the gap's and the middle is the gap's")
        let plain = screens.filter { $0.gap == 0 }.map(\.metrics)
        check(plain.map(\.height) == [25, 24, 32] && plain.allSatisfy { !$0.notched && $0.idle.width == 260 } && plain[0].centre == 1280,
              "without a notch there is a centred pill as tall as the menu bar, or 32 where none was seen")
        let half = MadeUpScreen("no areas", 1512, 982, notch: CGSize(width: 0, height: 32), menuBar: 24)
        check(!half.metrics.notched && half.metrics.height == 24, "a safe area with nothing beside it is not taken for a notch")
        check(screens.map(\.metrics).allSatisfy { $0.scale <= 1 && $0.scale >= 0.75 && 16 * $0.scale <= $0.height }
              && !screens[9].metrics.showsCount && screens[4].metrics.showsCount && air.scale == 1,
              "the strip shrinks to fit a short notch, and under 22 points drops the number")

        let main = MadeUpScreen("main", 2560, 1440, menuBar: 25)
        let laptop = MadeUpScreen("laptop", 1512, 982, notch: CGSize(width: 185, height: 32), origin: CGPoint(x: -1512, y: 0))
        let closedNotch = MadeUpScreen("laptop below the camera", 1512, 945, menuBar: 24)
        func picked(_ list: [(screen: MadeUpScreen, builtIn: Bool)]) -> String? {
            NotchMetrics.pick(list, builtIn: \.builtIn, notched: { $0.screen.metrics.notched })?.screen.name
        }
        check(picked([(main, false), (laptop, true)]) == "laptop", "the notched laptop wins over an external main display")
        check(picked([(main, false), (closedNotch, true)]) == "main" && picked([(main, false)]) == "main" && picked([]) == nil,
              "with no notch in sight, or the lid closed, the main display has it")

        // What is drawn, and where the pointer counts, on each screen.
        var drawnWrong: [String] = [], covered: [String] = [], missed: [String] = [], hanging: [String] = []
        for screen in screens {
            let metrics = screen.metrics
            let state = NotchState(metrics: metrics)
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: NotchPanel.size), styleMask: [.borderless], backing: .buffered, defer: false)
            let host = NSHostingView(rootView: NotchView(state: state).environment(model))
            window.contentView = host
            try? await Task.sleep(for: .milliseconds(250))
            guard let drawn = Drawing(host), let box = drawn.box else {
                drawnWrong.append(screen.name)
                continue
            }
            let panel = metrics.panelFrame(NotchPanel.size)
            let shape = box.offsetBy(dx: panel.minX, dy: 0)
            // A pixel's worth, for the edges macOS softens.
            let near = { (a: CGFloat, b: CGFloat) in abs(a - b) <= 1 }
            if !(near(box.minY, 0) && near(box.height, metrics.height) && near(box.width, metrics.idle.width) && near(shape.midX, metrics.centre)) {
                drawnWrong.append("\(screen.name) \(box)")
            }
            if metrics.notched, box.maxY > screen.safeTop + 0.5 { hanging.append(screen.name) }
            if metrics.notched {
                let camera = CGRect(x: metrics.centre - metrics.gap / 2 - panel.minX, y: 0, width: metrics.gap, height: metrics.height)
                // Black all through behind the camera, and something to see on both sides of it.
                if !drawn.isBlack(camera.insetBy(dx: 1, dy: 1))
                    || drawn.isBlack(CGRect(x: box.minX + 4, y: 3, width: camera.minX - box.minX - 5, height: metrics.height - 6))
                    || drawn.isBlack(CGRect(x: camera.maxX + 1, y: 3, width: box.maxX - camera.maxX - 5, height: metrics.height - 6)) {
                    covered.append(screen.name)
                }
            }
            let bottom = metrics.top - metrics.height
            let left = metrics.centre - metrics.idle.width / 2, right = metrics.centre + metrics.idle.width / 2
            let on = [CGPoint(x: metrics.centre, y: metrics.top), CGPoint(x: metrics.centre, y: bottom), CGPoint(x: left, y: metrics.top - 1), CGPoint(x: right, y: bottom)]
            let off = [CGPoint(x: metrics.centre, y: bottom - 0.5), CGPoint(x: left - 0.5, y: metrics.top - 1), CGPoint(x: right + 0.5, y: metrics.top - 1), CGPoint(x: metrics.centre, y: metrics.top + 2)]
            if !(on.allSatisfy(state.isOnIdle) && !off.contains(where: state.isOnIdle) && near(shape.minX, left) && near(shape.maxX, right)) {
                missed.append(screen.name)
            }
        }
        check(drawnWrong.isEmpty, "the idle shape is drawn at the measured size, centred on the notch \(drawnWrong)")
        check(hanging.isEmpty, "the idle shape never reaches below the safe area \(hanging)")
        check(covered.isEmpty, "the mark and the count sit beside the camera, never behind it \(covered)")
        check(missed.isEmpty, "the pointer is on the panel exactly where the shape is drawn \(missed)")

        // One state moved to another screen, as when the scaling changes or the lid closes.
        let moved = NotchState(metrics: air)
        moved.place(main.metrics)
        check(moved.metrics == main.metrics && moved.top == CGPoint(x: 1280, y: 1440) && moved.isOnIdle(CGPoint(x: 1280, y: 1416)) && !moved.isOnIdle(CGPoint(x: 855, y: 1100)),
              "a change of screen moves the shape and what the pointer is tested against")

        await notchPictures(to: folder, model: model)
    }

    private static func notchPictures(to folder: URL, model: AppModel) async {
        let cases: [(String, MadeUpScreen)] = [
            ("short", screens[6]), ("standard", screens[0]), ("tall", screens[2]), ("none", screens[13]), ("tiny", screens[9]),
        ]
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let suffix = appearance == .aqua ? "light" : "dark"
            for (name, screen) in cases {
                for open in [false, true] {
                    let window = NSWindow(contentRect: CGRect(origin: .zero, size: NotchPanel.size), styleMask: [.borderless], backing: .buffered, defer: false)
                    window.appearance = NSAppearance(named: appearance)
                    let metrics = screen.metrics
                    let view = NotchStage(metrics: metrics, panel: NotchView(state: NotchState(open: open, metrics: metrics))).environment(model)
                    let host = NSHostingView(rootView: view)
                    window.contentView = host
                    try? await Task.sleep(for: .milliseconds(700))
                    write(host, to: folder.appendingPathComponent("notch-\(name)-\(open ? "open" : "idle")-\(suffix).png"))
                }
            }
        }
    }

    /// A view's pixels, read in points from its top left corner.
    private struct Drawing {
        let bitmap: NSBitmapImageRep
        let scale: CGFloat

        @MainActor init?(_ view: NSView) {
            view.layoutSubtreeIfNeeded()
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            self.bitmap = bitmap
            scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
        }

        /// The smallest rectangle holding everything drawn.
        var box: CGRect? {
            var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
            for y in 0..<bitmap.pixelsHigh {
                for x in 0..<bitmap.pixelsWide where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 {
                    minX = min(minX, x)
                    maxX = max(maxX, x)
                    minY = min(minY, y)
                    maxY = max(maxY, y)
                }
            }
            guard maxX >= 0 else { return nil }
            return CGRect(x: CGFloat(minX) / scale, y: CGFloat(minY) / scale, width: CGFloat(maxX - minX + 1) / scale, height: CGFloat(maxY - minY + 1) / scale)
        }

        func isBlack(_ area: CGRect) -> Bool {
            for y in Int((area.minY * scale).rounded(.up))..<Int(area.maxY * scale) {
                for x in Int((area.minX * scale).rounded(.up))..<Int(area.maxX * scale) {
                    guard let colour = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
                    if colour.alphaComponent < 0.9 || max(colour.redComponent, colour.greenComponent, colour.blueComponent) > 0.1 { return false }
                }
            }
            return true
        }
    }
}

/// The panel over a drawn screen top: the menu bar, the hardware notch behind the panel, and its outline in front, so
/// that a shape that misses the notch shows.
private struct NotchStage: View {
    @Environment(\.colorScheme) private var colorScheme
    let metrics: NotchMetrics
    let panel: NotchView

    var body: some View {
        let dark = colorScheme == .dark
        let shift = metrics.shift(in: NotchPanel.size)
        let corners = UnevenRoundedRectangle(bottomLeadingRadius: metrics.radius, bottomTrailingRadius: metrics.radius)
        ZStack(alignment: .top) {
            Color(white: dark ? 0.22 : 0.72)
            Color(white: dark ? 0.32 : 0.9).frame(height: metrics.height)
            if metrics.notched { corners.fill(.black).frame(width: metrics.gap, height: metrics.height).offset(x: shift) }
            panel
            if metrics.notched { corners.stroke(.red, lineWidth: 0.5).frame(width: metrics.gap, height: metrics.height).offset(x: shift) }
        }
        .frame(width: NotchPanel.size.width, height: NotchPanel.size.height, alignment: .top)
    }
}
