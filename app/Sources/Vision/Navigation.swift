import SwiftUI

// Back and forward, as a browser has them: every screen you go to is remembered, with how far down a task you were.

/// Where you have been, nearest last, and what going back has left ahead of you.
struct History {
    struct Visit: Equatable {
        var route: AppModel.Route
        /// Where a task's flow was scrolled to. Nil opens it the way a task normally opens.
        var place: ScrollPlace?
    }

    var back: [Visit] = []
    var forward: [Visit] = []

    /// Far more than anyone retraces, and it keeps a window left open all week from growing without end.
    private static let limit = 50

    /// A new way on: what lay ahead is gone.
    mutating func leave(_ visit: Visit) {
        if back.last?.route != visit.route { back.append(visit) }
        if back.count > Self.limit { back.removeFirst() }
        forward = []
    }

    /// Takes out screens that no longer exist, and whatever that leaves doubled up: a step must always go somewhere.
    mutating func drop(showing current: AppModel.Route, where gone: (AppModel.Route) -> Bool) {
        for stack in [\History.back, \History.forward] {
            var kept: [Visit] = []
            for visit in self[keyPath: stack] where !gone(visit.route) && kept.last?.route != visit.route {
                kept.append(visit)
            }
            if kept.last?.route == current { kept.removeLast() }
            self[keyPath: stack] = kept
        }
    }
}

extension AppModel {
    /// Called for every change of screen that is not itself a step back or forward.
    func remember(leaving old: Route) {
        resume = nil
        var place: ScrollPlace?
        // Taken out, so that a later visit you do not scroll is not given this one's place.
        if case .task(let id) = old { place = scrollPlaces.removeValue(forKey: id) }
        if !isGone(old) { history.leave(History.Visit(route: old, place: place)) }
    }

    private func isGone(_ route: Route) -> Bool {
        switch route {
        case .task(let id), .review(let id, _): deletedTasks.contains(id)
        default: false
        }
    }

    func forgetVisits() {
        history.drop(showing: route, where: isGone)
    }

    func goBack() {
        guard let visit = history.back.popLast() else { return }
        history.forward.append(here())
        show(visit)
    }

    func goForward() {
        guard let visit = history.forward.popLast() else { return }
        history.back.append(here())
        show(visit)
    }

    private func here() -> History.Visit {
        var place: ScrollPlace?
        if case .task(let id) = route { place = scrollPlaces.removeValue(forKey: id) }
        return History.Visit(route: route, place: place)
    }

    /// Puts an earlier screen back, reading again what it shows.
    private func show(_ visit: History.Visit) {
        resume = nil
        retracing = true
        defer { retracing = false }
        switch visit.route {
        case .task(let id):
            taskProblem = nil
            eventToShow = nil
            if let place = visit.place { resume = (id, place) }
            route = visit.route
            // The list's copy has no flow, so it must not replace a task that is already read.
            if current?.id != id { current = tasks.first { $0.id == id } }
            Task { await refresh() }
        case .review(_, let ref):
            if review?.ref != ref {
                review = nil
                reviewThread = nil
            }
            reviewProblem = nil
            route = visit.route
            Task { await reloadReview() }
        default:
            route = visit.route
        }
    }

    /// What a screen is called in "Back to …".
    func name(of route: Route) -> String {
        switch route {
        case .home: "Home"
        case .chat: "chat"
        case .tasks: "Tasks"
        case .sessions: "Sessions"
        case .watching: "Watching"
        case .setup: "Settings"
        case .task(let id): key(of: id)
        case .review(let id, _): "\(key(of: id)) threads"
        }
    }
}

/// The two chevrons. They stay in place and dim when there is nowhere to go, so nothing shifts. The button style
/// comes from where they are placed.
struct HistoryButtons: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 0) {
            step("Back", symbol: "chevron.left", key: "[", to: model.history.back.last.map { "Back to \(model.name(of: $0.route))" }) { model.goBack() }
            step("Forward", symbol: "chevron.right", key: "]", to: model.history.forward.last.map { "Forward to \(model.name(of: $0.route))" }) { model.goForward() }
        }
    }

    private func step(_ label: String, symbol: String, key: Character, to destination: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 10, height: 15)
        }
        .disabled(destination == nil)
        .opacity(destination == nil ? 0.35 : 1)
        .keyboardShortcut(KeyEquivalent(key), modifiers: .command)
        .help("\(destination ?? label) (⌘\(String(key)))")
        .accessibilityLabel(label)
    }
}
