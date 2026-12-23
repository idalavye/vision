import AppKit
import Observation
import SwiftUI
import VisionLead

/// The lead's screen state: the orchestrator over every session, what is in focus, the side panel, and the runs read so
/// far. The orchestrator decides; this carries its effects out through the core and keeps what should outlast a run.
@MainActor
@Observable
final class LeadModel {
    static let shared = LeadModel()

    enum Focus: Hashable {
        case assistant
        case session(String)
    }

    enum PanelTab: String, CaseIterable, Identifiable {
        case live, sources, terminal, settings
        var id: String { rawValue }
        var label: String {
            switch self {
            case .live: "Live"
            case .sources: "Sources"
            case .terminal: "Terminal"
            case .settings: "Settings"
            }
        }
    }

    private(set) var orchestrator: Orchestrator
    var focus: Focus = .assistant
    var sidebarShown = true { didSet { Settings.setFlag(sidebarShown, for: "lead.sidebar") } }
    var panelShown = true { didSet { Settings.setFlag(panelShown, for: "lead.panel") } }
    var panelTab: PanelTab = .live
    /// Spaces folded in the sidebar.
    var folded: Set<String> = []
    /// Each session's run, as last read.
    var runs: [String: SessionRun] = [:]
    var runProblems: [String: String] = [:]
    /// A session's flow keeps its newest step in view.
    var following = true
    /// How the session's message box sends.
    var mode: MessageMode = .comment
    /// One line under a message box after a send: what happened, or why nothing did.
    var note: (text: String, failed: Bool)?
    /// The sheet for a new session, with the space it opens in.
    var starting: String?
    /// A brief the sheet starts with, when a stuck session's card opened it.
    var startingBrief: String?

    /// Appearance → space icons in the sidebar, and a monospaced session flow.
    var spaceIcons = true { didSet { Settings.setFlag(spaceIcons, for: "lead.spaceIcons") } }
    var monoFlow = false { didSet { Settings.setFlag(monoFlow, for: "lead.monoFlow") } }

    @ObservationIgnored private var lastReports: [SessionReport] = []
    @ObservationIgnored private var reading: Set<String> = []

    init() {
        let decoder = JSONDecoder()
        func stored<T: Decodable>(_ key: String, as type: T.Type) -> T? {
            Settings.string(key).flatMap { try? decoder.decode(T.self, from: Data($0.utf8)) }
        }
        orchestrator = Orchestrator(
            spaces: stored("lead.spaces", as: SpaceList.self) ?? SpaceList(),
            policy: stored("lead.policy", as: LeadPolicy.self) ?? LeadPolicy(),
            decisions: Snapshotter.writesPictures ? [] : (stored("lead.decisions", as: [Decision].self) ?? [])
        )
        sidebarShown = Settings.flag("lead.sidebar", default: true)
        panelShown = Settings.flag("lead.panel", default: true)
        spaceIcons = Settings.flag("lead.spaceIcons", default: true)
        monoFlow = Settings.flag("lead.monoFlow")
    }

    // MARK: Reading

    var spaces: [Space] { orchestrator.spaces.spaces }
    var policy: LeadPolicy { orchestrator.policy }
    var sessions: [LeadSession] { orchestrator.sessions }
    var decisions: [Decision] { orchestrator.shownDecisions }

    var focusedSession: LeadSession? {
        if case .session(let id) = focus { return orchestrator.session(id) }
        return nil
    }

    func tasks(_ app: AppModel) -> [TaskReport] {
        app.waiting.map { task in
            TaskReport(id: task.id, key: task.key, title: task.title, need: task.asks?.first?.plain)
        }
    }

    func waiting(_ app: AppModel) -> [WaitingItem] { orchestrator.waiting(tasks: tasks(app)) }

    func spaceName(_ id: String?) -> String {
        orchestrator.spaces.space(id)?.name ?? "Other"
    }

    func symbol(_ space: String?) -> String {
        orchestrator.spaces.space(space)?.symbol ?? "tray"
    }

    // MARK: Taking in the core's reports

    /// Called whenever the core's session list or pi's links change.
    func observe(_ app: AppModel, now: Date = .now) {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let connected = Set(app.piLink?.connected ?? [])
        let said = Dictionary((app.piLink?.messages ?? []).map { ($0.sessionId, $0.text) }, uniquingKeysWith: { first, _ in first })
        let reports = app.sessions.map { session in
            SessionReport(
                id: session.id, tool: session.tool, name: session.name, cwd: session.cwd,
                lastActivity: parser.date(from: session.lastActivityAt) ?? now, coreState: session.state, taskId: session.taskId,
                lastLine: session.lastLine ?? said[session.id], connected: connected.contains(session.id)
            )
        }
        guard reports != lastReports else { return }
        lastReports = reports
        let before = orchestrator.decisions.first?.id
        orchestrator.observe(reports, now: now)
        if orchestrator.decisions.first?.id != before { saveDecisions() }
        // A session that went away is no longer in focus.
        if case .session(let id) = focus, orchestrator.session(id) == nil { focus = .assistant }
    }

    // MARK: Acting

    /// One action, decided by the orchestrator, carried out through the core.
    func perform(_ action: LeadAction, app: AppModel, by actor: Actor = .you) async {
        let outcome = orchestrator.perform(action, by: actor, now: .now)
        saveDecisions()
        guard outcome.allowed else {
            if let decision = outcome.decision { note = (decision.text, true) }
            return
        }
        guard let effect = outcome.effect else { return }
        await carry(effect, app: app)
    }

    private func carry(_ effect: LeadEffect, app: AppModel) async {
        guard let core = app.core else {
            note = (app.problem ?? "Vision's core is not running.", true)
            return
        }
        switch effect {
        case .send(let id, let text, let mode):
            struct Sent: Decodable, Sendable { let queued: Bool }
            var params: [String: JSON] = ["sessionId": .string(id), "text": .string(text), "mode": .string(mode.rawValue)]
            if let task = orchestrator.session(id)?.taskId { params["taskId"] = .string(task) }
            do {
                let sent: Sent = try await core.call("pi.send", params)
                note = (sent.queued ? (mode == .steer ? "Sent. It turns as soon as its current step ends." : "Sent. It reads it when its current step ends.") : "Sent.", false)
            } catch {
                note = (error.localizedDescription, true)
            }
        case .stop(let id):
            struct Stopped: Decodable, Sendable { let stopped: Bool }
            do {
                let _: Stopped = try await core.call("pi.stop", ["sessionId": .string(id)])
                note = ("Stopped.", false)
            } catch {
                // A session Vision started itself can be stopped without the link.
                if let _: Stopped = try? await core.call("sessions.stop", ["sessionId": .string(id)]) {
                    note = ("Stopped.", false)
                } else {
                    note = (error.localizedDescription, true)
                }
            }
        case .start:
            // Starting goes through `start(space:ref:brief:cwd:)`, which knows the folder.
            break
        }
        await app.refresh()
    }

    /// A new session in a space, from the sheet. Only the engineer's press calls this.
    func start(space: String, ref: String, brief: String, cwd: String, app: AppModel) async -> String? {
        guard let core = app.core else { return app.problem ?? "Vision's core is not running." }
        let words = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        let named = SessionName.isKey(Substring(words)) ? words.uppercased() : words
        let outcome = orchestrator.perform(.start(space: space, ref: named, brief: brief), by: .you, now: .now)
        guard outcome.allowed else { return outcome.decision?.text ?? "That space is not there any more." }
        struct Opened: Decodable, Sendable {
            let sessionId: String
            let name: String
            let command: String
        }
        do {
            let opened: Opened = try await core.call("sessions.start", [
                "space": .string(space), "ref": .string(named), "brief": .string(brief), "cwd": .string(cwd),
            ])
            orchestrator.note("To take \(opened.name) over in a terminal: \(opened.command)", session: opened.sessionId, now: .now)
            saveDecisions()
            await app.refresh()
            focus = .session(opened.sessionId)
            return nil
        } catch {
            orchestrator.note("Could not start \(SessionName.make(space: space, ref: named)): \(error.localizedDescription)", now: .now)
            saveDecisions()
            return error.localizedDescription
        }
    }

    /// The folder a new session most likely works in: the newest session's.
    var likelyFolder: String {
        sessions.first(where: { !$0.cwd.isEmpty })?.cwd ?? FileManager.default.homeDirectoryForCurrentUser.path
    }

    /// A ready request from under the assistant's message box. Its answer lands in the chat.
    func quick(_ request: QuickRequest, app: AppModel) async {
        let result = orchestrator.handle(request, tasks: tasks(app), now: .now)
        saveDecisions()
        app.chat.append(ChatMessage(role: .user, text: request.label))
        app.chat.append(ChatMessage(role: .assistant, text: result.answer))
        for outcome in result.outcomes where outcome.allowed {
            if let effect = outcome.effect { await carry(effect, app: app) }
        }
    }

    /// Feedback for a stuck session, kept in its space's memory file and told to the session.
    func remember(_ feedback: String, for session: LeadSession, app: AppModel) async {
        let text = feedback.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let core = app.core else { return }
        struct Kept: Decodable, Sendable { let path: String }
        do {
            let kept: Kept = try await core.call("sessions.remember", [
                "space": .string(session.space ?? Space.task.id), "session": .string(session.name ?? session.title), "text": .string(text),
            ])
            orchestrator.note("Saved feedback for \(session.title) to \((kept.path as NSString).abbreviatingWithTildeInPath).", session: session.id, now: .now)
            saveDecisions()
            if session.connected {
                await perform(.message(session.id, text: "Noted for next time, and saved to Vision's memory: \(text)", mode: .comment), app: app)
            } else {
                note = ("Saved. The session is not connected, so it was not told.", false)
            }
        } catch {
            note = (error.localizedDescription, true)
        }
    }

    // MARK: Runs

    func loadRun(_ id: String, app: AppModel) async {
        guard let core = app.core, !reading.contains(id) else { return }
        reading.insert(id)
        defer { reading.remove(id) }
        do {
            let run: SessionRun = try await core.call("sessions.run", ["sessionId": .string(id)])
            if runs[id] != run { runs[id] = run }
            runProblems[id] = nil
        } catch {
            runProblems[id] = error.localizedDescription
        }
    }

    /// Puts a run in place without the core, for the pictures of a snapshot run.
    func setRun(_ run: SessionRun, for id: String) { runs[id] = run }

    // MARK: Spaces and policy

    func addSpace(_ name: String) -> String? {
        do {
            try orchestrator.spaces.add(name: name)
            saveSpaces()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func renameSpace(_ id: String, to name: String) -> String? {
        do {
            try orchestrator.spaces.rename(id, to: name)
            saveSpaces()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func moveSpace(_ id: String, by offset: Int) {
        orchestrator.spaces.move(id, by: offset)
        saveSpaces()
    }

    func removeSpace(_ id: String) -> String? {
        do {
            try orchestrator.spaces.remove(id)
            saveSpaces()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func setPolicy(_ change: (inout LeadPolicy) -> Void) {
        var policy = orchestrator.policy
        change(&policy)
        orchestrator.policy = policy
        if let data = try? JSONEncoder().encode(policy) { Settings.set(String(decoding: data, as: UTF8.self), for: "lead.policy") }
        Task { await syncPolicy(AppModel.shared) }
    }

    private struct CorePolicy: Codable, Sendable {
        var smallDecisions: Bool
        var startsSessions: Bool
    }

    /// Tells the core how far the assistant's session tools may go without a press in the chat.
    func syncPolicy(_ app: AppModel) async {
        guard let core = app.core else { return }
        let _: CorePolicy? = try? await core.call("lead.setPolicy", [
            "smallDecisions": .bool(policy.smallDecisions), "startsSessions": .bool(policy.startsSessionsOnItsOwn),
        ])
    }

    /// "Always allow" on a session tool in the chat turned a switch on in the core: show it here too.
    func pullPolicy(_ app: AppModel) async {
        guard let core = app.core, let theirs: CorePolicy = try? await core.call("lead.policy") else { return }
        guard theirs.smallDecisions != policy.smallDecisions || theirs.startsSessions != policy.startsSessionsOnItsOwn else { return }
        var policy = orchestrator.policy
        policy.smallDecisions = theirs.smallDecisions
        policy.startsSessionsOnItsOwn = theirs.startsSessions
        orchestrator.policy = policy
        if let data = try? JSONEncoder().encode(policy) { Settings.set(String(decoding: data, as: UTF8.self), for: "lead.policy") }
    }

    // MARK: The assistant's own calls

    @ObservationIgnored private var loggedCalls: Set<String> = []

    /// What the assistant did to sessions through its tools in the chat goes into the log, once each, when it ended.
    func logToolCalls(_ chat: [ChatMessage]) {
        let kinds: [String: Decision.Kind] = ["message_session": .messaged, "stop_session": .stopped, "start_session": .started]
        var changed = false
        for message in chat {
            for call in message.tools where kinds[call.name] != nil && ["done", "failed", "denied"].contains(call.status) && !loggedCalls.contains(call.id) {
                loggedCalls.insert(call.id)
                let text: String
                switch call.status {
                case "done": text = "\(call.title) (from the chat)."
                case "denied": text = "\(call.title): you did not allow it."
                default: text = "\(call.title) failed: \(call.detail ?? "no reason given")."
                }
                orchestrator.record(call.status == "done" ? kinds[call.name] ?? .noted : .held, text: text, now: .now)
                changed = true
            }
        }
        if changed { saveDecisions() }
    }

    private func saveSpaces() {
        if let data = try? JSONEncoder().encode(orchestrator.spaces) { Settings.set(String(decoding: data, as: UTF8.self), for: "lead.spaces") }
        // Names are parsed against the spaces, so read them again.
        let reports = lastReports
        lastReports = []
        orchestrator.observe(reports, now: .now)
        lastReports = reports
    }

    private func saveDecisions() {
        guard !Snapshotter.writesPictures else { return }
        if let data = try? JSONEncoder().encode(Array(orchestrator.decisions.prefix(100))) {
            Settings.set(String(decoding: data, as: UTF8.self), for: "lead.decisions")
        }
    }

    /// For a snapshot run: a fresh lead over the given reports, the first of them read as already known.
    func stage(_ before: [SessionReport], _ after: [SessionReport], now: Date) {
        orchestrator = Orchestrator(spaces: SpaceList(), policy: LeadPolicy())
        orchestrator.observe(before, now: now.addingTimeInterval(-600))
        orchestrator.observe(after, now: now.addingTimeInterval(-300))
        lastReports = after
    }

    func stagePerform(_ action: LeadAction, by actor: Actor, now: Date) {
        _ = orchestrator.perform(action, by: actor, now: now)
    }

    func stageNote(_ text: String, session: String?, now: Date) {
        orchestrator.note(text, session: session, now: now)
    }
}
