import SwiftUI
import VisionLead

/// Home: three columns. On the left the assistant and the spaces with their sessions, in the centre the assistant's
/// screen or the session in focus, and on the right a panel that can be hidden.
struct LeadView: View {
    @Environment(AppModel.self) private var model
    private var lead: LeadModel { .shared }

    var body: some View {
        HStack(spacing: 0) {
            if lead.sidebarShown {
                LeadSidebar()
                    .frame(width: 244)
                    .background(P.bgSecondary)
                    .overlay(alignment: .trailing) { Rectangle().fill(P.border).frame(width: 1) }
            }
            Group {
                switch lead.focus {
                case .assistant: AssistantScreen()
                case .session(let id): SessionScreen(id: id).id(id)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(P.bg)
            if lead.panelShown {
                LeadPanel()
                    .frame(width: 300)
                    .background(P.bg)
                    .overlay(alignment: .leading) { Rectangle().fill(P.border).frame(width: 1) }
            }
        }
        .onChange(of: model.sessions, initial: true) { lead.observe(model) }
        .onChange(of: model.chat) { lead.logToolCalls(model.chat) }
        .task { await lead.syncPolicy(model) }
        .onChange(of: model.piLink) { lead.observe(model) }
        .onChange(of: model.route) {
            // A message to the assistant from anywhere brings its screen forward.
            if model.route == .chat { lead.focus = .assistant }
        }
        .sheet(isPresented: SwiftUI.Binding(get: { lead.starting != nil }, set: { if !$0 { lead.starting = nil } })) {
            NewSessionSheet(space: lead.starting ?? Space.task.id)
        }
    }
}

// MARK: - Sidebar

struct LeadSidebar: View {
    @Environment(AppModel.self) private var model
    private var lead: LeadModel { .shared }
    @State private var naming: String?
    @State private var newName = ""
    @State private var problem: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(spacing: 1) {
                    Button {
                        lead.focus = .assistant
                    } label: {
                        HStack(spacing: 8) {
                            AssistantMark()
                            VStack(alignment: .leading, spacing: 0) {
                                Text("Assistant").font(.system(size: 13, weight: .semibold))
                                Text(lead.orchestrator.stateLine).font(.system(size: 11)).foregroundStyle(P.textSecondary)
                            }
                            Spacer(minLength: 4)
                            let count = lead.waiting(model).count
                            if count > 0 {
                                Text("\(count)").font(.system(size: 12, weight: .semibold)).foregroundStyle(P.primary)
                            }
                        }
                        .padding(.horizontal, 8)
                        .frame(minHeight: 40)
                    }
                    .buttonStyle(SourceRowStyle(selected: lead.focus == .assistant))

                    Button {
                        lead.starting = Space.task.id
                    } label: {
                        Label("New session", systemImage: "plus.square")
                            .font(.system(size: 13))
                            .padding(.horizontal, 8)
                            .frame(height: 28)
                    }
                    .buttonStyle(SourceRowStyle())
                }

                ForEach(lead.spaces) { space in
                    SpaceGroup(space: space, rename: {
                        newName = space.name
                        naming = space.id
                    })
                }
                if !lead.orchestrator.unspaced.isEmpty {
                    SpaceGroup(space: nil, rename: {})
                }

                AddSpaceRow()

                VStack(alignment: .leading, spacing: 1) {
                    SectionHeader(title: "Sources")
                    ForEach(sourceLines, id: \.kind) { line in
                        Button {
                            lead.panelShown = true
                            lead.panelTab = .sources
                        } label: {
                            HStack(spacing: 8) {
                                PlatformSquare(kind: line.kind)
                                Text(line.name).font(.system(size: 13))
                                Spacer(minLength: 4)
                                Text(line.detail).font(.system(size: 11)).foregroundStyle(P.textSecondary).lineLimit(1)
                            }
                            .padding(.horizontal, 8)
                            .frame(height: 28)
                        }
                        .buttonStyle(SourceRowStyle())
                    }
                    Button {
                        model.route = .tasks
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "list.bullet").font(.system(size: 11)).foregroundStyle(P.textSecondary).frame(width: 8)
                            Text("All tasks").font(.system(size: 13))
                            Spacer(minLength: 4)
                            Text("\(model.openCount) open").font(.system(size: 11)).foregroundStyle(P.textSecondary)
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 28)
                    }
                    .buttonStyle(SourceRowStyle())
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 10)
            .padding(.bottom, 14)
        }
        .scrollIndicators(.never)
        .alert("Rename the space", isPresented: SwiftUI.Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") {
                if let id = naming { problem = lead.renameSpace(id, to: newName) }
                naming = nil
            }
            Button("Cancel", role: .cancel) { naming = nil }
        } message: {
            Text("Sessions already in it stay in it.")
        }
        .alert(problem ?? "", isPresented: SwiftUI.Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK", role: .cancel) { problem = nil }
        }
    }

    private struct SourceLine {
        var kind: String
        var name: String
        var detail: String
    }

    /// GitLab, Jira and Slack, with what is bound to open tasks from each.
    private var sourceLines: [SourceLine] {
        let open = model.tasks.filter { $0.state != .done }
        func count(_ kind: BindingKind) -> Int { open.reduce(0) { $0 + $1.bindings.filter { $0.kind == kind }.count } }
        func detail(_ id: String, _ kind: BindingKind, _ noun: String) -> String {
            guard model.toolsConnected.contains(id) else { return "not connected" }
            let n = count(kind)
            return "\(n) \(noun)\(n == 1 ? "" : "s")"
        }
        return [
            SourceLine(kind: "gitlab", name: "GitLab", detail: detail("gitlab", .gitlab, "MR")),
            SourceLine(kind: "jira", name: "Jira", detail: detail("jira", .jira, "issue")),
            SourceLine(kind: "slack", name: "Slack", detail: detail("slack", .slack, "thread")),
        ]
    }
}

/// One space in the sidebar: a disclosure header with its count and a +, and its sessions.
private struct SpaceGroup: View {
    @Environment(AppModel.self) private var model
    private var lead: LeadModel { .shared }
    /// Nil for "Other": sessions whose name names no space.
    var space: Space?
    var rename: () -> Void
    @State private var problem: String?

    private var id: String { space?.id ?? "_other" }
    private var sessions: [LeadSession] { space.map { lead.orchestrator.sessions(in: $0.id) } ?? lead.orchestrator.unspaced }
    private var open: Bool { !lead.folded.contains(id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                Button {
                    if open { lead.folded.insert(id) } else { lead.folded.remove(id) }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 8, weight: .bold)).frame(width: 10)
                        if lead.spaceIcons, let space {
                            Image(systemName: space.symbol).font(.system(size: 10))
                        }
                        Text(space?.name ?? "Other")
                        Text("\(sessions.count)").fontWeight(.regular)
                    }
                    .font(.vSection)
                    .foregroundStyle(P.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 22)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(space?.name ?? "Other"), \(sessions.count) sessions, \(open ? "open" : "folded")")
                if let space {
                    Button {
                        lead.starting = space.id
                    } label: {
                        Image(systemName: "plus").font(.system(size: 10, weight: .semibold)).frame(width: 22, height: 22)
                    }
                    .buttonStyle(LeadQuietStyle())
                    .padding(.horizontal, -9)
                    .help("New session in \(space.name)")
                    .accessibilityLabel("New session in \(space.name)")
                }
            }
            .padding(.leading, 8)
            .padding(.trailing, 4)
            .contextMenu {
                if let space {
                    Button("New session in \(space.name)") { lead.starting = space.id }
                    Button("Rename…", action: rename)
                    Button("Move up") { lead.moveSpace(space.id, by: -1) }
                    Button("Move down") { lead.moveSpace(space.id, by: 1) }
                    Divider()
                    Button("Remove space", role: .destructive) { problem = lead.removeSpace(space.id) }
                }
            }

            if open {
                ForEach(sessions) { session in
                    SessionRow(session: session)
                }
                if sessions.isEmpty {
                    Text("No sessions yet")
                        .font(.system(size: 12))
                        .foregroundStyle(P.textSecondary)
                        .padding(.leading, 30)
                        .padding(.vertical, 2)
                }
            }
        }
        .alert(problem ?? "", isPresented: SwiftUI.Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK", role: .cancel) { problem = nil }
        }
    }
}

private struct SessionRow: View {
    private var lead: LeadModel { .shared }
    var session: LeadSession

    var body: some View {
        Button {
            lead.focus = .session(session.id)
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 8) {
                    if let ref = session.ref, ref.count <= 14 { RefChip(text: ref) }
                    Text(session.ref.map { $0.count <= 14 ? (session.name ?? session.title) : $0 } ?? session.title)
                        .font(.system(size: 13))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    StateWord(state: session.state, short: true)
                }
                if !session.lastLine.isEmpty {
                    Text(session.lastLine)
                        .font(.system(size: 11))
                        .foregroundStyle(P.textSecondary)
                        .lineLimit(1)
                }
            }
            .padding(.leading, 22)
            .padding(.trailing, 8)
            .padding(.vertical, 4)
        }
        .buttonStyle(SourceRowStyle(selected: lead.focus == .session(session.id)))
        .accessibilityLabel("\(session.title), \(session.state.word)")
    }
}

private struct AddSpaceRow: View {
    private var lead: LeadModel { .shared }
    @State private var asking = false
    @State private var name = ""
    @State private var problem: String?

    var body: some View {
        Button {
            name = lead.orchestrator.spaces.nextSuggestion?.name ?? ""
            asking = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                Text(lead.orchestrator.spaces.nextSuggestion.map { "Add a space: \($0.name), …" } ?? "Add a space")
            }
            .font(.system(size: 12))
            .foregroundStyle(P.textSecondary)
            .padding(.horizontal, 8)
            .frame(height: 26)
        }
        .buttonStyle(SourceRowStyle())
        .alert("Add a space", isPresented: $asking) {
            TextField("Name", text: $name)
            Button("Add") { problem = lead.addSpace(name) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("A session opened in it is named “<space> <key>” and stays in it.")
        }
        .alert(problem ?? "", isPresented: SwiftUI.Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK", role: .cancel) { problem = nil }
        }
    }
}

// MARK: - The assistant's screen

struct AssistantScreen: View {
    @Environment(AppModel.self) private var model
    private var lead: LeadModel { .shared }

    static let column: CGFloat = 760

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        VStack(spacing: 10) {
                            Text(lead.orchestrator.headline(tasks: lead.tasks(model)))
                                .font(.vHeadline)
                                .multilineTextAlignment(.center)
                            Text(subline)
                                .font(.system(size: 15))
                                .foregroundStyle(P.textSecondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 36)

                        let waiting = lead.waiting(model)
                        if !waiting.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(waiting) { item in WaitingCard(item: item) }
                            }
                            .accessibilityElement(children: .contain)
                            .accessibilityLabel("Waiting on you")
                        }

                        if !lead.decisions.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Step by step").font(.system(size: 13, weight: .semibold)).foregroundStyle(P.textSecondary)
                                DecisionLog(decisions: Array(lead.decisions.prefix(30)))
                            }
                        }

                        if !model.chat.isEmpty {
                            VStack(alignment: .leading, spacing: 14) {
                                Text("Chat").font(.system(size: 13, weight: .semibold)).foregroundStyle(P.textSecondary)
                                ForEach(model.chat) { message in LeadChatLine(message: message) }
                            }
                            .id("chat")
                        }
                        if let problem = model.problem {
                            Text(problem).font(.vMeta).foregroundStyle(P.caution)
                        }
                    }
                    .frame(maxWidth: Self.column)
                    .padding(.horizontal, 40)
                    .padding(.bottom, 20)
                    .frame(maxWidth: .infinity)
                }
                .onChange(of: model.chat.count) { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("chat", anchor: .bottom) } }
            }

            VStack(spacing: 10) {
                // The app's own message box: images, slash commands and the model picker come with it.
                Composer(placeholder: "Write to the assistant", large: true) { text, images in
                    Task { await model.send(text, images: images) }
                }
                HStack(spacing: 8) {
                    ForEach(QuickRequest.allCases, id: \.self) { request in
                        Button(request.label) { Task { await lead.quick(request, app: model) } }
                            .buttonStyle(PillButtonStyle())
                    }
                }
            }
            .frame(maxWidth: Self.column)
            .padding(.horizontal, 40)
            .padding(.bottom, 18)
        }
    }

    private var subline: String {
        let working = lead.orchestrator.count(.working)
        let total = lead.sessions.count
        guard total > 0 else { return "Open a session in a space, or write to the assistant." }
        return "\(working) of \(total) session\(total == 1 ? "" : "s") working. The rest can wait."
    }
}

/// A card for one thing that waits on the engineer, with what it needs and the way to it.
private struct WaitingCard: View {
    @Environment(AppModel.self) private var model
    private var lead: LeadModel { .shared }
    var item: WaitingItem

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if let ref = item.ref { RefChip(text: ref) }
                Text(item.context.isEmpty ? item.title : "\(item.context) · \(item.title)")
                    .font(.system(size: 12))
                    .foregroundStyle(P.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("Waiting on you").font(.system(size: 12, weight: .semibold)).foregroundStyle(P.primary)
            }
            Text(item.need)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                switch item.target {
                case .session(let id):
                    Button("Open the session") { lead.focus = .session(id) }.buttonStyle(PillButtonStyle(primary: true))
                    if lead.orchestrator.session(id)?.connected == true {
                        Button("Carry on") {
                            Task { await lead.perform(.message(id, text: "Carry on.", mode: .comment), app: model) }
                        }
                        .buttonStyle(PillButtonStyle())
                    }
                case .task(let id):
                    Button("Open the task") { Task { await model.open(id) } }.buttonStyle(PillButtonStyle(primary: true))
                }
            }
        }
        .leadCard()
    }
}

/// "Step by step": one line per decision, joined by a thin line, newest first.
struct DecisionLog: View {
    private var lead: LeadModel { .shared }
    var decisions: [Decision]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(decisions.enumerated()), id: \.element.id) { index, decision in
                Button {
                    if let id = decision.sessionId, lead.orchestrator.session(id) != nil { lead.focus = .session(id) }
                } label: {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: decision.symbol)
                            .font(.system(size: 13, weight: decision.standsOut ? .semibold : .regular))
                            .foregroundStyle(decision.standsOut ? P.primary : P.textSecondary)
                            .frame(width: 18, height: 18)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Assistant · \(LeadTime.clock(decision.at))")
                                .font(.system(size: 11))
                                .foregroundStyle(P.textSecondary)
                            Text(decision.text)
                                .font(.system(size: 13, weight: decision.standsOut ? .semibold : .regular))
                                .foregroundStyle(P.text)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.bottom, 12)
                        Spacer(minLength: 0)
                    }
                    .background(alignment: .topLeading) {
                        if index < decisions.count - 1 {
                            Rectangle().fill(P.border).frame(width: 1).padding(.top, 21).padding(.bottom, 3).padding(.leading, 8.5)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private struct LeadChatLine: View {
    var message: ChatMessage

    var body: some View {
        switch message.role {
        case .user:
            HStack {
                Spacer(minLength: 80)
                Text(message.text)
                    .font(.system(size: 14))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(P.bgHover, in: RoundedRectangle(cornerRadius: 14))
                    .textSelection(.enabled)
            }
        case .assistant:
            HStack(alignment: .top, spacing: 10) {
                AssistantMark(size: 14).padding(.top, 3)
                VStack(alignment: .leading, spacing: 8) {
                    // What it read or ran, and any call waiting for your press, stands above the answer.
                    if !message.tools.isEmpty { ToolCallList(calls: message.tools) }
                    if message.pending {
                        Text("Thinking…").font(.system(size: 14)).foregroundStyle(P.textSecondary)
                    } else {
                        MarkdownText(source: message.text)
                    }
                }
            }
        case .problem:
            Text(message.text).font(.system(size: 13)).foregroundStyle(P.caution)
        }
    }
}

/// The message box: a card with a borderless field and a charcoal send button, and a line under it.
struct LeadComposer: View {
    var placeholder: String
    var footer: String?
    var disabled = false
    var onSend: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: 10) {
                TextField(placeholder, text: $text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .lineLimit(1...8)
                    .focused($focused)
                    .onSubmit(send)
                    .disabled(disabled)
                Button(action: send) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(P.onCharcoal)
                        .frame(width: 30, height: 30)
                        .background(P.charcoal, in: RoundedRectangle(cornerRadius: 9))
                }
                .buttonStyle(.plain)
                .disabled(disabled || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .opacity(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.35 : 1)
                .accessibilityLabel("Send")
            }
            .padding(.leading, 18)
            .padding(.trailing, 10)
            .padding(.vertical, 12)
            .background(P.card, in: RoundedRectangle(cornerRadius: P.Radius.composer))
            .overlay(RoundedRectangle(cornerRadius: P.Radius.composer).strokeBorder(focused ? P.primary.opacity(0.4) : P.border))
            .shadow(color: P.shadow, radius: 6, y: 2)
            HStack {
                Text("Return to send")
                Spacer()
                if let footer { Text(footer) }
            }
            .font(.system(size: 11))
            .foregroundStyle(P.textSecondary)
            .padding(.horizontal, 6)
        }
    }

    private func send() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !disabled else { return }
        onSend(trimmed)
        text = ""
    }
}
