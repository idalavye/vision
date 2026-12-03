import SwiftUI

// The way home is Vision's own mark. There is one mark: it sits in the middle of Home, and everywhere else it waits in
// the title bar. Going home sends it back to the middle.

/// Vision's mark at any size, in the proportions of Home's `Orb`, so that one can turn into the other without a jump.
private struct HomeRings: View {
    var size: CGFloat
    var lineWidth: CGFloat
    var outer: Double
    var middle: Double
    /// How far the rings have opened past their resting size.
    var spread: CGFloat = 1

    var body: some View {
        ZStack {
            Circle().strokeBorder(P.primary.opacity(outer), lineWidth: lineWidth)
                .frame(width: size * spread, height: size * spread)
            Circle().strokeBorder(P.primary.opacity(middle), lineWidth: lineWidth)
                .frame(width: size * 0.65 * (1 + (spread - 1) * 0.6), height: size * 0.65 * (1 + (spread - 1) * 0.6))
            Circle().fill(P.primary).frame(width: size * 0.25, height: size * 0.25)
        }
        .frame(width: size, height: size)
    }

    static let barSize: CGFloat = 20
}

/// One window's journey home: where the mark starts, where it lands, and whether it is on its way.
@MainActor
@Observable
final class HomeFlight {
    nonisolated static let space = "homeFlight"

    /// The mark's place in the title bar.
    @ObservationIgnored fileprivate var bar: CGRect = .zero
    /// The large mark's place on Home, known once Home has been laid out.
    fileprivate var seat: CGRect?
    fileprivate var flying = false
    /// A new number gives the page a new identity, which is what fades the old screen into the new one.
    fileprivate var page = 0

    fileprivate func goHome(_ model: AppModel, reduceMotion: Bool) {
        guard model.route != .home else { return }
        if reduceMotion {
            // Nothing travels, not even the message box on its way back from a chat: one picture fades into the other.
            withAnimation(.easeInOut(duration: 0.25)) {
                page += 1
                model.route = .home
            }
            return
        }
        seat = nil
        flying = true
        // A chat keeps its page, so that its message box glides back the way it came.
        let keepsPage = model.route == .chat
        withAnimation(.spring(duration: 0.5, bounce: 0.1)) {
            if !keepsPage { page += 1 }
            model.route = .home
        }
    }

    fileprivate func land() {
        flying = false
        seat = nil
    }
}

/// Goes on the window's whole content: it holds the journey and draws the travelling mark above the title bar and the
/// page alike.
struct HomeFlightLayer: ViewModifier {
    @Environment(AppModel.self) private var model
    @State private var flight = HomeFlight()

    func body(content: Content) -> some View {
        content
            .overlay {
                if flight.flying, let seat = flight.seat {
                    FlyingMark(from: flight.bar, to: seat) { flight.land() }
                }
            }
            .coordinateSpace(.named(HomeFlight.space))
            .environment(flight)
            // Left again before it landed.
            .onChange(of: model.route) { if model.route != .home { flight.land() } }
    }
}

private struct FlyingMark: View {
    let from: CGRect
    let to: CGRect
    let landed: () -> Void
    @State private var arrived = false

    var body: some View {
        HomeRings(size: arrived ? to.width : from.width, lineWidth: arrived ? 1.5 : 1.25, outer: arrived ? 0.2 : 0.35, middle: arrived ? 0.5 : 0.75)
            .position(x: arrived ? to.midX : from.midX, y: arrived ? to.midY : from.midY)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear {
                withAnimation(.spring(duration: 0.5, bounce: 0.1)) { arrived = true } completion: { landed() }
            }
    }
}

/// Goes on everything under the title bar: on the way home the old screen fades while the new one settles into place.
struct HomeArrival: ViewModifier {
    @Environment(HomeFlight.self) private var flight: HomeFlight?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        ZStack {
            content
                .id(flight?.page ?? 0)
                .transition(reduceMotion ? .opacity : .asymmetric(insertion: .scale(scale: 0.98).combined(with: .opacity), removal: .opacity))
        }
    }
}

/// Goes on Home's large mark: says where it is, and stays out of sight until the travelling one lands on it.
struct HomeSeat: ViewModifier {
    @Environment(HomeFlight.self) private var flight: HomeFlight?

    func body(content: Content) -> some View {
        content
            .opacity(flight?.flying == true ? 0 : 1)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(HomeFlight.space)) } action: { flight?.seat = $0 }
    }
}

extension EnvironmentValues {
    /// Draws the title bar's mark as if the pointer were on it. Only snapshots set this.
    @Entry var homeMarkHovered = false
}

/// The title bar's way home. Away from Home it is the mark, breathing while something waits on you; under the pointer
/// its rings open and its name slides out. On Home there is nowhere to go, so only a faint dot marks its place.
struct HomeButton: View {
    @Environment(AppModel.self) private var model
    @Environment(HomeFlight.self) private var flight: HomeFlight?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var windowState
    @Environment(\.homeMarkHovered) private var forcedHover
    @State private var hovering = false

    private static let side: CGFloat = 28

    private var atHome: Bool { model.route == .home }
    private var open: Bool { !atHome && (hovering || forcedHover) }
    private var waiting: Bool { !model.waiting.isEmpty }

    var body: some View {
        Button {
            flight?.goHome(model, reduceMotion: reduceMotion)
        } label: {
            ZStack {
                if atHome {
                    Circle().fill(P.textSecondary.opacity(0.4)).frame(width: 5, height: 5)
                } else {
                    // The mark leaves at once when it flies; a second copy must not linger behind it.
                    mark.transition(reduceMotion ? .opacity : .identity)
                }
            }
            .frame(width: Self.side, height: Self.side)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressedMark())
        .keyboardShortcut("h", modifiers: [.command, .shift])
        .help("Home (⇧⌘H)")
        .accessibilityLabel("Home")
        .accessibilityValue(waiting ? model.headline : "")
        .accessibilityHidden(atHome)
        // Out of the keyboard's way too while there is nowhere to go.
        .disabled(atHome)
        .allowsHitTesting(!atHome)
        .onHover { hovering = $0 }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(HomeFlight.space)) } action: { frame in
            flight?.bar = frame.insetBy(dx: (Self.side - HomeRings.barSize) / 2, dy: (Self.side - HomeRings.barSize) / 2)
        }
        // An overlay takes no room, so nothing in the bar moves when the name appears.
        .overlay(alignment: .leading) {
            Text("Home")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(P.primary)
                .fixedSize()
                .offset(x: Self.side + (open || reduceMotion ? 4 : -4))
                .opacity(open ? 1 : 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: open)
        // The pointer's leaving goes unreported once the button stops taking it.
        .onChange(of: atHome) { if atHome { hovering = false } }
    }

    /// One slow breath every four seconds, redrawn no more often than it can be seen, and not at all in a window you
    /// are not using. With Reduce Motion the outer ring is simply stronger while something waits.
    private var mark: some View {
        let breathing = waiting && !open && !reduceMotion && windowState != .inactive
        return TimelineView(.animation(minimumInterval: 1 / 20, paused: !breathing)) { timeline in
            let breath = breathing ? (1 - cos(timeline.date.timeIntervalSinceReferenceDate * .pi / 2)) / 2 : 0
            HomeRings(
                size: HomeRings.barSize,
                lineWidth: 1.25,
                outer: open ? 0.5 : waiting && reduceMotion ? 0.6 : 0.3 + 0.3 * breath,
                middle: open ? 0.9 : 0.75,
                spread: open ? 1.25 : 1 + 0.1 * breath
            )
        }
    }
}

private struct PressedMark: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? P.primaryLight : .clear, in: Circle())
    }
}
