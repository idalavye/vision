import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
final class AppModel {
    enum Route: Hashable {
        case home, chat, tasks, sessions, watching, setup
        case task(String)
    }

    struct TestResult: Decodable, Sendable {
        var result: String
        var sentence: String
        var models: [String]
        /// The model to pick when none is chosen yet.
        var suggested: String?
    }

    static let shared = AppModel()

    var route: Route = .home
    var tasks: [VTask] = []
    var sessions: [AgentSession] = []
    var stream: [FlowEvent] = []
    var sources: [WatchSource] = []
    var current: VTask?
    var chat: [ChatMessage] = []
    /// Why the core is unavailable, when it is.
    var problem: String?
    /// Why the last question about a task got no answer.
    var taskProblem: String?
    var loaded = false

    /// The chat model in use, as `provider/modelId`.
    var modelName: String?
    /// The AI provider in use, and which providers have a key saved on this Mac.
    var activeProvider: String?
    var keyed: Set<String> = []
    /// The tools (GitLab, Slack) whose extension is connected right now.
    var toolsConnected: Set<String> = []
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

    /// The task rail folded down to a strip.
    var railCollapsed = false {
        didSet { if railCollapsed != oldValue { Settings.setFlag(railCollapsed, for: "rail.collapsed") } }
    }
    /// The rail keeps Home, a chat and a task's flow company. The list screens stand on their own.
    var showsRail: Bool {
        switch route {
        case .home, .chat, .task: true
        default: false
        }
    }

    @ObservationIgnored var onNotchToggle: ((Bool) -> Void)?
    private var core: CoreClient?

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
        railCollapsed = Settings.flag("rail.collapsed")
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
            core = try CoreClient(node: node, script: script) { [weak self] _ in
                Task { @MainActor in await self?.refresh() }
            }
            await applySavedConnection()
            await applySavedTools()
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
            modelName = try await current.model.flatMap { $0.isEmpty ? nil : $0 }
            if case .task(let id) = route { self.current = try await core.call("tasks.get", ["id": .string(id)]) }
            problem = nil
            loaded = true
        } catch {
            problem = error.localizedDescription
        }
    }

    // MARK: - AI connection

    /// Hands the saved connection, with its key from the Keychain, to the core. The core keeps the key in memory only.
    private func applySavedConnection() async {
        guard let core, let id = activeProvider, let provider = AIProvider.named(id), !provider.model.isEmpty else { return }
        var params: [String: JSON] = ["providerId": .string(id), "address": .string(provider.address), "model": .string(provider.model)]
        if keyed.contains(id), let key = provider.key { params["apiKey"] = .string(key) }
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

    /// "GitLab and Slack are connected." for the summary line.
    var toolsSummary: String {
        let names = Tool.all.filter { toolsConnected.contains($0.id) }.map(\.name)
        let missing = Tool.all.filter { !toolsConnected.contains($0.id) }.map(\.name)
        switch (names.isEmpty, missing.isEmpty) {
        case (true, _): return "\(missing.joined(separator: " and ")) are not connected yet. Add them in Settings."
        case (false, true): return "\(names.joined(separator: " and ")) are connected."
        default: return "\(names.joined(separator: " and ")) connected. \(missing.joined(separator: " and ")) not yet."
        }
    }

    private func toolParams(_ id: String, address: String, typedToken: String) -> [String: JSON] {
        var params: [String: JSON] = ["address": .string(address)]
        if let token = typedToken.isEmpty ? Settings.secret("tool_key:\(id)") : typedToken { params["token"] = .string(token) }
        return params
    }

    /// The Test button. A typed token is tested as typed; otherwise the saved one is.
    func testTool(_ id: String, address: String, typedToken: String) async -> ToolAnswer {
        guard let core else { return ToolAnswer(ok: false, sentence: problem ?? "Vision's core is not running.") }
        do {
            return try await core.call("\(id).test", toolParams(id, address: address, typedToken: typedToken))
        } catch {
            return ToolAnswer(ok: false, sentence: error.localizedDescription)
        }
    }

    /// Connects a tool. Nothing is saved until its extension has accepted the token. Returns why it failed, or nil.
    func connectTool(_ id: String, address: String, typedToken: String) async -> String? {
        guard let core else { return problem ?? "Vision's core is not running." }
        do {
            let status: ToolStatus = try await core.call("\(id).connect", toolParams(id, address: address, typedToken: typedToken))
            guard status.connected else { return "It did not connect." }
            Settings.set(address.isEmpty ? nil : address, for: "tools.\(id).address")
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
        for key in ["address", "keyTail", "connected"] { Settings.set(nil, for: "tools.\(id).\(key)") }
        toolsConnected.remove(id)
        let _: ToolStatus? = try? await core?.call("\(id).disconnect")
        await refresh()
    }

    /// Hands each connected tool its saved token again. The extensions keep tokens in memory only.
    private func applySavedTools() async {
        guard let core else { return }
        for tool in Tool.all where Settings.flag("tools.\(tool.id).connected") {
            guard let token = Settings.secret("tool_key:\(tool.id)") else { continue }
            do {
                let status: ToolStatus = try await core.call("\(tool.id).connect", ["address": .string(tool.address), "token": .string(token)])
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

    func finishOnboarding() {
        Settings.setFlag(true, for: "onboarded")
        withAnimation(.easeOut(duration: 0.35)) {
            onboarded = true
            route = .home
        }
    }

    func runSetupAgain() {
        Settings.setFlag(false, for: "onboarded")
        onboardingStep = 1
        withAnimation(.easeOut(duration: 0.35)) { onboarded = false }
    }

    // MARK: - Tasks

    /// Writes your message into the task's flow, asks the assistant about the task, and writes its answer after it.
    func ask(about task: VTask, _ text: String) async {
        guard let core else { return }
        struct Answer: Decodable, Sendable { let text: String }
        taskProblem = nil
        do {
            let _: VTask = try await core.call("tasks.addEvent", ["id": .string(task.id), "kind": "Note", "source": "you", "who": "You", "text": .string(text)])
            await refresh()
            let recent = (task.flow ?? []).suffix(6).map { "\($0.who): \($0.text)" }.joined(separator: "\n")
            let bound = task.bindings.map { "\($0.kind.rawValue) \($0.ref) (\($0.label))" }.joined(separator: ", ")
            let prompt = "About task \(task.id) “\(task.title)”. Bound: \(bound). Recent events:\n\(recent)\n\nThe engineer says: \(text)"
            let answer: Answer = try await core.call("chat.send", ["text": .string(prompt)])
            let _: VTask = try await core.call("tasks.addEvent", ["id": .string(task.id), "kind": "Answer", "source": "vision", "who": "Vision", "text": .string(answer.text)])
            await refresh()
        } catch {
            taskProblem = error.localizedDescription
        }
    }

    func open(_ id: String) async {
        taskProblem = nil
        route = .task(id)
        current = tasks.first { $0.id == id }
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

    func createTask(_ title: String) async {
        await run { core in
            let task: VTask = try await core.call("tasks.create", ["title": .string(title)])
            self.route = .task(task.id)
        }
    }

    func setState(_ id: String, _ state: TaskState) async {
        await run { core in let _: VTask = try await core.call("tasks.setState", ["id": .string(id), "state": .string(state.rawValue)]) }
    }

    func bind(_ id: String, kind: BindingKind, ref: String, label: String) async {
        await run { core in
            let _: VTask = try await core.call("tasks.bind", ["id": .string(id), "kind": .string(kind.rawValue), "ref": .string(ref), "label": .string(label)])
        }
    }

    func loadSample() async {
        await run { core in let _: [VTask] = try await core.call("dev.seed") }
    }

    // MARK: - Chat

    /// Free chat: one message to the assistant, one answer back. From Home the page first gives way to the chat: the
    /// message box glides to the bottom, then your message lands, then a placeholder holds the answer's place.
    func send(_ text: String) async {
        struct Answer: Decodable, Sendable { let text: String }
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        func pause(_ milliseconds: Int) async {
            if !still { try? await Task.sleep(for: .milliseconds(milliseconds)) }
        }
        if route != .chat {
            withAnimation(still ? nil : .spring(duration: 0.55, bounce: 0.1)) { route = .chat }
            await pause(360)
        }
        withAnimation(still ? nil : .spring(duration: 0.4, bounce: 0.15)) { chat.append(ChatMessage(role: .user, text: text)) }
        await pause(260)
        let placeholder = ChatMessage(role: .assistant, text: "Thinking", pending: true)
        withAnimation(still ? nil : .easeOut(duration: 0.3)) { chat.append(placeholder) }

        let reply: ChatMessage
        if let core {
            do {
                let answer: Answer = try await core.call("chat.send", ["text": .string(text)])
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
            if let index = chat.firstIndex(where: { $0.id == placeholder.id }) { chat[index] = reply }
        }
    }
}
