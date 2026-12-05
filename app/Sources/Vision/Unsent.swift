import SwiftUI

// Which boxes on screen hold something typed and not sent. Quitting would lose it, so "Install and relaunch" asks
// first. A box that leaves the screen has already lost its text, so it stops counting.

@MainActor
enum Unsent {
    fileprivate static var boxes: Set<UUID> = []
    static var any: Bool { !boxes.isEmpty }
}

private struct HoldsUnsent: ViewModifier {
    let unsent: Bool
    @State private var id = UUID()

    private func note() {
        if unsent { Unsent.boxes.insert(id) } else { Unsent.boxes.remove(id) }
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: unsent) { note() }
            .onAppear(perform: note)
            .onDisappear { Unsent.boxes.remove(id) }
    }
}

extension View {
    /// Put on a box you type into: `unsent` is true while it holds words of yours that are nowhere else.
    func holdsUnsent(_ unsent: Bool) -> some View { modifier(HoldsUnsent(unsent: unsent)) }
}
