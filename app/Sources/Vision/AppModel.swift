import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
final class AppModel {
    enum Route: Hashable {
        case home, chat, tasks, sessions, watching, setup
        case task(String)
        /// A merge request's review threads: the task it belongs to, and the binding's ref.
        case review(String, String)
    }

    struct TestResult: Decodable, Sendable {
        var result: String
        var sentence: String
        var models: [String]
        /// The model to pick when none is chosen yet.
        var suggested: String?
    }

    static let shared = AppModel()

    var route: Route = .home {
        // Coming back to a task by any way in, with news on it: read its flow again, which marks it seen.
        didSet {
            if route != oldValue, !retracing { remember(leaving: oldValue) }
            if case .task(let id) = route, route != oldValue, (tasks.first { $0.id == id }?.unreadCount ?? 0) > 0 { Task { await refresh() } }
        }
    }
    var tasks: [VTask] = []
    /// The screens behind and ahead of this one.
    var history = History()
    /// True while a step back or forward is changing the screen, which must not be remembered as a new way on.
    @ObservationIgnored var retracing = false
    /// How far down each task on screen is scrolled, and the place a step back is putting one back to.
    @ObservationIgnored var scrollPlaces: [String: ScrollPlace] = [:]
    @ObservationIgnored var resume: (task: String, place: ScrollPlace)?
    /// Tasks deleted in this run, so nothing already on its way brings one back to a screen.
    @ObservationIgnored var deletedTasks: Set<String> = []
    var sessions: [AgentSession] = []
    /// Which pi sessions can receive, and what they said. Nil when the core has no `pi` extension.
    var piLink: PiLink?
    /// What each task shown so far is split into, as the core's `delegation` extension reports it.
    var pieces: [String: TaskPieces] = [:]
    var stream: [FlowEvent] = []
    var sources: [WatchSource] = []
    var current: VTask?
    /// An event the task on screen should bring into view and mark, until it has.
    var eventToShow: Int?
    var chat: [ChatMessage] = []
    /// Images sent from a task's message box in this run, by the flow event they went with. The store keeps no images.
    var taskImages: [Int: [Attachment]] = [:]
    /// Why the core is unavailable, when it is.
    var problem: String?
    /// Why the last question about a task got no answer.
    var taskProblem: String?
    /// Questions about a task still waiting for their answer.
    @ObservationIgnored var questionsUnderway = 0
    var loaded = false

    /// The chat model in use, as `provider/modelId`.
    var modelName: String?
    /// The AI provider in use, and which providers have a key saved on this Mac.
    var activeProvider: String?
    var keyed: Set<String> = []
    /// Each connected provider's models, once the `/model` list has asked for them. Kept for this run.
    var modelLists: [String: ModelList] = [:]
    /// The merge request open for review, the thread selected in it, and what is happening to it.
    var review: MRReview?
    var reviewThread: String?
    var reviewProblem: String?
    var reviewBusy: String?
    /// The MCP servers in `mcp.json`. Nil until the core has said.
    var mcp: McpStatus?
    /// A sign-in to an MCP server that could not be saved.
    var mcpNote: String?
    /// The skills in the data folder.
    var skills: SkillList?
    /// The tools (GitLab, Slack, Jira) whose extension is connected right now.
    var toolsConnected: Set<String> = []
    /// GitLab's webhook, once GitLab is connected.
    var gitlabWebhook: GitLabWebhook?
    /// False until the first-run setup has been finished or skipped.
    var onboarded = true
    var onboardingStep = 1
    var notchEnabled = true {
        didSet {
            guard notchEnabled != oldValue else { return }
            Settings.setFlag(notchEnabled, for: "notch.enabled")
            onNotchToggle?(notchEnabled)
        }
    }

    /// Lets the assistant write and run scripts over its tools. Off unless you switch it on.
    var codeMode = false {
        didSet {
            guard codeMode != oldValue else { return }
            Settings.setFlag(codeMode, for: "codeMode")
            Task { await applyCodeMode() }
        }
    }

    /// Light, dark, or whatever macOS is set to.
    var appearance = Appearance.system {
        didSet {
            guard appearance != oldValue else { return }
            Settings.set(appearance.rawValue, for: "appearance")
            appearance.apply()
        }
    }

    /// Settings → Interruptions: whether macOS is told about news, and about which.
    var notificationsOn = true {
        didSet {
            guard notificationsOn != oldValue else { return }
            Settings.setFlag(notificationsOn, for: "notify.enabled")
            if notificationsOn { Task { notificationPermission = await SystemNotifications.ask() ?? notificationPermission } }
        }
    }
    var notifyOnlyNeeded = false {
        didSet { if notifyOnlyNeeded != oldValue { Settings.setFlag(notifyOnlyNeeded, for: "notify.onlyNeeded") } }
    }
    var notificationPermission = NotificationPermission.notAsked
    /// The newest event already considered for a notification; nil until the core has said where things stand.
    @ObservationIgnored var announcedThrough: Int?
    @ObservationIgnored let batch = NewsBatch()

    /// The task rail folded down to a strip.
    var railCollapsed = false {
        didSet { if railCollapsed != oldValue { Settings.setFlag(railCollapsed, for: "rail.collapsed") } }
    }
    /// The rail keeps Home, a chat and a task's flow company. The list screens stand on their own.
    var showsRail: Bool {
        switch route {
        case .task: true
        default: false
        }
    }

    @ObservationIgnored var onNotchToggle: ((Bool) -> Void)?
    private(set) var core: CoreClient?

    var waiting: [VTask] { tasks.filter { $0.state == .waiting } }
    var later: [VTask] { tasks.filter { $0.state == .later } }
    var done: [VTask] { tasks.filter { $0.state == .done } }
    var openCount: Int { waiting.count + later.count }

    var headline: String {
        let count = waiting.count
        guard count > 0 else { return "Nothing is waiting on you." }
        return "\(Rich.count(count)) task\(count == 1 ? " is" : "s are") waiting on you."
    }

    /// "team-large on your custom endpoint", for the summary lines.
    var connectionSummary: String? {
        guard let id = activeProvider, let provider = AIProvider.named(id), !provider.model.isEmpty else { return nil }
        return provider.needsAddress ? "\(provider.model) on your \(provider.name.lowercased())" : "\(provider.model) on \(provider.name)"
    }

    func start() async {
        guard core == nil else { return }
        onboarded = Settings.flag("onboarded")
        notchEnabled = Settings.flag("notch.enabled", default: true)
        codeMode = Settings.flag("codeMode")
        railCollapsed = Settings.flag("rail.collapsed")
        appearance = Appearance.saved
        activeProvider = Settings.string("ai.active")
        keyed = Set(AIProvider.all.filter { Settings.string("ai.providers.\($0.id).keyTail") != nil }.map(\.id))
        guard let node = CoreLocator.node() else {
            problem = "Node was not found. Install Node 22.19 or newer, or set VISION_NODE to its path."
            return
        }
        guard let script = CoreLocator.script() else {
            problem = "The core is not built yet. Run “npm run build” in the core folder."
            return
        }
        do {
            core = try CoreClient(node: node, script: script) { [weak self] method, line in
                Task { @MainActor in
                    // A tool call is news for the chat only; everything else means something to read again.
                    switch method {
                    case "chat.tool": self?.noteToolCall(line)
                    case "mcp.credentials": await self?.keepMcpSignIns()
                    case "lead.policy": if let self { await LeadModel.shared.pullPolicy(self) }
                    default: await self?.refresh()
                    }
                }
            }
            await startNotifications()
            // Show the tasks first: reading a key can wait on a Keychain prompt, and the window must not look empty meanwhile.
            await refresh()
            await applySavedConnection()
            await applySavedWebhook()
            await applySavedTools()
            await applySavedMcpSecrets()
            await applyCodeMode()
            await refresh()
        } catch {
            problem = "Could not start the core: \(error.localizedDescription)"
        }
    }

    func refresh() async {
        guard let core else { return }
        do {
            struct Current: Decodable, Sendable { let model: String? }
            async let tasks: [VTask] = core.call("tasks.list")
            async let sessions: [AgentSession] = core.call("sessions.list")
            async let stream: [FlowEvent] = core.call("events.recent", ["limit": 6])
            async let sources: [WatchSource] = core.call("sources.list")
            async let current: Current = core.call("connection.current")
            (self.tasks, self.sessions, self.stream, self.sources) = try await (tasks, sessions, stream, sources)
            dropDeletedTasks()
            modelName = try await current.model.flatMap { $0.isEmpty ? nil : $0 }
            piLink = try? await core.call("pi.status")
            mcp = try? await core.call("mcp.status")
            await loadSkills()
            if toolsConnected.contains("gitlab") { gitlabWebhook = try await core.call("gitlab.webhook") }
            if case .task(let id) = route, !deletedTasks.contains(id) {
                do {
                    let shown: VTask = try await core.call("tasks.get", ["id": .string(id)])
                    if !deletedTasks.contains(id) { self.current = shown }
                } catch {
                    // Deleted while it was being read.
                    if !deletedTasks.contains(id) { throw error }
                }
            }
            await loadPieces()
            problem = nil
            loaded = true
            await noticeNews()
        } catch {
            problem = error.localizedDescription
        }
    }

    // MARK: - AI connection

    /// Hands the saved connection, with its key from the Keychain, to the core. The core keeps the key in memory only.
    private func applySavedConnection() async {
        guard let core, let id = activeProvider, let provider = AIProvider.named(id), !provider.model.isEmpty else { return }
        var params: [String: JSON] = ["providerId": .string(id), "address": .string(provider.address), "model": .string(provider.model)]
        if keyed.contains(id), let key = await Settings.secretInBackground("ai_key:\(id)") { params["apiKey"] = .string(key) }
        struct Used: Decodable, Sendable { let model: String? }
        do {
            let _: Used = try await core.call("connection.use", params)
        } catch {
            problem = "The saved AI connection could not be used: \(error.localizedDescription)"
        }
    }

    /// The Test button. A typed key is tested as typed; otherwise the saved one is.
    func testConnection(provider: String, address: String, typedKey: String) async -> TestResult {
        guard let core else { return TestResult(result: "error", sentence: problem ?? "Vision's core is not running.", models: []) }
        var params: [String: JSON] = ["providerId": .string(provider), "address": .string(address)]
        if let key = typedKey.isEmpty ? (keyed.contains(provider) ? AIProvider.named(provider)?.key : nil) : typedKey { params["apiKey"] = .string(key) }
        do {
            return try await core.call("connection.test", params)
        } catch {
            return TestResult(result: "error", sentence: error.localizedDescription, models: [])
        }
    }

    /// Switches to a connection. Nothing is saved until the core has accepted it. Returns why it failed, or nil.
    func useConnection(provider: String, address: String, model: String, typedKey: String) async -> String? {
        guard let core else { return problem ?? "Vision's core is not running." }
        var params: [String: JSON] = ["providerId": .string(provider), "address": .string(address), "model": .string(model)]
        if let key = typedKey.isEmpty ? (keyed.contains(provider) ? AIProvider.named(provider)?.key : nil) : typedKey { params["apiKey"] = .string(key) }
        struct Used: Decodable, Sendable { let model: String? }
        do {
            let used: Used = try await core.call("connection.use", params)
            // Another address or key may list other models.
            if !typedKey.isEmpty || address != AIProvider.named(provider)?.address { modelLists[provider] = nil }
            Settings.set(address, for: "ai.providers.\(provider).address")
            Settings.set(model, for: "ai.providers.\(provider).model")
            Settings.set(provider, for: "ai.active")
            activeProvider = provider
            modelName = used.model
            if !typedKey.isEmpty {
                guard Settings.setSecret(typedKey, for: "ai_key:\(provider)") else {
                    return "The Keychain refused the key. This connection works until Vision quits; the key was not saved."
                }
                Settings.set(String(typedKey.suffix(4)), for: "ai.providers.\(provider).keyTail")
                keyed.insert(provider)
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Forgets a provider on this Mac: its key, address and model. Stops using it if it was in use.
    func removeProvider(_ id: String) async {
        Settings.setSecret(nil, for: "ai_key:\(id)")
        for key in ["address", "model", "keyTail"] { Settings.set(nil, for: "ai.providers.\(id).\(key)") }
        keyed.remove(id)
        modelLists[id] = nil
        guard activeProvider == id else { return }
        Settings.set(nil, for: "ai.active")
        activeProvider = nil
        modelName = nil
        struct Cleared: Decodable, Sendable { let model: String? }
        let _: Cleared? = try? await core?.call("connection.clear")
    }

    // MARK: - Tools

    struct ToolAnswer: Decodable, Sendable {
        var ok: Bool
        var sentence: String
    }

    private struct ToolStatus: Decodable, Sendable { let connected: Bool }

    /// "GitLab, Slack and Jira are connected." for the summary line.
    var toolsSummary: String {
        let names = Tool.all.filter { toolsConnected.contains($0.id) }.map(\.name)
        let missing = Tool.all.filter { !toolsConnected.contains($0.id) }.map(\.name)
        func list(_ items: [String]) -> String {
            items.count < 3 ? items.joined(separator: " and ") : items.dropLast().joined(separator: ", ") + " and " + (items.last ?? "")
        }
        func verb(_ items: [String]) -> String { items.count == 1 ? "is" : "are" }
        switch (names.isEmpty, missing.isEmpty) {
        case (true, _): return "\(list(missing)) \(verb(missing)) not connected yet. Add them in Settings."
        case (false, true): return "\(list(names)) \(verb(names)) connected."
        default: return "\(list(names)) connected. \(list(missing)) not yet."
        }
    }

    private func toolParams(_ id: String, address: String, email: String, typedToken: String) -> [String: JSON] {
        var params: [String: JSON] = ["address": .string(address)]
        if !email.isEmpty { params["email"] = .string(email) }
        if let token = typedToken.isEmpty ? Settings.secret("tool_key:\(id)") : typedToken { params["token"] = .string(token) }
        return params
    }

    /// The Test button. A typed token is tested as typed; otherwise the saved one is.
    func testTool(_ id: String, address: String, email: String = "", typedToken: String) async -> ToolAnswer {
        guard let core else { return ToolAnswer(ok: false, sentence: problem ?? "Vision's core is not running.") }
        do {
            return try await core.call("\(id).test", toolParams(id, address: address, email: email, typedToken: typedToken))
        } catch {
            return ToolAnswer(ok: false, sentence: error.localizedDescription)
        }
    }

    /// Connects a tool. Nothing is saved until its extension has accepted the token. Returns why it failed, or nil.
    func connectTool(_ id: String, address: String, email: String = "", typedToken: String) async -> String? {
        guard let core else { return problem ?? "Vision's core is not running." }
        do {
            let status: ToolStatus = try await core.call("\(id).connect", toolParams(id, address: address, email: email, typedToken: typedToken))
            guard status.connected else { return "It did not connect." }
            Settings.set(address.isEmpty ? nil : address, for: "tools.\(id).address")
            Settings.set(email.isEmpty ? nil : email, for: "tools.\(id).email")
            Settings.setFlag(true, for: "tools.\(id).connected")
            toolsConnected.insert(id)
            if !typedToken.isEmpty {
                guard Settings.setSecret(typedToken, for: "tool_key:\(id)") else {
                    return "The Keychain refused the token. It works until Vision quits; it was not saved."
                }
                Settings.set(String(typedToken.suffix(4)), for: "tools.\(id).keyTail")
            }
            await refresh()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Forgets a tool on this Mac: its token and address. Its extension stops reading.
    func disconnectTool(_ id: String) async {
        Settings.setSecret(nil, for: "tool_key:\(id)")
        for key in ["address", "email", "keyTail", "connected"] { Settings.set(nil, for: "tools.\(id).\(key)") }
        toolsConnected.remove(id)
        if id == "gitlab" {
            await setInstantUpdates(false)
            Settings.set(nil, for: "tools.gitlab.publicAddress")
            gitlabWebhook = nil
        }
        let _: ToolStatus? = try? await core?.call("\(id).disconnect")
        await refresh()
    }

    /// The switch under GitLab in Settings. The core keeps no settings of its own, so it is told again at each start.
    func setInstantUpdates(_ on: Bool) async {
        if on { Settings.setFlag(true, for: "tools.gitlab.webhook") } else { Settings.set(nil, for: "tools.gitlab.webhook") }
        await webhookCall("gitlab.setWebhook", ["on": .bool(on)])
    }

    /// Replaces the secret GitLab has to send; the old one stops working at once.
    func newWebhookSecret() async {
        await webhookCall("gitlab.rotateWebhookSecret")
    }

    private func applySavedWebhook() async {
        if Settings.flag("tools.gitlab.webhook") { await webhookCall("gitlab.setWebhook", ["on": true]) }
    }

    private func webhookCall(_ method: String, _ params: [String: JSON] = [:]) async {
        guard let core else { return }
        do {
            gitlabWebhook = try await core.call(method, params)
            await refresh()
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Hands each connected tool its saved token again. The extensions keep tokens in memory only.
    private func applySavedTools() async {
        guard let core else { return }
        for tool in Tool.all where Settings.flag("tools.\(tool.id).connected") {
            guard let token = await Settings.secretInBackground("tool_key:\(tool.id)") else { continue }
            do {
                let status: ToolStatus = try await core.call("\(tool.id).connect", toolParams(tool.id, address: tool.address, email: tool.email, typedToken: token))
                if status.connected { toolsConnected.insert(tool.id) }
            } catch {
                problem = "\(tool.name) could not be reconnected: \(error.localizedDescription)"
            }
        }
    }

    /// Binds what was typed or pasted. With the tool connected, its extension turns a link into the ref it follows and
    /// checks it exists; without it, the text is bound as written and nothing follows it yet.
    func bindTyped(_ id: String, kind: BindingKind, text: String, label: String) async {
        let typed = text.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty, let core else { return }
        taskProblem = nil
        guard toolsConnected.contains(kind.rawValue) else {
            await bind(id, kind: kind, ref: typed, label: label)
            return
        }
        struct Resolved: Decodable, Sendable {
            let ref: String
            let label: String
        }
        do {
            let resolved: Resolved = try await core.call("\(kind.rawValue).resolve", ["text": .string(typed)])
            await bind(id, kind: kind, ref: resolved.ref, label: resolved.label)
        } catch {
            taskProblem = error.localizedDescription
        }
    }

    // MARK: - Review

    /// A merge request Vision can read: its ref names the project, and GitLab is connected.
    func canReview(_ ref: String) -> Bool { ref.contains("/") && toolsConnected.contains("gitlab") }

    /// `discussion` selects that thread; without one, the first that needs a reply.
    func openReview(task: String, ref: String, discussion: String? = nil) async {
        review = nil
        reviewThread = discussion
        reviewProblem = nil
        route = .review(task, ref)
        await reloadReview()
    }

    private func apply(_ next: MRReview) {
        review = next
        if !next.threads.contains(where: { $0.id == reviewThread }) {
            reviewThread = next.threads.first { $0.status == "needs-reply" }?.id ?? next.threads.first?.id
        }
    }

    func reloadReview() async {
        guard let core, case .review(_, let ref) = route else { return }
        do {
            apply(try await core.call("gitlab.threads", ["ref": .string(ref)]))
        } catch {
            reviewProblem = error.localizedDescription
        }
    }

    /// J and K: the next or previous thread, in order.
    func stepThread(_ delta: Int) {
        guard let threads = review?.threads, let index = threads.firstIndex(where: { $0.id == reviewThread }) else { return }
        let next = index + delta
        if threads.indices.contains(next) { reviewThread = threads[next].id }
    }

    func saveDraft(thread: String, text: String, by: String) async {
        guard let core, let ref = review?.ref else { return }
        struct Saved: Decodable, Sendable { let saved: Bool }
        do {
            let _: Saved = try await core.call("gitlab.saveDraft", ["ref": .string(ref), "discussion": .string(thread), "text": .string(text), "by": .string(by)])
            await reloadReview()
        } catch {
            reviewProblem = error.localizedDescription
        }
    }

    /// Asks the assistant for a reply to this thread, or for a revision of the one in hand. It lands as a draft.
    func draftReply(thread: MRThread, current: String, instruction: String?) async {
        guard let core, let review else { return }
        struct Answer: Decodable, Sendable { let text: String }
        reviewProblem = nil
        reviewBusy = instruction == nil ? "Drafting…" : "Revising…"
        defer { reviewBusy = nil }
        let said = thread.notes.map { "\($0.who): \($0.body)" }.joined(separator: "\n")
        let lines = thread.hunk.map { "\($0.sign)\($0.text)" }.joined(separator: "\n")
        var prompt = "Draft a reply for a GitLab merge request review thread. Merge request !\(review.iid): \(review.title). "
        prompt += "The thread is on \(thread.place)."
        if !lines.isEmpty { prompt += "\nThe lines:\n\(lines)" }
        prompt += "\nThe thread so far (\"You\" is the engineer you are writing for):\n\(said)\n"
        if let instruction {
            prompt += "\nThe current draft:\n\(current)\n\nRevise it: \(instruction)\n"
        }
        prompt += "\nWrite only the reply's text, as the engineer would post it: short, specific, no greeting, no preamble, no quotation marks around it."
        do {
            let answer: Answer = try await core.call("chat.send", ["text": .string(prompt)])
            await saveDraft(thread: thread.id, text: answer.text.trimmingCharacters(in: .whitespacesAndNewlines), by: "vision")
        } catch {
            reviewProblem = error.localizedDescription
        }
    }

    /// Returns whether the core did it.
    @discardableResult
    private func reviewAction(_ label: String, _ method: String, _ params: [String: JSON]) async -> Bool {
        guard let core, let ref = review?.ref else { return false }
        reviewProblem = nil
        reviewBusy = label
        defer { reviewBusy = nil }
        var all = params
        all["ref"] = .string(ref)
        do {
            apply(try await core.call(method, all))
            await refresh()
            return true
        } catch {
            reviewProblem = error.localizedDescription
            return false
        }
    }

    /// "No reply needed", or taking it back. Kept by the core; nothing goes to GitLab.
    func setAside(thread: MRThread, aside: Bool = true) async {
        guard reviewBusy == nil, let note = thread.notes.last?.id else { return }
        let done = await reviewAction(aside ? "Setting aside…" : "Bringing back…", "gitlab.setAside", ["discussion": .string(thread.id), "note": .int(note), "aside": .bool(aside)])
        if done && aside { moveOn(from: thread.id) }
    }

    /// Sends one 👍 to the thread's newest note on GitLab, then sets it aside. Only its button calls this.
    func thumbsUp(thread: MRThread) async {
        // One press, one reaction.
        guard reviewBusy == nil, let note = thread.notes.last?.id else { return }
        if await reviewAction("Sending 👍…", "gitlab.thumbsUp", ["discussion": .string(thread.id), "note": .int(note)]) { moveOn(from: thread.id) }
    }

    /// To the next thread that needs a reply, going round to the top. Stays if you have already moved, or if a newer
    /// comment means this one still needs you.
    private func moveOn(from id: String) {
        guard reviewThread == id, let threads = review?.threads, let index = threads.firstIndex(where: { $0.id == id }), threads[index].status != "needs-reply" else { return }
        let others = threads[(index + 1)...] + threads[..<index]
        if let next = others.first(where: { $0.status == "needs-reply" }) { reviewThread = next.id }
    }

    /// Posts the reply to the thread on GitLab. Only the Send button calls this.
    func sendReply(thread: MRThread, text: String) async {
        await reviewAction("Sending…", "gitlab.reply", ["discussion": .string(thread.id), "text": .string(text.trimmingCharacters(in: .whitespacesAndNewlines))])
    }

    func setResolved(thread: MRThread, resolved: Bool) async {
        await reviewAction(resolved ? "Resolving…" : "Reopening…", "gitlab.setResolved", ["discussion": .string(thread.id), "resolved": .bool(resolved)])
    }

    func approveReview(revoke: Bool = false) async {
        await reviewAction(revoke ? "Revoking…" : "Approving…", revoke ? "gitlab.unapprove" : "gitlab.approve", [:])
    }

    func finishOnboarding() {
        Settings.setFlag(true, for: "onboarded")
        withAnimation(.easeOut(duration: 0.35)) {
            onboarded = true
            route = .home
        }
        // The first run is not somewhere to go back to.
        history = History()
    }

    func runSetupAgain() {
        Settings.setFlag(false, for: "onboarded")
        onboardingStep = 1
        withAnimation(.easeOut(duration: 0.35)) { onboarded = false }
    }

    // MARK: - Tasks

    /// Writes your message into the task's flow, asks the assistant about the task, and writes its answer after it.
    func ask(about task: VTask, _ text: String, images: [Attachment] = []) async {
        guard let core else { return }
        struct Answer: Decodable, Sendable {
            let text: String
            var tools: [ToolCall]?
        }
        taskProblem = nil
        questionsUnderway += 1
        defer { questionsUnderway -= 1 }
        do {
            let count = "\(images.count) image\(images.count == 1 ? "" : "s")"
            var event: [String: JSON] = ["id": .string(task.id), "kind": "Note", "source": "you", "who": "You", "text": .string(text.isEmpty ? "Sent \(count)." : text)]
            if !images.isEmpty && !text.isEmpty { event["note"] = .string("\(count) attached") }
            let noted: VTask = try await core.call("tasks.addEvent", event)
            if !images.isEmpty, let id = noted.flow?.last(where: { $0.source == "you" })?.id { taskImages[id] = images }
            await refresh()
            let recent = (task.flow ?? []).suffix(6).map { "\($0.who): \($0.text)" }.joined(separator: "\n")
            let bound = task.bindings.map { "\($0.kind.rawValue) \($0.ref) (\($0.label))" }.joined(separator: ", ")
            let said = text.isEmpty ? "The engineer sent \(count) without any words." : "The engineer says: \(text)"
            let named = task.key == task.id ? task.id : "\(task.key) (id \(task.id))"
            let prompt = "About task \(named) “\(task.title)”. Bound: \(bound). Recent events:\n\(recent)\n\n\(said)"
            let answer: Answer = try await core.call("chat.send", chatParams(prompt, images))
            var answered: [String: JSON] = ["id": .string(task.id), "kind": "Answer", "source": "vision", "who": "Vision", "text": .string(answer.text)]
            // So you can see whether it looked before it answered.
            let looked = (answer.tools ?? []).map { $0.status == "done" ? $0.title : "\($0.title) (not done)" }
            if !looked.isEmpty { answered["note"] = .string(looked.joined(separator: " · ")) }
            let _: VTask = try await core.call("tasks.addEvent", answered)
            await refresh()
        } catch {
            // Deleted while the answer was on its way: there is nowhere to say it.
            if !deletedTasks.contains(task.id) { taskProblem = error.localizedDescription }
        }
    }

    /// `showing` is the event to bring into view; without one the task opens at its newest.
    func open(_ id: String, showing event: Int? = nil) async {
        // A notification or the notch may still name a task that is gone.
        guard !deletedTasks.contains(id) else { return }
        taskProblem = nil
        eventToShow = event
        route = .task(id)
        // The list's copy has no flow, so it must not replace a task that is already read.
        if current?.id != id { current = tasks.first { $0.id == id } }
        await refresh()
    }

    private func run(_ work: (CoreClient) async throws -> Void) async {
        guard let core else { return }
        do {
            try await work(core)
            await refresh()
        } catch {
            problem = error.localizedDescription
        }
    }

    /// `binding` is what the task starts out bound to, when it was made from a link or a key; `jiraKey` is what was
    /// typed in the "Jira key" field. Returns why nothing was created, or nil.
    @discardableResult
    func createTask(_ title: String, binding: NewTaskDraft.Found? = nil, jiraKey: String = "") async -> String? {
        var refused: String?
        await run { core in
            var params: [String: JSON] = ["title": .string(title)]
            if !jiraKey.isEmpty { params["jiraKey"] = .string(jiraKey) }
            let task: VTask
            do {
                task = try await core.call("tasks.create", params)
            } catch {
                refused = error.localizedDescription
                throw error
            }
            // Neither the last task's trouble nor its flow belongs on the new one.
            self.taskProblem = nil
            self.current = task
            self.route = .task(task.id)
            // Bound after the key, so the key stays the task's name.
            if let binding {
                let _: VTask = try await core.call("tasks.bind", ["id": .string(task.id), "kind": .string(binding.kind.rawValue), "ref": .string(binding.ref), "label": .string(binding.label)])
            }
        }
        return refused
    }

    func setState(_ id: String, _ state: TaskState) async {
        await run { core in let _: VTask = try await core.call("tasks.setState", ["id": .string(id), "state": .string(state.rawValue)]) }
    }

    /// "Done" or "Not needed" on something the task was waiting on you for.
    func settleAsk(_ task: String, _ ask: Int) async {
        await run { core in let _: VTask = try await core.call("tasks.settleAsk", ["id": .string(task), "ask": .int(ask)]) }
    }

    /// "Bind" or "Bind all" on what was suggested. One that no longer applies does not stop the others.
    func acceptSuggestions(_ task: String, _ suggestions: [Int]) async {
        guard let core else { return }
        taskProblem = nil
        for suggestion in suggestions {
            do {
                let _: VTask = try await core.call("tasks.acceptSuggestion", ["id": .string(task), "suggestion": .int(suggestion)])
            } catch {
                taskProblem = error.localizedDescription
            }
        }
        await refresh()
    }

    /// The suggestion does not come back for this task.
    func dismissSuggestion(_ task: String, _ suggestion: Int) async {
        await run { core in let _: VTask = try await core.call("tasks.dismissSuggestion", ["id": .string(task), "suggestion": .int(suggestion)]) }
    }

    func bind(_ id: String, kind: BindingKind, ref: String, label: String) async {
        await run { core in
            let _: VTask = try await core.call("tasks.bind", ["id": .string(id), "kind": .string(kind.rawValue), "ref": .string(ref), "label": .string(label)])
        }
    }

    func loadSample() async {
        await run { core in let _: [VTask] = try await core.call("dev.seed") }
    }

    // MARK: - pi sessions

    /// Sends one prompt to one session. Only the prompt box's Send calls this.
    func sendPrompt(_ text: String, to sessionId: String, from taskId: String?) async -> (sentence: String, failed: Bool) {
        guard let core else { return (problem ?? "Vision's core is not running.", true) }
        struct Sent: Decodable, Sendable { let queued: Bool }
        var params: [String: JSON] = ["sessionId": .string(sessionId), "text": .string(text)]
        if let taskId { params["taskId"] = .string(taskId) }
        do {
            let sent: Sent = try await core.call("pi.send", params)
            await refresh()
            return (sent.queued ? "Sent. It takes it up when its current run ends." : "Sent.", false)
        } catch {
            return (error.localizedDescription, true)
        }
    }

    /// `pi.install` or `pi.uninstall`, from its button in Settings → Tools. Returns why it failed, or nil.
    func changePi(_ method: String) async -> String? {
        guard let core else { return problem ?? "Vision's core is not running." }
        do {
            piLink = try await core.call(method)
            await refresh()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: - Chat

    /// `chat.send`'s params. A message without images is sent as it always was.
    private func chatParams(_ text: String, _ images: [Attachment]) -> [String: JSON] {
        images.isEmpty ? ["text": .string(text)] : ["text": .string(text), "images": .array(images.map(\.param))]
    }

    /// Free chat: one message to the assistant, one answer back. From Home the page first gives way to the chat: the
    /// message box glides to the bottom, then your message lands, then a placeholder holds the answer's place.
    func send(_ text: String, images: [Attachment] = []) async {
        struct Answer: Decodable, Sendable {
            let text: String
            var tools: [ToolCall]?
        }
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        func pause(_ milliseconds: Int) async {
            if !still { try? await Task.sleep(for: .milliseconds(milliseconds)) }
        }
        if route != .chat {
            withAnimation(still ? nil : .spring(duration: 0.55, bounce: 0.1)) { route = .chat }
            await pause(360)
        }
        withAnimation(still ? nil : .spring(duration: 0.4, bounce: 0.15)) { chat.append(ChatMessage(role: .user, text: text, images: images)) }
        await pause(260)
        let request = UUID().uuidString
        let placeholder = ChatMessage(role: .assistant, text: "Thinking", pending: true, request: request)
        withAnimation(still ? nil : .easeOut(duration: 0.3)) { chat.append(placeholder) }

        var reply: ChatMessage
        var made: [ToolCall]?
        if let core {
            do {
                // `interactive`: this is the one place that can show a call and take a press on it.
                var params = chatParams(text, images)
                params["requestId"] = .string(request)
                params["interactive"] = true
                let answer: Answer = try await core.call("chat.send", params)
                made = answer.tools
                reply = ChatMessage(role: .assistant, text: answer.text)
            } catch {
                reply = ChatMessage(role: .problem, text: error.localizedDescription)
            }
        } else {
            reply = ChatMessage(role: .problem, text: problem ?? "Vision's core is not running.")
        }
        // Long enough to read as a state rather than a flicker when the answer is instant.
        await pause(240)
        withAnimation(still ? nil : .easeOut(duration: 0.45)) {
            if let index = chat.firstIndex(where: { $0.id == placeholder.id }) {
                // The answer's own list is whole; without one (it failed), what was already heard stays.
                reply.tools = made ?? chat[index].tools
                chat[index] = reply
            }
        }
    }
}
