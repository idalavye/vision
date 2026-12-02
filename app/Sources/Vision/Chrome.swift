import AppKit
import SwiftUI

/// Vision draws its own 44-point title bar, taller than the system's, so the traffic lights would sit above its
/// centre line. This grows the system title bar area to the same height and centres the three buttons in it, and
/// does so again whenever AppKit lays the title bar out afresh.
struct TitleBarChrome: NSViewRepresentable {
    static let barHeight: CGFloat = 44
    static let leading: CGFloat = 18

    func makeNSView(context: Context) -> ChromeView { ChromeView() }
    func updateNSView(_ view: ChromeView, context: Context) {}
}

final class ChromeView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        guard let window else { return }
        for name in [NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification, NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.didExitFullScreenNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(place), name: name, object: window)
        }
        place()
        // Once more after the first layout pass, which resets the buttons.
        DispatchQueue.main.async { [weak self] in self?.place() }
    }

    @objc private func place() {
        guard let window, !window.styleMask.contains(.fullScreen),
              let close = window.standardWindowButton(.closeButton),
              let minimise = window.standardWindowButton(.miniaturizeButton),
              let zoom = window.standardWindowButton(.zoomButton),
              let titleBar = close.superview,
              let container = titleBar.superview,
              let frameView = container.superview
        else { return }

        let height = TitleBarChrome.barHeight
        container.frame = CGRect(x: 0, y: frameView.bounds.height - height, width: frameView.bounds.width, height: height)
        titleBar.frame = container.bounds

        let step = max(minimise.frame.minX - close.frame.minX, close.frame.width + 6)
        let y = ((height - close.frame.height) / 2).rounded()
        for (index, button) in [close, minimise, zoom].enumerated() {
            button.setFrameOrigin(CGPoint(x: TitleBarChrome.leading + CGFloat(index) * step, y: y))
        }
    }
}
