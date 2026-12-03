import SwiftUI

/// The newest item of a list that grows at the bottom. `mine` marks what you just sent from the message box.
struct Newest: Equatable {
    var id: AnyHashable
    var mine: Bool
}

/// A spot in such a list that it can be put back to: its end, or so far down from its start.
enum ScrollPlace: Equatable {
    case end
    case offset(CGFloat)
}

/// Keeps a scroll view on its newest item. It opens at the bottom and follows what arrives while you are there; once
/// you scroll up it leaves you where you are and offers "Latest". What you send always brings you down. The clear space
/// above the message box is the content's own bottom padding, since this goes to the edge and not to the last item.
struct FollowingBottom<Content: View>: View {
    var newest: Newest?
    /// An item asked for by name, once it is in the list. It wins over starting at the newest.
    var showing: AnyHashable?
    /// Start at the top instead: what is asked of you is up there. "Latest" and what you send still bring you down.
    var fromTop = false
    /// Something above the list is open and must stay put, such as the box that binds to a task.
    var holding = false
    /// Called when `showing` has been brought into view.
    var shown: () -> Void = {}
    /// Where you left this list, to start there instead.
    var resume: ScrollPlace?
    /// Told where the list is as it moves.
    var moved: (ScrollPlace) -> Void = { _ in }
    @ViewBuilder var content: Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var position = ScrollPosition(idType: Never.self)
    /// At or near the bottom, so what arrives is followed.
    @State private var pinned = true
    /// Something arrived while you were reading further up.
    @State private var unseen = false
    /// The first load has been placed, at the top or at the bottom.
    @State private var placed = false
    /// `resume` has been honoured, so from here the list is yours.
    @State private var resumed = false

    /// How far from the bottom still counts as being there.
    private static var near: CGFloat { 60 }

    private struct Place: Equatable {
        var offset: CGFloat
        var length: CGFloat
        var height: CGFloat
        var below: CGFloat
    }

    var body: some View {
        ScrollViewReader { proxy in
            list
                .task(id: showing) { await reveal(showing, with: proxy) }
                .task(id: newest == nil) { await putBack() }
        }
    }

    private var list: some View {
        content
            .scrollPosition($position)
            .defaultScrollAnchor(fromTop ? .top : .bottom, for: .initialOffset)
            // SwiftUI holds the end in place as the list or the room for it changes, in step with what changed it.
            .defaultScrollAnchor(pinned && !holding && !(fromTop && !placed) ? .bottom : .top, for: .sizeChanges)
            .onAppear {
                // A list that is already read when it appears starts at the top without waiting for a first load.
                if fromTop, newest != nil { pinned = false; placed = true }
            }
            .transaction { if reduceMotion { $0.animation = nil } }
            .onScrollGeometryChange(for: Place.self) { geometry in
                Place(
                    offset: geometry.contentOffset.y,
                    length: geometry.contentSize.height,
                    height: geometry.containerSize.height,
                    below: geometry.contentSize.height + geometry.contentInsets.bottom - geometry.visibleRect.maxY
                )
            } action: { old, new in
                // Until the list is back where it was left, where it happens to be says nothing.
                if newest != nil, resume == nil || resumed {
                    moved(new.below <= Self.near ? .end : .offset(new.offset))
                }
                if new.below <= Self.near {
                    pinned = true
                    unseen = false
                } else if new.offset < old.offset - 1, new.length == old.length, new.height == old.height {
                    // Only moving up by hand lets go: a new item, a scroll down or a sub-point jitter on the way must not.
                    pinned = false
                }
                // A taller message box or a smaller window must not cover the end.
                if pinned, !holding, new.height < old.height { position.scrollTo(edge: .bottom) }
            }
            .onChange(of: newest) { old, new in
                // Something asked for by name is where this change should end up, not the newest.
                guard let new, new.id != old?.id, showing == nil else { return }
                // A list going back to where you left it must not be sent to its end by its first load.
                if old == nil, resume != nil, !resumed {
                    placed = true
                    return
                }
                if old == nil, fromTop, !placed {
                    // The first load of a list that starts at the top stays there, and what arrives later is offered.
                    pinned = false
                    placed = true
                    return
                }
                placed = true
                // The first load is where you start, not something that arrived, so it does not travel there.
                if new.mine || old == nil {
                    toBottom(animated: old != nil)
                } else if !pinned {
                    unseen = true
                }
            }
            .overlay(alignment: .bottom) {
                // Softens the line where the list runs on under the message box. Clear of the scroller.
                LinearGradient(colors: [P.bg.opacity(0), P.bg], startPoint: .top, endPoint: .bottom)
                    .frame(height: 18)
                    .padding(.trailing, 16)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .overlay(alignment: .bottom) {
                if unseen {
                    Button { toBottom(animated: true) } label: {
                        Label("Latest", systemImage: "arrow.down")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(P.primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(P.bg, in: Capsule())
                            .overlay(Capsule().strokeBorder(P.border))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, 10)
                    .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: unseen)
    }

    private func reveal(_ item: AnyHashable?, with proxy: ScrollViewProxy) async {
        guard let item else { return }
        pinned = false
        // A list that has only just appeared, or only just got its items, needs a moment to lay them out.
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.3)) { proxy.scrollTo(item, anchor: .center) }
        shown()
    }

    private func putBack() async {
        guard let resume, !resumed, newest != nil, showing == nil else { return }
        // A list that has only just got its items needs a moment to lay them out.
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        placed = true
        resumed = true
        switch resume {
        case .end:
            pinned = true
            position.scrollTo(edge: .bottom)
        case .offset(let y):
            pinned = false
            position.scrollTo(y: y)
        }
    }

    private func toBottom(animated: Bool) {
        pinned = true
        unseen = false
        // On the next turn of the run loop, when the new item has its height.
        Task { @MainActor in
            withAnimation(!animated || reduceMotion ? nil : .easeOut(duration: 0.25)) { position.scrollTo(edge: .bottom) }
        }
    }
}
