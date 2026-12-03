import SwiftUI

extension AppModel {
    /// The event asked for, once the task's flow actually holds it: the flow is read after the task is on screen.
    func eventToShow(in task: VTask) -> AnyHashable? {
        guard let wanted = eventToShow, task.flow?.contains(where: { $0.id == wanted }) == true else { return nil }
        return wanted
    }
}

/// A soft tint behind the event you asked for, gone after a moment. It only draws behind the event, so nothing moves.
struct EventMark: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var id: Int
    /// The last event has no gap under it for the tint to stop short in.
    var last: Bool
    @State private var lit = false
    /// How many times this event was asked for, so that asking again starts the moment over.
    @State private var asked = 0

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: P.Radius.md)
                    .fill(P.primaryLight)
                    .padding(.horizontal, -12)
                    .padding(.top, -10)
                    .padding(.bottom, last ? -10 : 16)
                    .opacity(lit ? 1 : 0)
            }
            .onChange(of: model.eventToShow, initial: true) { _, wanted in
                guard wanted == id else { return }
                lit = true
                asked += 1
            }
            .task(id: asked) {
                guard asked > 0 else { return }
                try? await Task.sleep(for: .milliseconds(1800))
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.6)) { lit = false }
            }
    }
}
