import SwiftUI

// MARK: - The connection form

/// What is being typed into the AI connection list. Shared by onboarding and Setup.
@MainActor
@Observable
final class ConnectionForm {
    /// The provider row that is open.
    var open: String?
    var address = ""
    var key = ""
    var replacing = false
    var testing = false
    var sentence: String?
    var good = false
    var models: [String] = []
    var model = ""
    var working = false
    var problem: String?

    init(open: String? = nil) { self.open = open }

    /// The provider the Model field and the Use button act on: the open row, or else the one in use.
    func subject(_ app: AppModel) -> AIProvider? {
        (open ?? app.activeProvider).flatMap(AIProvider.named).flatMap { $0.available ? $0 : nil }
    }

    func load(_ provider: AIProvider?) {
        address = provider?.address ?? ""
        model = provider?.model ?? ""
        key = ""
        replacing = false
        sentence = nil
        good = false
        models = []
        problem = nil
    }

    func toggle(_ provider: AIProvider, _ app: AppModel) {
        open = open == provider.id ? nil : provider.id
        load(subject(app))
    }

    func ready(_ app: AppModel) -> Bool {
        guard let provider = subject(app) else { return false }
        let hasAddress = !provider.needsAddress || !address.trimmingCharacters(in: .whitespaces).isEmpty || !provider.defaultAddress.isEmpty
        let hasKey = !provider.needsKey || !key.isEmpty || app.keyed.contains(provider.id)
        return hasAddress && hasKey && !model.trimmingCharacters(in: .whitespaces).isEmpty
    }

    func changed(_ app: AppModel) -> Bool {
        guard let provider = subject(app) else { return false }
        return provider.id != app.activeProvider || address != provider.address || model != provider.model || !key.isEmpty
    }

    func test(_ app: AppModel) async {
        guard let provider = subject(app) else { return }
        testing = true
        let result = await app.testConnection(provider: provider.id, address: address, typedKey: key)
        testing = false
        sentence = result.sentence
        good = result.result == "works"
        models = result.models
        if good, !models.contains(model) { model = result.suggested ?? models.first ?? "" }
    }

    func use(_ app: AppModel) async -> Bool {
        guard let provider = subject(app) else { return false }
        working = true
        problem = await app.useConnection(provider: provider.id, address: address, model: model.trimmingCharacters(in: .whitespaces), typedKey: key)
        working = false
        guard problem == nil else { return false }
        key = ""
        replacing = false
        return true
    }
}

// MARK: - Pieces

/// The small state word at the end of a row: "In use", "Key saved", "Set up".
struct Tag: View {
    let text: String
    var active = false
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(active ? P.primary : P.textSecondary)
            .padding(.horizontal, 8)
            .frame(height: 20)
            .background(active ? P.primaryLight : P.bgSecondary, in: Capsule())
            .overlay(Capsule().strokeBorder(active ? P.primary.opacity(0.35) : P.border))
            .fixedSize()
    }
}

struct FormField: View {
    let label: String
    var placeholder = ""
    var hint = ""
    var secure = false
    @SwiftUI.Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 12, weight: .semibold))
            Group {
                if secure { SecureField(placeholder, text: $text) } else { TextField(placeholder, text: $text) }
            }
            .textFieldStyle(.plain)
            .font(.vBody)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(P.bg, in: RoundedRectangle(cornerRadius: P.Radius.sm))
            .overlay(RoundedRectangle(cornerRadius: P.Radius.sm).strokeBorder(focused ? P.primary : P.border))
            .focused($focused)
            if !hint.isEmpty { Text(hint).font(.vMeta).foregroundStyle(P.textSecondary) }
        }
    }
}

/// A bordered list of rows with hairlines between them.
private struct ListBox<Item: Identifiable, Row: View>: View {
    let items: [Item]
    @ViewBuilder let row: (Item) -> Row
    var body: some View {
        Rows(items: items, row: row)
            .background(P.bg, in: RoundedRectangle(cornerRadius: P.Radius.base))
            .clipShape(RoundedRectangle(cornerRadius: P.Radius.base))
            .overlay(RoundedRectangle(cornerRadius: P.Radius.base).strokeBorder(P.border))
    }
}

private struct RowHead: View {
    let name: String
    let hint: String
    let tag: String
    var active = false
    var chevron: Bool?
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.system(size: 13, weight: .semibold))
                Text(hint).font(.vMeta).foregroundStyle(P.textSecondary).lineLimit(2)
            }
            Spacer(minLength: 8)
            Tag(text: tag, active: active)
            if let chevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(P.textSecondary)
                    .rotationEffect(.degrees(chevron ? 90 : 0))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

/// Rises into place out of a blur, a beat after the one before it.
private struct Rise: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let delay: Double
    @State private var shown = false
    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .blur(radius: shown ? 0 : 6)
            .offset(y: shown ? 0 : 6)
            .onAppear {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.4).delay(delay)) { shown = true }
            }
    }
}

extension View {
    func rise(_ step: Int = 0) -> some View { modifier(Rise(delay: Double(step) * 0.1)) }
}

// MARK: - AI connection

struct AIConnectionEditor: View {
    @Environment(AppModel.self) private var model
    @Bindable var form: ConnectionForm

    private func tag(_ provider: AIProvider) -> (String, Bool) {
        if !provider.available { return ("Not yet", false) }
        if model.activeProvider == provider.id { return ("In use", true) }
        if model.keyed.contains(provider.id) { return ("Key saved", false) }
        return (provider.address.isEmpty ? "Set up" : "Saved", false)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ListBox(items: AIProvider.all) { provider in
                let (text, active) = tag(provider)
                let open = form.open == provider.id
                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        withAnimation(.easeOut(duration: 0.2)) { form.toggle(provider, model) }
                    } label: {
                        RowHead(name: provider.name, hint: provider.hint, tag: text, active: active, chevron: open)
                    }
                    .buttonStyle(.plain)
                    if open {
                        Group {
                            if provider.available {
                                ProviderBody(provider: provider, form: form)
                            } else {
                                Text("Not available yet. Custom endpoint reaches any OpenAI-compatible service, including a gateway in front of this one.")
                                    .font(.vMeta).foregroundStyle(P.textSecondary)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.bottom, 14)
                        .transition(.opacity)
                    }
                }
                // A plain rectangle: the list box's own corners do the rounding.
                .background(active ? P.primaryLight : .clear, in: Rectangle())
            }
            if let provider = form.subject(model) {
                ModelField(form: form, provider: provider)
            }
            if let problem = form.problem {
                Text(problem).font(.vMeta).foregroundStyle(P.caution).textSelection(.enabled)
            }
        }
    }
}

private struct ProviderBody: View {
    @Environment(AppModel.self) private var model
    let provider: AIProvider
    @Bindable var form: ConnectionForm

    private var hasSavedKey: Bool { model.keyed.contains(provider.id) }
    private var idle: String {
        provider.needsKey && !hasSavedKey && form.key.isEmpty ? "Add a key to test it." : "Check it before you rely on it."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if provider.needsAddress {
                FormField(label: provider.addressLabel, placeholder: provider.addressPlaceholder, hint: provider.addressHint, text: $form.address)
            }
            if hasSavedKey && !form.replacing {
                VStack(alignment: .leading, spacing: 4) {
                    Text(provider.needsKey ? "API key" : "Key").font(.system(size: 12, weight: .semibold))
                    HStack(spacing: 8) {
                        Text(provider.keyMask ?? "").font(.system(size: 12, design: .monospaced)).foregroundStyle(P.textSecondary)
                        Button("Replace") { form.replacing = true }.buttonStyle(QuietButtonStyle())
                    }
                    .frame(height: 30)
                }
            } else {
                FormField(
                    label: provider.needsKey ? "API key" : "Key (optional)", placeholder: provider.keyPlaceholder,
                    hint: "Kept in the Keychain on this Mac.", secure: true, text: $form.key
                )
                if let url = provider.keyURL {
                    Link("Get a key from \(provider.name)", destination: url)
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(P.primary)
                }
            }
            HStack(spacing: 10) {
                Button(form.testing ? "Testing…" : "Test") { Task { await form.test(model) } }
                    .buttonStyle(ActionButtonStyle())
                    .disabled(form.testing)
                Text(form.sentence ?? idle)
                    .font(.vMeta)
                    .foregroundStyle(form.sentence == nil ? P.textSecondary : form.good ? P.success : P.caution)
                    .textSelection(.enabled)
            }
            if hasSavedKey || !provider.address.isEmpty || !provider.model.isEmpty {
                Button("Remove from this device") {
                    Task {
                        await model.removeProvider(provider.id)
                        form.load(provider)
                    }
                }
                .buttonStyle(QuietButtonStyle())
                .padding(.leading, -8)
            }
        }
    }
}

private struct ModelField: View {
    @Bindable var form: ConnectionForm
    let provider: AIProvider

    var body: some View {
        if form.models.isEmpty {
            FormField(label: "Model", placeholder: "The model's id", hint: "Type the id, or press Test on \(provider.name) to load the service's own list.", text: $form.model)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text("Model").font(.system(size: 12, weight: .semibold))
                Menu {
                    ForEach(form.models, id: \.self) { id in Button(id) { form.model = id } }
                } label: {
                    HStack {
                        Text(form.model.isEmpty ? "Pick a model" : form.model).font(.vBody)
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(P.textSecondary)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(P.bg, in: RoundedRectangle(cornerRadius: P.Radius.sm))
                    .overlay(RoundedRectangle(cornerRadius: P.Radius.sm).strokeBorder(P.border))
                    .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                Text("Loaded from the service's own model list.").font(.vMeta).foregroundStyle(P.textSecondary)
            }
        }
    }
}

// MARK: - Tools

/// A service Vision reads through one of the core's extensions, connected with a token.
struct Tool: Identifiable, Hashable {
    let id: String
    let name: String
    let hint: String
    var defaultAddress = ""
    let tokenLabel: String
    let tokenPlaceholder: String
    /// What the token must be allowed to do.
    let tokenHelp: String
    let linkTitle: String
    /// Jira has no address to assume, and its Cloud signs in with an email beside the token.
    var asksEmail = false

    static let gitlab = Tool(
        id: "gitlab", name: "GitLab", hint: "Merge requests: comments, approvals, new commits and pipelines.",
        defaultAddress: "https://gitlab.com", tokenLabel: "Access token", tokenPlaceholder: "glpat-…",
        tokenHelp: "A personal access token with the read_api scope. Vision only reads.", linkTitle: "Create a token in GitLab"
    )
    static let slack = Tool(
        id: "slack", name: "Slack", hint: "Threads you follow, and channels when a message is about your task.",
        tokenLabel: "User token", tokenPlaceholder: "xoxp-…",
        tokenHelp: "Scopes: channels:history, groups:history, channels:read, groups:read, users:read. Vision only reads.",
        linkTitle: "Create a Slack app"
    )
    static let jira = Tool(
        id: "jira", name: "Jira", hint: "Issues your tasks bind: status, comments, assignee, priority and due date.",
        tokenLabel: "API token or personal access token", tokenPlaceholder: "Paste the token",
        tokenHelp: "Jira Cloud: an API token created without scopes. Data Center: a personal access token. Vision only reads.",
        linkTitle: "Create a Jira Cloud API token", asksEmail: true
    )
    static let all = [gitlab, slack, jira]

    @MainActor var address: String { Settings.string("tools.\(id).address") ?? "" }
    @MainActor var email: String { Settings.string("tools.\(id).email") ?? "" }
    @MainActor var tokenMask: String? { Settings.string("tools.\(id).keyTail").map { String(repeating: "•", count: 16) + $0 } }

    /// Where the token is made.
    func link(address: String) -> URL? {
        if id == "slack" { return URL(string: "https://api.slack.com/apps") }
        if id == "jira" { return URL(string: "https://id.atlassian.com/manage-profile/security/api-tokens") }
        let base = address.trimmingCharacters(in: .whitespaces).isEmpty ? defaultAddress : address.trimmingCharacters(in: .whitespaces)
        return URL(string: base.hasSuffix("/") ? String(base.dropLast()) : base).map { $0.appendingPathComponent("-/user_settings/personal_access_tokens") }
    }
}

/// What is being typed into the tools list.
@MainActor
@Observable
final class ToolForm {
    var open: String?
    var address = ""
    var email = ""
    var token = ""
    var replacing = false
    var busy = false
    var sentence: String?
    var good = false

    init(open: String? = nil) { self.open = open }

    func toggle(_ tool: Tool) {
        open = open == tool.id ? nil : tool.id
        address = tool.address
        email = tool.email
        token = ""
        replacing = false
        sentence = nil
        good = false
    }

    func test(_ tool: Tool, _ app: AppModel) async {
        busy = true
        let answer = await app.testTool(tool.id, address: address, email: email, typedToken: token)
        busy = false
        sentence = answer.sentence
        good = answer.ok
    }

    func connect(_ tool: Tool, _ app: AppModel) async {
        busy = true
        let problem = await app.connectTool(tool.id, address: address, email: email, typedToken: token)
        busy = false
        sentence = problem ?? "Connected."
        good = problem == nil
        if problem == nil {
            token = ""
            replacing = false
        }
    }
}

private struct ToolRow: Identifiable {
    let id: String
    let name: String
    let hint: String
    let tag: String
    var active = false
    var tool: Tool?
    /// The row that opens onto installing Vision's extension in pi.
    var installsPi = false
}

struct ToolsList: View {
    @Environment(AppModel.self) private var model
    // In a snapshot render one row (GitLab, unless the render says otherwise) starts open, so the picture shows the form.
    @State private var form = ToolForm(open: Snapshotter.folder == nil ? nil : Snapshotter.openTool)

    @State private var piOpen = false

    private func source(_ id: String) -> WatchSource? { model.sources.first { $0.id == id } }

    private var rows: [ToolRow] {
        let pi = source("pi")
        let count = model.sessions.filter { $0.tool == "pi" }.count
        var rows = Tool.all.map { tool in
            let connected = model.toolsConnected.contains(tool.id)
            return ToolRow(
                id: tool.id, name: tool.name, hint: connected ? (source(tool.id)?.detail ?? tool.hint) : tool.hint,
                tag: connected ? "Connected" : tool.tokenMask == nil ? "Set up" : "Token saved", active: connected, tool: tool
            )
        }
        rows += [
            ToolRow(
                id: "pi", name: "pi sessions",
                hint: pi?.on == true ? "\(Rich.count(count)) session\(count == 1 ? "" : "s") in the last week. Read from pi's session files." : (pi?.detail ?? "Not found on this Mac."),
                tag: model.piLink?.installed == true ? (model.piLink?.outdated == true ? "Update" : "Installed") : pi?.on == true ? "Found" : "Not found",
                active: pi?.on == true, installsPi: model.piLink != nil
            ),
            ToolRow(id: "opencode", name: "opencode sessions", hint: source("opencode")?.detail ?? "Not found on this Mac.", tag: "Not yet"),
        ]
        if let hooks = source("webhooks") {
            rows.append(ToolRow(id: "webhooks", name: hooks.label, hint: hooks.detail, tag: hooks.on ? "On" : "Off", active: hooks.on))
        }
        return rows
    }

    var body: some View {
        ListBox(items: rows) { row in
            if let tool = row.tool {
                let open = form.open == tool.id
                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        withAnimation(.easeOut(duration: 0.2)) { form.toggle(tool) }
                    } label: {
                        RowHead(name: row.name, hint: row.hint, tag: row.tag, active: row.active, chevron: open)
                    }
                    .buttonStyle(.plain)
                    if open {
                        ToolBody(tool: tool, form: form).padding(.horizontal, 14).padding(.bottom, 14).transition(.opacity)
                    }
                }
                // A plain rectangle: the list box's own corners do the rounding.
                .background(row.active ? P.primaryLight : .clear, in: Rectangle())
            } else if row.installsPi {
                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        withAnimation(.easeOut(duration: 0.2)) { piOpen.toggle() }
                    } label: {
                        RowHead(name: row.name, hint: row.hint, tag: row.tag, active: row.active, chevron: piOpen)
                    }
                    .buttonStyle(.plain)
                    if piOpen {
                        PiToolBody().padding(.horizontal, 14).padding(.bottom, 14).transition(.opacity)
                    }
                }
                // A plain rectangle: the list box's own corners do the rounding.
                .background(row.active ? P.primaryLight : .clear, in: Rectangle())
            } else {
                RowHead(name: row.name, hint: row.hint, tag: row.tag, active: row.active)
            }
        }
    }
}

private struct ToolBody: View {
    @Environment(AppModel.self) private var model
    let tool: Tool
    @Bindable var form: ToolForm

    private var connected: Bool { model.toolsConnected.contains(tool.id) }
    private var hasSavedToken: Bool { tool.tokenMask != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !tool.defaultAddress.isEmpty {
                FormField(label: "Address", placeholder: tool.defaultAddress, hint: "Leave it empty for \(tool.defaultAddress). A company's own GitLab goes here.", text: $form.address)
            }
            if tool.asksEmail {
                FormField(label: "Address", placeholder: "https://yourteam.atlassian.net", hint: "Your Jira Cloud site, or your company's own Jira.", text: $form.address)
                FormField(label: "Email (Jira Cloud only)", placeholder: "you@company.com", hint: "Cloud: the email you sign in with. A company's own Jira (Data Center): leave it empty.", text: $form.email)
            }
            if hasSavedToken && !form.replacing {
                VStack(alignment: .leading, spacing: 4) {
                    Text(tool.tokenLabel).font(.system(size: 12, weight: .semibold))
                    HStack(spacing: 8) {
                        Text(tool.tokenMask ?? "").font(.system(size: 12, design: .monospaced)).foregroundStyle(P.textSecondary)
                        Button("Replace") { form.replacing = true }.buttonStyle(QuietButtonStyle())
                    }
                    .frame(height: 30)
                }
            } else {
                FormField(label: tool.tokenLabel, placeholder: tool.tokenPlaceholder, hint: tool.tokenHelp + " Kept in the Keychain on this Mac.", secure: true, text: $form.token)
                if let url = tool.link(address: form.address) {
                    Link(tool.linkTitle, destination: url).font(.system(size: 12, weight: .semibold)).foregroundStyle(P.primary)
                }
            }
            HStack(spacing: 10) {
                Button(form.busy ? "Working…" : "Test") { Task { await form.test(tool, model) } }
                    .buttonStyle(ActionButtonStyle())
                    .disabled(form.busy)
                Button(connected ? "Reconnect" : "Connect") { Task { await form.connect(tool, model) } }
                    .buttonStyle(ActionButtonStyle(primary: true))
                    .disabled(form.busy || (form.token.isEmpty && !hasSavedToken))
                    .opacity(form.token.isEmpty && !hasSavedToken ? 0.45 : 1)
                Text(form.sentence ?? (form.token.isEmpty && !hasSavedToken ? "Add a token to test it." : "Check it before you rely on it."))
                    .font(.vMeta)
                    .foregroundStyle(form.sentence == nil ? P.textSecondary : form.good ? P.success : P.caution)
                    .textSelection(.enabled)
            }
            if tool.id == "gitlab" && connected { InstantUpdates() }
            if connected || hasSavedToken {
                Button("Remove from this device") {
                    Task {
                        await model.disconnectTool(tool.id)
                        form.toggle(tool)
                        form.toggle(tool)
                    }
                }
                .buttonStyle(QuietButtonStyle())
                .padding(.leading, -8)
            }
        }
    }
}

// MARK: - Onboarding

struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    // In a snapshot render the custom row starts open, so the picture shows the form.
    @State private var form = ConnectionForm(open: Snapshotter.folder == nil ? nil : "anthropic")

    private var step: Int { model.onboardingStep }

    private func go(_ next: Int) {
        withAnimation(.easeOut(duration: 0.25)) { model.onboardingStep = next }
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch step {
                case 1: welcome
                case 2: connect
                case 3: tools
                case 4: PermissionsStep()
                default: ready
                }
            }
            .frame(width: 560)
            .frame(maxHeight: .infinity)
            .id(step)
            .transition(.opacity)
            footer.frame(width: 560).padding(.top, 16).padding(.bottom, 24)
        }
        .frame(maxWidth: .infinity)
        .onAppear { form.load(form.subject(model)) }
    }

    private var mark: some View {
        ZStack {
            Circle().strokeBorder(P.primary.opacity(0.2), lineWidth: 1.5)
            Circle().strokeBorder(P.primary.opacity(0.5), lineWidth: 1.5).padding(9)
            Circle().fill(P.primary).padding(19)
        }
        .frame(width: 48, height: 48)
        .accessibilityHidden(true)
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 16) {
            mark
            Text("One place for the work that needs you.").font(.vDisplay).padding(.top, 4).rise()
            Text("Vision keeps a task for each piece of work and binds its Jira issue, merge requests, Slack threads and coding sessions to it.")
                .font(.system(size: 14)).lineSpacing(4).foregroundStyle(P.textSecondary).rise(1)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array([
                    "Events on anything bound flow into the task, in order.",
                    "When something needs you, the notch opens and a notification arrives.",
                    "Vision drafts replies and reviews. Nothing is sent until you send it.",
                ].enumerated()), id: \.offset) { index, line in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        IDChip(text: "\(index + 1)")
                        Text(line).font(.system(size: 14))
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(P.bgSecondary, in: RoundedRectangle(cornerRadius: P.Radius.base))
            .overlay(RoundedRectangle(cornerRadius: P.Radius.base).strokeBorder(P.border))
            .rise(2)
            Text("Setup takes about two minutes. Everything here can be changed later in Settings.")
                .font(.vMeta).foregroundStyle(P.textSecondary).rise(3)
        }
        .frame(maxHeight: .infinity, alignment: .center)
    }

    private var connect: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Connect your AI").font(.vHeading)
                    Text("Pick the one you use. The key stays on this Mac, in the Keychain.").font(.vMeta).foregroundStyle(P.textSecondary)
                }
                .rise()
                AIConnectionEditor(form: form).rise(1)
            }
            .padding(.top, 32)
            .padding(.horizontal, 1)
        }
        .scrollIndicators(.never)
    }

    private var tools: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Connect the tools Vision watches.").font(.vHeading)
                    Text("GitLab, Slack and Jira connect with a token each; Vision only reads them. Every one is optional and can be added later in Settings.")
                        .font(.vMeta).foregroundStyle(P.textSecondary)
                }
                .rise()
                ToolsList().rise(1)
            }
            .padding(.top, 32)
            .padding(.horizontal, 1)
        }
        .scrollIndicators(.never)
    }

    private var ready: some View {
        let count = model.sessions.filter { $0.tool == "pi" }.count
        let lines: [(String, String)] = [
            ("Model", model.connectionSummary ?? "No AI connection yet. Add one in Settings when you are ready."),
            ("Tools", model.toolsSummary),
            ("Sessions", model.sources.first { $0.id == "pi" }?.on == true
                ? "pi found, \(Rich.count(count).lowercased()) session\(count == 1 ? "" : "s"). Name one with an issue key and it binds to its task."
                : "pi was not found on this Mac."),
        ]
        return VStack(alignment: .leading, spacing: 16) {
            mark
            Text("You are set.").font(.vDisplay).padding(.top, 4).rise()
            VStack(spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                    if index > 0 { Rectangle().fill(P.border).frame(height: 1) }
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(line.0).font(.vRowTitle).frame(width: 96, alignment: .leading)
                        Text(line.1).font(.vBody).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: P.Radius.base).strokeBorder(P.border))
            .rise(1)
            Text("Vision starts with no tasks. Create one yourself, or let a webhook write into one.")
                .font(.vMeta).foregroundStyle(P.textSecondary).rise(2)
        }
        .frame(maxHeight: .infinity, alignment: .center)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                ForEach(1...5, id: \.self) { index in
                    Circle().fill(index <= step ? P.primary : P.border).frame(width: 6, height: 6)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Step \(step) of 5")
            Text("\(step) of 5").font(.system(size: 12, weight: .semibold)).foregroundStyle(P.textSecondary)
            Spacer()
            if step > 1 { Button("Back") { go(step - 1) }.buttonStyle(QuietButtonStyle()) }
            switch step {
            case 1:
                Button("Set up Vision") { go(2) }.buttonStyle(ActionButtonStyle(primary: true))
            case 2:
                if form.ready(model) {
                    Button(form.working ? "Connecting…" : "Continue") {
                        Task { if await form.use(model) { go(3) } }
                    }
                    .buttonStyle(ActionButtonStyle(primary: true))
                    .disabled(form.working)
                } else {
                    Button("Skip for now") { go(3) }.buttonStyle(ActionButtonStyle())
                }
            case 3, 4:
                Button("Continue") { go(step + 1) }.buttonStyle(ActionButtonStyle(primary: true))
            default:
                Button("Open Vision") { model.finishOnboarding() }.buttonStyle(ActionButtonStyle(primary: true))
            }
        }
    }
}

// MARK: - Setup

struct SettingsBlock<Content: View>: View {
    let title: String
    var hint = ""
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 15, weight: .semibold))
                if !hint.isEmpty { Text(hint).font(.vMeta).foregroundStyle(P.textSecondary) }
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SwitchRow: View {
    let title: String
    let hint: String
    @SwiftUI.Binding var isOn: Bool
    var enabled = true
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(hint).font(.vMeta).foregroundStyle(P.textSecondary)
            }
            Spacer()
            Toggle(title, isOn: $isOn).toggleStyle(.switch).controlSize(.small).labelsHidden().tint(P.primary).disabled(!enabled)
        }
        .padding(.vertical, 8)
        .opacity(enabled ? 1 : 0.6)
    }
}

private struct AppearanceRow: View {
    @SwiftUI.Binding var selection: Appearance
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Appearance").font(.system(size: 13, weight: .medium))
                Text("System follows macOS. The notch stays black.").font(.vMeta).foregroundStyle(P.textSecondary)
            }
            Spacer()
            HStack(spacing: 2) {
                ForEach(Appearance.allCases, id: \.self) { choice in
                    let selected = selection == choice
                    Button { selection = choice } label: {
                        Text(choice.title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(selected ? P.primary : P.textSecondary)
                            .padding(.horizontal, 12)
                            .frame(height: 24)
                            .background(selected ? P.primaryLight : .clear, in: RoundedRectangle(cornerRadius: P.Radius.xs))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(3)
            .background(P.bgSecondary, in: RoundedRectangle(cornerRadius: P.Radius.sm))
            .overlay(RoundedRectangle(cornerRadius: P.Radius.sm).strokeBorder(P.border))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Appearance")
        }
        .padding(.vertical, 8)
    }
}

struct SetupView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.settingsScroll) private var driven
    @State private var form = ConnectionForm()
    @State private var own = SettingsScroll()
    @State private var position = ScrollPosition()

    nonisolated private static let page = "settings"

    var body: some View {
        let scroll = driven ?? own
        GeometryReader { window in
            HStack(spacing: 0) {
                if window.size.width >= SettingsLayout.listFrom { SettingsSectionList(scroll: scroll) }
                ScrollView {
                    VStack(alignment: .leading, spacing: SettingsLayout.gap) {
                        ForEach(SettingsSection.allCases) { section in
                            block(section)
                                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.page)).minY } action: { scroll.measured(section, top: $0) }
                        }
                    }
                    .frame(maxWidth: SettingsLayout.column, alignment: .leading)
                    .padding(.horizontal, SettingsLayout.side)
                    .padding(.vertical, SettingsLayout.gap)
                    .frame(maxWidth: .infinity)
                    .coordinateSpace(.named(Self.page))
                }
                .scrollPosition($position)
                .onScrollGeometryChange(for: SettingsPlace.self) { geometry in
                    SettingsPlace(offset: geometry.contentOffset.y + geometry.contentInsets.top, height: geometry.containerSize.height, length: geometry.contentSize.height)
                } action: { _, new in scroll.moved(to: new) }
                .onScrollPhaseChange { _, phase in scroll.phase(phase) }
                .onChange(of: scroll.destination) { _, destination in
                    guard let destination else { return }
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { position.scrollTo(y: destination) }
                    scroll.destination = nil
                }
            }
        }
        .onAppear { form.load(form.subject(model)) }
    }

    @ViewBuilder private func block(_ section: SettingsSection) -> some View {
        @Bindable var model = model
        switch section {
        case .ai:
            SettingsBlock(title: section.title, hint: section.hint) {
                AIConnectionEditor(form: form)
                if let provider = form.subject(model), form.changed(model) {
                    Button(form.working ? "Connecting…" : "Use \(provider.name)") { Task { _ = await form.use(model) } }
                        .buttonStyle(ActionButtonStyle(primary: true))
                        .disabled(!form.ready(model) || form.working)
                }
            }
        case .tools:
            SettingsBlock(title: section.title, hint: section.hint) { ToolsList() }
        case .mcp:
            SettingsBlock(title: section.title, hint: section.hint) { McpServersList() }
        case .skills:
            SettingsBlock(title: section.title, hint: section.hint) { SkillsList() }
        case .codeMode:
            SettingsBlock(title: section.title, hint: section.hint) { CodeModeRow() }
        case .interruptions:
            SettingsBlock(title: section.title, hint: section.hint) {
                VStack(spacing: 0) {
                    SwitchRow(title: "Open the notch", hint: "A strip at the top of the screen that opens on what is waiting.", isOn: $model.notchEnabled)
                    Rectangle().fill(P.border).frame(height: 1)
                    NotificationRows()
                    Rectangle().fill(P.border).frame(height: 1)
                    SwitchRow(title: "Nudge me inside a chat", hint: "Not built yet.", isOn: .constant(false), enabled: false)
                }
            }
        case .permissions:
            PermissionsBlock()
        case .updates:
            SettingsBlock(title: section.title, hint: section.hint) { UpdateRows() }
        case .general:
            SettingsBlock(title: section.title, hint: section.hint) {
                VStack(spacing: 0) {
                    AppearanceRow(selection: $model.appearance)
                    Rectangle().fill(P.border).frame(height: 1)
                    LoginItemRow()
                }
                Button("Run setup again") { model.runSetupAgain() }.buttonStyle(QuietButtonStyle()).padding(.leading, -8)
            }
        }
    }
}
