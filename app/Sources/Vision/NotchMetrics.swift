import AppKit

/// Where the panel sits on one screen and how big its idle shape is. Made from plain numbers, so it can be checked
/// without a real screen. The notch differs by model and changes in points with the display's scaling, so nothing
/// about it is fixed.
struct NotchMetrics: Equatable {
    /// The width of the hardware notch; 0 on a screen without one.
    let gap: CGFloat
    /// The height of the idle shape: the notch's own, or the menu bar's.
    let height: CGFloat
    /// The middle of the notch, or of the screen, and the screen's top edge, in screen coordinates.
    let centre: CGFloat
    let top: CGFloat

    /// The pill's size where there is nothing to measure.
    static let pill = CGSize(width: 260, height: 32)
    /// The room on each side of the hardware notch for the mark on the left and the count on the right.
    static let ear: CGFloat = 48

    var notched: Bool { gap > 0 }
    var idle: CGSize { CGSize(width: notched ? gap + 2 * Self.ear : Self.pill.width, height: height) }
    /// The bottom corners keep their proportion, as the hardware's curve does when the screen is scaled.
    var radius: CGFloat { height * (notched ? 10 : 12) / Self.pill.height }
    /// How much the strip's text and glyphs shrink on a short notch. They never grow on a tall one.
    var scale: CGFloat { min(1, max(0.75, height / 30)) }
    /// Under this the number cannot be read, so only the mark and the dot remain.
    var showsCount: Bool { height >= 22 }

    /// `left` and `right` are the screen's unobscured areas beside the notch. Only their widths are used: each starts
    /// at its own edge of the screen. A screen with no notch, or one scaled to fit below the camera, has neither.
    static func measure(frame: CGRect, safeTop: CGFloat, left: CGRect?, right: CGRect?, menuBar: CGFloat) -> NotchMetrics {
        if safeTop > 0, let left, let right {
            let gap = frame.width - left.width - right.width
            if gap > 0 {
                return NotchMetrics(gap: gap, height: safeTop, centre: frame.minX + left.width + gap / 2, top: frame.maxY)
            }
        }
        return NotchMetrics(gap: 0, height: menuBar > 0 ? menuBar : pill.height, centre: frame.midX, top: frame.maxY)
    }

    /// Before any screen has been measured.
    static let unmeasured = measure(frame: CGRect(origin: .zero, size: pill), safeTop: 0, left: nil, right: nil, menuBar: 0)

    /// The panel starts on a whole point, because macOS would move it there anyway.
    func panelFrame(_ size: CGSize) -> CGRect {
        CGRect(x: (centre - size.width / 2).rounded(.down), y: top - size.height, width: size.width, height: size.height)
    }

    /// How far right of the panel's middle the shape is drawn, to make up for that rounding.
    func shift(in size: CGSize) -> CGFloat { centre - panelFrame(size).midX }

    /// The built-in screen with a notch if there is one, else the first, which is the main display of System Settings.
    static func pick<Screen>(_ screens: [Screen], builtIn: (Screen) -> Bool, notched: (Screen) -> Bool) -> Screen? {
        screens.first { builtIn($0) && notched($0) } ?? screens.first
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    var isBuiltIn: Bool { CGDisplayIsBuiltin(displayID) != 0 }

    /// 0 while the menu bar is hidden, as in full screen.
    var menuBarHeight: CGFloat { max(0, frame.maxY - visibleFrame.maxY) }

    func notchMetrics(menuBar: CGFloat) -> NotchMetrics {
        NotchMetrics.measure(frame: frame, safeTop: safeAreaInsets.top, left: auxiliaryTopLeftArea, right: auxiliaryTopRightArea, menuBar: menuBar)
    }
}
