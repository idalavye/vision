import Foundation

/// The assistant as the lead over every session: it takes in what the core reports, keeps a log of what changed and
/// what it did, says what waits on the engineer, and decides on the actions that stay on this Mac.
///
/// A value type with no clock and no I/O of its own: the app hands it reports and the time, and carries out the effects
/// it returns. That keeps every rule here testable.
public struct Orchestrator: Sendable {
    public var spaces: SpaceList
    public var policy: LeadPolicy
    public private(set) var sessions: [LeadSession] = []
    /// Newest first.
    public private(set) var decisions: [Decision] = []

    /// A state the lead set (stopped or queued), and the core's state when it did, so the hold ends once the session
    /// moves again by itself.
    private struct Hold: Sendable {
        var state: LeadState
        /// The core has reported the session at rest since the hold began.
        var sawRest: Bool
    }

    private var holds: [String: Hold] = [:]
    /// The core's last word on each session.
    private var coreStates: [String: String] = [:]
    private var seen: [String: LeadState] = [:]
    private var primed = false
    private var nextId = 1

    /// The log keeps this many lines.
    public static let keep = 200

    public init(spaces: SpaceList = SpaceList(), policy: LeadPolicy = LeadPolicy(), decisions: [Decision] = []) {
        self.spaces = spaces
        self.policy = policy
        self.decisions = Array(decisions.prefix(Self.keep))
        nextId = (decisions.map(\.id).max() ?? 0) + 1
    }

    // MARK: Taking in reports

    /// Takes in what the core reports now. The first report only sets the scene: what was already so is not news.
    public mutating func observe(_ reports: [SessionReport], now: Date) {
        let ids = spaces.ids
        var next: [LeadSession] = []
        for report in reports {
            var core = LeadState(core: report.coreState)
            if var hold = holds[report.id] {
                if report.coreState != "working" { hold.sawRest = true }
                // At rest after the hold and working again: the engineer typed into it, or it started some other way.
                if hold.sawRest && report.coreState == "working" {
                    holds[report.id] = nil
                } else {
                    holds[report.id] = hold
                    core = hold.state
                }
            }
            coreStates[report.id] = report.coreState
            let parsed = SessionName.parse(report.name, spaces: ids)
            let folder = URL(fileURLWithPath: report.cwd).lastPathComponent
            let title = parsed.ref ?? report.name ?? (folder.isEmpty ? report.id : folder)
            next.append(LeadSession(
                id: report.id, tool: report.tool, title: title, name: report.name, ref: parsed.ref, space: parsed.space,
                state: core, lastLine: report.lastLine ?? "", lastActivity: report.lastActivity, taskId: report.taskId,
                cwd: report.cwd, connected: report.connected
            ))
        }
        next.sort { $0.lastActivity > $1.lastActivity }

        if primed {
            // Oldest change first, so the newest lands on top of the log.
            for session in next.reversed() {
                let before = seen[session.id]
                guard before != session.state else { continue }
                let label = describe(session)
                switch (before, session.state) {
                case (nil, _):
                    log(.started, session.id, "Watching \(label)\(where_(session)).", now)
                case (_, .waiting):
                    let line = session.lastLine.isEmpty ? "" : ": \(session.lastLine)"
                    log(.needsYou, session.id, "\(label) waits on you\(line)", now)
                case (.some(.working), .done):
                    log(.finished, session.id, "\(label) finished its run.", now)
                case (_, .working) where before == .waiting || before == .done:
                    log(.resumed, session.id, "\(label) is working again.", now)
                default:
                    break
                }
            }
        }
        seen = Dictionary(next.map { ($0.id, $0.state) }, uniquingKeysWith: { first, _ in first })
        holds = holds.filter { id, _ in seen[id] != nil }
        coreStates = coreStates.filter { id, _ in seen[id] != nil }
        sessions = next
        primed = true
    }

    // MARK: Reading

    public func session(_ id: String?) -> LeadSession? {
        guard let id else { return nil }
        return sessions.first { $0.id == id }
    }

    public func sessions(in space: String) -> [LeadSession] {
        sessions.filter { $0.space == space }
    }

    /// Sessions whose name names no space: shown under "Other".
    public var unspaced: [LeadSession] {
        sessions.filter { $0.space == nil || spaces.space($0.space) == nil }
    }

    public func count(_ state: LeadState) -> Int { sessions.filter { $0.state == state }.count }

    /// The one line under "Assistant": "watching 7 sessions".
    public var stateLine: String {
        let open = sessions.filter { $0.state != .done }.count
        guard !sessions.isEmpty else { return "no sessions yet" }
        return "watching \(open) session\(open == 1 ? "" : "s")"
    }

    /// What needs the engineer: sessions waiting on them, then tasks.
    public func waiting(tasks: [TaskReport]) -> [WaitingItem] {
        let fromSessions = sessions.filter { $0.state == .waiting }.map { session in
            WaitingItem(
                target: .session(session.id), ref: session.ref, title: session.title,
                need: session.lastLine.isEmpty ? "Its turn ended. It waits for your next message." : session.lastLine,
                context: [spaces.space(session.space)?.name, session.name].compactMap(\.self).joined(separator: " · ")
            )
        }
        let fromTasks = tasks.map { task in
            WaitingItem(target: .task(task.id), ref: task.key, title: task.title, need: task.need ?? "This task waits on you.", context: "Task")
        }
        return fromSessions + fromTasks
    }

    /// The headline over the assistant's screen.
    public func headline(tasks: [TaskReport]) -> String {
        let count = waiting(tasks: tasks).count
        switch count {
        case 0: return "Nothing waits on you."
        case 1: return "One thing waits on you."
        default: return "\(count) things wait on you."
        }
    }

    /// A summary the assistant can give without asking the AI service: counts by space and state.
    public func summary(tasks: [TaskReport]) -> String {
        guard !sessions.isEmpty || !tasks.isEmpty else { return "No sessions and nothing waiting." }
        var lines: [String] = []
        for space in spaces.spaces {
            let mine = sessions(in: space.id)
            guard !mine.isEmpty else { continue }
            let parts = LeadState.allCases.compactMap { state -> String? in
                let n = mine.filter { $0.state == state }.count
                return n == 0 ? nil : "\(n) \(state.word.lowercased())"
            }
            lines.append("\(space.name): \(parts.joined(separator: ", "))")
        }
        if !unspaced.isEmpty { lines.append("Other: \(unspaced.count)") }
        let waitingCount = waiting(tasks: tasks).count
        lines.append(waitingCount == 0 ? "Nothing waits on you." : "\(waitingCount) wait\(waitingCount == 1 ? "s" : "") on you.")
        return lines.joined(separator: "\n")
    }

    // MARK: Acting

    /// Decides on one action. Everything here stays on this Mac; the assistant may do it on its own only as far as the
    /// policy lets it, and starting a session needs its own switch because pi runs commands without asking.
    public mutating func perform(_ action: LeadAction, by actor: Actor, now: Date) -> Outcome {
        if actor == .assistant {
            if case .start(let space, let ref, _) = action, !policy.startsSessionsOnItsOwn {
                let decision = log(.held, nil, "Would start \(SessionName.make(space: space, ref: ref)), but starting sessions on its own is off.", now)
                return Outcome(allowed: false, decision: decision, effect: nil)
            }
            if !policy.smallDecisions, !isStart(action) {
                let decision = log(.held, sessionId(action), "Would \(verb(action)), but small decisions are left to you.", now)
                return Outcome(allowed: false, decision: decision, effect: nil)
            }
        }
        let by = actor == .you ? " (you)" : ""
        switch action {
        case .stop(let id):
            guard let session = session(id) else { return refused(id) }
            guard session.state == .working || session.state == .queued else {
                return Outcome(allowed: false, decision: nil, effect: nil)
            }
            hold(id, .stopped, now)
            let decision = log(.stopped, id, "Stopped \(describe(session))\(by).", now)
            return Outcome(allowed: true, decision: decision, effect: session.state == .working ? .stop(sessionId: id) : nil)
        case .queue(let id):
            guard let session = session(id) else { return refused(id) }
            hold(id, .queued, now)
            let decision = log(.queued, id, "Queued \(describe(session))\(by).", now)
            return Outcome(allowed: true, decision: decision, effect: nil)
        case .resume(let id):
            guard let session = session(id) else { return refused(id) }
            guard session.state == .stopped || session.state == .queued else {
                return Outcome(allowed: false, decision: nil, effect: nil)
            }
            release(id)
            let decision = log(.resumed, id, "Resumed \(describe(session))\(by).", now)
            return Outcome(allowed: true, decision: decision, effect: .send(sessionId: id, text: "Carry on from where you stopped.", mode: .comment))
        case .message(let id, let text, let mode):
            guard let session = session(id) else { return refused(id) }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return Outcome(allowed: false, decision: nil, effect: nil) }
            if mode == .steer { release(id) }
            let how = mode == .steer ? "Turned" : "Told"
            let decision = log(.messaged, id, "\(how) \(describe(session))\(by): \(Self.clip(trimmed, 120))", now)
            return Outcome(allowed: true, decision: decision, effect: .send(sessionId: id, text: trimmed, mode: mode))
        case .start(let space, let ref, let brief):
            guard spaces.space(space) != nil else { return refused(space) }
            let name = SessionName.make(space: space, ref: ref)
            let decision = log(.started, nil, "Started \(name)\(by).", now)
            return Outcome(allowed: true, decision: decision, effect: .start(name: name, brief: brief))
        }
    }

    /// A ready request from under the message box.
    public mutating func handle(_ request: QuickRequest, tasks: [TaskReport], now: Date) -> (answer: String, outcomes: [Outcome]) {
        switch request {
        case .summarise:
            return (summary(tasks: tasks), [])
        case .startQA:
            let held = sessions(in: Space.qa.id).filter { $0.state == .queued || $0.state == .stopped }
            let outcomes = held.map { perform(.resume($0.id), by: .you, now: now) }
            let started = outcomes.filter(\.allowed).count
            return (started == 0 ? "No QA session is queued or stopped." : "Resumed \(started) QA session\(started == 1 ? "" : "s").", outcomes)
        case .pauseReviews:
            let running = sessions(in: Space.review.id).filter { $0.state == .working || $0.state == .queued }
            let outcomes = running.map { perform(.stop($0.id), by: .you, now: now) }
            let stopped = outcomes.filter(\.allowed).count
            return (stopped == 0 ? "No review session is running." : "Stopped \(stopped) review session\(stopped == 1 ? "" : "s").", outcomes)
        }
    }

    /// A line the engineer or the app adds to the log, such as a draft made or a feedback note kept.
    @discardableResult
    public mutating func note(_ text: String, session: String? = nil, now: Date) -> Decision {
        log(.noted, session, text, now)
    }

    /// Something the assistant did elsewhere, such as through a tool in the chat, put in the log as what it was.
    @discardableResult
    public mutating func record(_ kind: Decision.Kind, session: String? = nil, text: String, now: Date) -> Decision {
        log(kind, session, text, now)
    }

    /// The log as the screen shows it: with quiet steps on, only what stands out and what was done.
    public var shownDecisions: [Decision] {
        guard policy.quietSteps else { return decisions }
        return decisions.filter { $0.standsOut || [.stopped, .resumed, .messaged, .queued].contains($0.kind) }
    }

    // MARK: Inside

    private func describe(_ session: LeadSession) -> String {
        session.name ?? session.title
    }

    private func where_(_ session: LeadSession) -> String {
        guard let space = spaces.space(session.space) else { return "" }
        return " in \(space.name)"
    }

    private func isStart(_ action: LeadAction) -> Bool {
        if case .start = action { return true }
        return false
    }

    private func sessionId(_ action: LeadAction) -> String? {
        switch action {
        case .stop(let id), .resume(let id), .queue(let id), .message(let id, _, _): id
        case .start: nil
        }
    }

    private func verb(_ action: LeadAction) -> String {
        let name = sessionId(action).flatMap { session($0) }.map(describe) ?? "a session"
        switch action {
        case .stop: return "stop \(name)"
        case .resume: return "resume \(name)"
        case .queue: return "queue \(name)"
        case .message: return "message \(name)"
        case .start(let space, let ref, _): return "start \(SessionName.make(space: space, ref: ref))"
        }
    }

    private mutating func hold(_ id: String, _ state: LeadState, _ now: Date) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        holds[id] = Hold(state: state, sawRest: (coreStates[id] ?? "idle") != "working")
        sessions[index].state = state
        seen[id] = state
    }

    private mutating func release(_ id: String) {
        holds[id] = nil
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        // Until the core reports again it is on its way.
        sessions[index].state = .working
        seen[id] = .working
    }

    private func refused(_ what: String) -> Outcome {
        Outcome(allowed: false, decision: nil, effect: nil)
    }

    @discardableResult
    private mutating func log(_ kind: Decision.Kind, _ session: String?, _ text: String, _ now: Date) -> Decision {
        let decision = Decision(id: nextId, at: now, kind: kind, sessionId: session, text: text)
        nextId += 1
        decisions.insert(decision, at: 0)
        if decisions.count > Self.keep { decisions.removeLast(decisions.count - Self.keep) }
        return decision
    }

    static func clip(_ text: String, _ limit: Int) -> String {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return line.count <= limit ? line : String(line.prefix(limit - 1)) + "…"
    }
}
