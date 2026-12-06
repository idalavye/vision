import AppKit
import Carbon.HIToolbox
import SwiftUI

/// A borderless panel pinned to the top of the notched screen, over the notch, or else to the top of the main one. Its transparent area passes clicks
/// through, so only the black shape is interactive. The window stays at one size and the shape moves inside it.
///
/// The panel never becomes key and Vision is usually not the app in front, so it watches the mouse itself: monitors
/// for what goes to other apps and to Vision's windows, and a tracking area for what lands on the panel.
final class NotchPanel: NSPanel {
    static let size = CGSize(width: 560, height: 320)

    private let state = NotchState()
    private var monitors: [Any] = []
    /// The last menu bar height seen on each display. It keeps the pill from changing size while the bar is hidden.
    private var menuBars: [CGDirectDisplayID: CGFloat] = [:]
    private lazy var escape = EscapeKey { [weak self] in self?.state.close() }

    init(model: AppModel) {
        super.init(contentRect: CGRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 2)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        isMovable = false
        contentView = NSHostingView(rootView: NotchView(state: state).environment(model))
        contentView?.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
        // Escape is taken only from a panel the engineer clicked open, never from one the pointer merely rests on.
        state.changed = { [weak self] mode in self?.escape.hold(mode == .pinned) }
        reposition()
        NotificationCenter.default.addObserver(self, selector: #selector(reposition), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        // A menu bar hidden when Vision started, as in full screen, is first seen on another space.
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(reposition), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    }

    override var canBecomeKey: Bool { false }

    override func orderFrontRegardless() {
        super.orderFrontRegardless()
        watch()
    }

    override func orderOut(_ sender: Any?) {
        super.orderOut(sender)
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        state.reset()
    }

    override func mouseEntered(with event: NSEvent) { pointerMoved() }
    override func mouseExited(with event: NSEvent) { pointerMoved() }
    override func mouseMoved(with event: NSEvent) { pointerMoved() }

    private func pointerMoved() {
        guard isVisible else { return }
        state.pointerMoved()
    }

    private func watch() {
        guard monitors.isEmpty else { return }
        let presses: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
                MainActor.assumeIsolated { self?.pointerMoved() }
            },
            NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
                MainActor.assumeIsolated { self?.pointerMoved() }
                return event
            },
            NSEvent.addGlobalMonitorForEvents(matching: presses) { [weak self] _ in
                MainActor.assumeIsolated { self?.state.pressed() }
            },
            NSEvent.addLocalMonitorForEvents(matching: presses) { [weak self] event in
                MainActor.assumeIsolated { self?.state.pressed() }
                return event
            },
        ].compactMap { $0 }
    }

    @objc private func reposition() {
        guard let screen = NotchMetrics.pick(NSScreen.screens, builtIn: \.isBuiltIn, notched: { $0.notchMetrics(menuBar: 0).notched }) else { return }
        let bar = screen.menuBarHeight
        if bar > 0 { menuBars[screen.displayID] = bar }
        let metrics = screen.notchMetrics(menuBar: menuBars[screen.displayID] ?? 0)
        state.place(metrics)
        // Changed in place, never taken off the screen and put back, so nothing flickers.
        let target = metrics.panelFrame(Self.size)
        if frame != target { setFrame(target, display: true) }
        pointerMoved()
    }
}

/// The two shapes the panel takes, and how it moves between them. The idle one is measured: see `NotchMetrics`.
private enum NotchShape {
    static let openWidth: CGFloat = 500
    static let openPadding: CGFloat = 16
    static let openBottom: CGFloat = 14
    /// From the bottom of the idle shape to what only the open one shows.
    static let detailsGap: CGFloat = 10

    /// Springs damped enough to settle without a visible bounce. Turned round half way, they carry on from where
    /// the shape is.
    static let grow = Animation.spring(response: 0.4, dampingFraction: 0.9)
    static let shrink = Animation.spring(response: 0.34, dampingFraction: 1)
    /// The details follow the shape out and are gone before it is back.
    static let arrive = Animation.easeOut(duration: 0.22).delay(0.1)
    static let leave = Animation.easeOut(duration: 0.12)
    /// With Reduce Motion, one shape simply fades into the other.
    static let fade = Animation.easeInOut(duration: 0.15)
}

/// Whether the panel is open, and why. Resting the pointer on it opens it until the pointer leaves; a click opens it
/// until a click elsewhere, Escape, or a second click on its top strip.
@MainActor @Observable
final class NotchState {
    enum Mode { case closed, hovered, pinned }

    /// How long the pointer rests before the panel opens, so one on its way to the menu bar does not open it.
    static let intent = Duration.milliseconds(200)
    /// How long the pointer may be away before the panel closes.
    static let grace = Duration.milliseconds(400)
    /// Movement still counted as resting.
    private static let drift: CGFloat = 6
    /// How far outside the open shape still counts as on it.
    private static let reach: CGFloat = 12

    private(set) var mode: Mode {
        didSet { if mode != oldValue { changed?(mode) } }
    }
    var open: Bool { mode != .closed }

    @ObservationIgnored var changed: ((Mode) -> Void)?
    /// The screen's notch, which the view draws to and the pointer is tested against.
    private(set) var metrics: NotchMetrics
    /// The top centre of the shape, in screen coordinates.
    @ObservationIgnored private(set) var top: CGPoint
    @ObservationIgnored var openHeight: CGFloat
    @ObservationIgnored var pointer: () -> CGPoint = { NSEvent.mouseLocation }
    @ObservationIgnored private var pending: Task<Void, Never>?
    /// Where the pointer was when the wait to open began.
    @ObservationIgnored private var restingAt: CGPoint?
    /// Closed with the pointer still on it: it stays closed until the pointer has left.
    @ObservationIgnored private var held = false

    init(open: Bool = false, metrics: NotchMetrics = .unmeasured) {
        mode = open ? .pinned : .closed
        self.metrics = metrics
        top = CGPoint(x: metrics.centre, y: metrics.top)
        openHeight = metrics.height
    }

    func place(_ metrics: NotchMetrics) {
        top = CGPoint(x: metrics.centre, y: metrics.top)
        if metrics != self.metrics { self.metrics = metrics }
    }

    func pointerMoved() {
        let point = pointer()
        switch mode {
        case .closed:
            guard isOnIdle(point) else {
                held = false
                cancel()
                return
            }
            if held { return }
            if let restingAt, hypot(point.x - restingAt.x, point.y - restingAt.y) <= Self.drift { return }
            restingAt = point
            after(Self.intent) { state in
                // A button held down is a drag passing by, or a click that will speak for itself.
                if state.isOnIdle(state.pointer()), NSEvent.pressedMouseButtons == 0 { state.mode = .hovered }
            }
        case .hovered:
            if isOnOpen(point, reach: Self.reach) {
                cancel()
            } else if pending == nil {
                after(Self.grace) { state in
                    if !state.isOnOpen(state.pointer(), reach: Self.reach) { state.mode = .closed }
                }
            }
        case .pinned:
            break
        }
    }

    /// A mouse button went down somewhere on screen.
    func pressed() {
        if !open {
            cancel()
        } else if !isOnOpen(pointer(), reach: 0) {
            close()
        }
    }

    /// The top strip was clicked.
    func click() {
        if mode == .pinned {
            close()
        } else {
            cancel()
            mode = .pinned
        }
    }

    func close() {
        cancel()
        held = isOnIdle(pointer())
        mode = .closed
    }

    /// The panel was taken off the screen.
    func reset() {
        cancel()
        held = false
        mode = .closed
    }

    private func cancel() {
        pending?.cancel()
        pending = nil
        restingAt = nil
    }

    private func after(_ delay: Duration, _ work: @escaping @MainActor (NotchState) -> Void) {
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            pending = nil
            restingAt = nil
            work(self)
        }
    }

    func isOnIdle(_ point: CGPoint) -> Bool { isOn(point, metrics.idle, reach: 0) }

    private func isOnOpen(_ point: CGPoint, reach: CGFloat) -> Bool {
        isOn(point, CGSize(width: NotchShape.openWidth, height: openHeight), reach: reach)
    }

    /// Inclusive of the edges: a pointer pushed to the top of the screen sits exactly on the top one.
    private func isOn(_ point: CGPoint, _ size: CGSize, reach: CGFloat) -> Bool {
        abs(point.x - top.x) <= size.width / 2 + reach && point.y <= top.y + max(reach, 1) && point.y >= top.y - size.height - reach
    }
}

/// Escape for a panel that never takes the keyboard. A hot key needs no permission and moves no focus, but while it is
/// held the key does not reach the app in front.
@MainActor
private final class EscapeKey {
    private let action: () -> Void
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?

    init(action: @escaping () -> Void) { self.action = action }

    func hold(_ on: Bool) {
        if on, key == nil {
            if handler == nil {
                var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
                InstallEventHandler(GetEventDispatcherTarget(), { _, _, context in
                    let address = Int(bitPattern: context)
                    MainActor.assumeIsolated {
                        guard let context = UnsafeMutableRawPointer(bitPattern: address) else { return }
                        Unmanaged<EscapeKey>.fromOpaque(context).takeUnretainedValue().action()
                    }
                    return noErr
                }, 1, &pressed, Unmanaged.passUnretained(self).toOpaque(), &handler)
            }
            RegisterEventHotKey(UInt32(kVK_Escape), 0, EventHotKeyID(signature: 0x5653_4E4F, id: 1), GetEventDispatcherTarget(), 0, &key)
        } else if !on, let key {
            UnregisterEventHotKey(key)
            self.key = nil
        }
    }
}

/// Idle it is the notch widened on both sides, or a pill, with the mark and the waiting count. Open, it shows the first waiting task.
struct NotchView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var state: NotchState
    @State private var index = 0
    /// The natural height of what only the open shape shows, so the shape can grow to it.
    @State private var detailsHeight: CGFloat = 0

    init(state: NotchState) { _state = State(initialValue: state) }

    private var open: Bool { state.open }
    private var metrics: NotchMetrics { state.metrics }
    private var detailsTop: CGFloat { metrics.height + NotchShape.detailsGap }
    private var openHeight: CGFloat { detailsTop + detailsHeight + NotchShape.openBottom }

    private var fading: Animation? { reduceMotion ? nil : open ? NotchShape.arrive : NotchShape.leave }

    private var task: VTask? {
        let waiting = model.waiting
        return waiting.isEmpty ? nil : waiting[index % waiting.count]
    }

    private func show(_ id: String) {
        state.close()
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)
        if NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true }) == nil { openWindow(id: "main") }
        Task { await model.open(id) }
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                // With Reduce Motion the open and the closed shape are two views, so one fades into the other.
                shape
                    .id(reduceMotion && open)
                    .transition(.opacity)
            }
            .animation(reduceMotion ? NotchShape.fade : open ? NotchShape.grow : NotchShape.shrink, value: open)
            .animation(reduceMotion ? nil : NotchShape.grow, value: detailsHeight)
            // The notch is always black, so it always uses the dark palette.
            .environment(\.colorScheme, .dark)
            .offset(x: metrics.shift(in: NotchPanel.size))
            Spacer(minLength: 0)
        }
        .frame(width: NotchPanel.size.width, height: NotchPanel.size.height, alignment: .top)
        .onChange(of: open) { if open { index = 0 } }
        .onChange(of: openHeight, initial: true) { state.openHeight = openHeight }
    }

    /// Both states are always laid out, and only sizes, corners and opacity change between them, so a change of mind
    /// half way turns round from where it is.
    private var shape: some View {
        let width = open ? NotchShape.openWidth : metrics.idle.width
        let radius = open ? 24 : metrics.radius
        let corners = UnevenRoundedRectangle(bottomLeadingRadius: radius, bottomTrailingRadius: radius)
        return ZStack(alignment: .top) {
            strip
                .padding(.horizontal, open ? NotchShape.openPadding : 12)
                .frame(width: width)
            details
                .frame(width: NotchShape.openWidth - 2 * NotchShape.openPadding, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { detailsHeight = $0 }
                // Only the fade and the blur take their own timing; where things sit moves with the shape.
                .animation(fading) { $0.opacity(open ? 1 : 0).blur(radius: open || reduceMotion ? 0 : 6) }
                .allowsHitTesting(open)
                .accessibilityHidden(!open)
                .padding(.top, detailsTop)
        }
        .frame(width: width, height: open ? openHeight : metrics.height, alignment: .top)
        .foregroundStyle(P.text)
        .clipShape(corners)
        .background(.black, in: corners)
    }

    /// Idle, the middle of the strip is behind the camera: only the mark left of it and the count right of it show.
    private var strip: some View {
        let scale = metrics.scale
        let count = model.waiting.count
        return Button {
            state.click()
        } label: {
            HStack(spacing: 8) {
                Mark(size: 16 * scale)
                Text("vision").font(.system(size: 13 * scale, weight: .bold)).foregroundStyle(P.primary)
                    .fixedSize()
                    .animation(fading) { $0.opacity(open ? 1 : 0) }
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
                HStack(spacing: 5) {
                    Circle().fill(P.primary).frame(width: 6 * scale, height: 6 * scale)
                    // Three figures would reach under the camera.
                    if metrics.showsCount { Text(count > 99 ? "99+" : "\(count)").font(.system(size: 12 * scale, weight: .semibold)).fixedSize() }
                }
            }
            .frame(height: metrics.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Vision: \(count) waiting on you")
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.headline).font(.system(size: 15, weight: .semibold))
            if let task {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        TaskChip(id: task.id, key: task.key)
                        Text(task.title).font(.vMeta).foregroundStyle(P.textSecondary).lineLimit(1)
                    }
                    Text(task.last.isEmpty ? "No events yet." : task.last).font(.system(size: 14)).lineLimit(2)
                    HStack(spacing: 6) {
                        Button("Open task") { show(task.id) }.buttonStyle(ActionButtonStyle(primary: true))
                        if model.waiting.count > 1 {
                            Button("Next") { index += 1 }.buttonStyle(QuietButtonStyle())
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(P.bg, in: RoundedRectangle(cornerRadius: P.Radius.base))
                .overlay(RoundedRectangle(cornerRadius: P.Radius.base).strokeBorder(P.border))
            } else {
                Text("You are clear. This opens when something needs you.").font(.vMeta).foregroundStyle(P.textSecondary)
            }
        }
    }
}
