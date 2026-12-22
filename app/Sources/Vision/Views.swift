import AppKit
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                TitleBar()
                Rectangle().fill(P.glassBorder).frame(height: 1)
            }
            .background(P.bg.overlay(P.glass))
            .zIndex(1)
            HStack(spacing: 0) {
                Group {
                    if !model.onboarded {
                        OnboardingView().transition(.opacity)
                    } else {
                        switch model.route {
                        // The lead's three columns; a message to the assistant lands on its screen there.
                        case .home, .chat: LeadView()
                        case .tasks: TasksView()
                        case .sessions: SessionsView()
                        case .watching: WatchingView()
                        case .setup: SetupView()
                        case .task: TaskView()
                        case .review: ReviewView()
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // Your tasks stay beside Home, a chat and a task's flow, so switching is one click.
                if model.onboarded && model.showsRail { TaskRail() }
            }
            .modifier(HomeArrival())
        }
        .modifier(HomeFlightLayer())
        .modifier(UpdateSheets())
        .background(P.bg)
        .background(TitleBarChrome())
        .foregroundStyle(P.text)
        .ignoresSafeArea(.container, edges: .top)
    }
}

// MARK: - Title bar

private struct NavButtonStyle: ButtonStyle {
    var current = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(current ? P.text : P.textSecondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(configuration.isPressed || current ? P.bgHover : .clear, in: RoundedRectangle(cornerRadius: P.Radius.sm))
            .contentShape(Rectangle())
    }
}

private struct TitleBar: View {
    @Environment(AppModel.self) private var model
    @Environment(UpdateCenter.self) private var updates

    private var title: String {
        guard model.onboarded else { return "Welcome to Vision" }
        switch model.route {
        case .home, .chat:
            guard let session = LeadModel.shared.focusedSession else { return "Vision" }
            let name = session.name ?? session.title
            guard let ref = session.ref, !name.contains(ref) else { return name }
            return "\(ref) · \(name)"
        case .tasks: return "Tasks"
        case .sessions: return "Sessions"
        case .watching: return "Watching"
        case .setup: return "Settings"
        case .task(let id): return model.current.map { "\($0.key) · \($0.title)" } ?? model.key(of: id)
        case .review(let task, _): return model.review.map { "\(model.key(of: task)) · !\($0.iid) threads" } ?? "\(model.key(of: task)) · threads"
        }
    }

    var body: some View {
        ZStack {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(P.textSecondary)
                .lineLimit(1)
                // Alike on both sides, so the title stays centred when the update mark joins the right-hand buttons.
                .padding(.horizontal, updates.offered == nil ? 330 : 354)
            if model.onboarded {
                HStack(spacing: 2) {
                    if model.route == .home || model.route == .chat {
                        Button {
                            LeadModel.shared.sidebarShown.toggle()
                        } label: {
                            Image(systemName: "sidebar.left").font(.system(size: 13, weight: .regular))
                        }
                        .buttonStyle(NavButtonStyle(current: false))
                        .accessibilityLabel(LeadModel.shared.sidebarShown ? "Hide the sidebar" : "Show the sidebar")
                        .help(LeadModel.shared.sidebarShown ? "Hide the sidebar" : "Show the sidebar")
                    }
                    HistoryButtons().buttonStyle(NavButtonStyle())
                    HomeButton()
                    Spacer()
                    UpdateMarker().buttonStyle(NavButtonStyle())
                    NewTaskButton().buttonStyle(NavButtonStyle())
                    Button("Decisions \(LeadModel.shared.waiting(model).count)") {
                        LeadModel.shared.focus = .assistant
                        model.route = .home
                    }
                    .buttonStyle(NavButtonStyle(current: (model.route == .home || model.route == .chat) && LeadModel.shared.focus == .assistant))
                    Button("Sessions \(model.sessions.count)") {
                        LeadModel.shared.panelShown = true
                        LeadModel.shared.panelTab = .live
                        model.route = .home
                    }
                    .buttonStyle(NavButtonStyle())
                    Button {
                        model.route = .watching
                    } label: {
                        HStack(spacing: 6) {
                            Circle().fill(P.success).frame(width: 6, height: 6)
                            Text("Watching \(model.sources.filter(\.on).count)")
                        }
                    }
                    .buttonStyle(NavButtonStyle(current: model.route == .watching))
                    Button {
                        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                        model.appearance = dark ? .light : .dark
                    } label: {
                        Image(systemName: "circle.lefthalf.filled").font(.system(size: 13, weight: .regular))
                    }
                    .buttonStyle(NavButtonStyle())
                    .accessibilityLabel("Switch between light and dark")
                    .help("Switch between light and dark")
                    Button {
                        model.route = .setup
                    } label: {
                        Image(systemName: "gearshape").font(.system(size: 13, weight: .semibold))
                    }
                    .buttonStyle(NavButtonStyle(current: model.route == .setup))
                    .accessibilityLabel("Settings")
                    .help("Settings")
                    if model.route == .home || model.route == .chat {
                        Button {
                            LeadModel.shared.panelShown.toggle()
                        } label: {
                            Image(systemName: "sidebar.right").font(.system(size: 13, weight: .regular))
                        }
                        .buttonStyle(NavButtonStyle())
                        .accessibilityLabel(LeadModel.shared.panelShown ? "Hide the panel" : "Show the panel")
                        .help(LeadModel.shared.panelShown ? "Hide the panel" : "Show the panel")
                    }
                }
                // Room for the traffic lights.
                .padding(.leading, 78)
                .padding(.trailing, 12)
            }
        }
        .frame(height: TitleBarChrome.barHeight)
    }
}

// MARK: - Shared pieces

/// The message box: a prompt glyph, a field, a round send button, and a line with the hint and the model.
struct Composer: View {
    @Environment(AppModel.self) private var model
    var placeholder: String
    var hint = "Return to send"
    /// The roomier box on Home and in a free chat: larger type and two lines of space.
    var large = false
    var autofocus = false
    var onSend: (String, [Attachment]) -> Void
    @State private var text = Snapshotter.draft
    @State private var attached = Attached(images: Snapshotter.attachments)
    @State private var dropping = false
    @State private var slash = SlashState()
    /// How far down the window the box begins.
    @State private var top: CGFloat = 0
    @FocusState private var focused: Bool

    /// The list above the box: for a command being typed, or the models when the model's name was clicked.
    private var menu: SlashMenu? {
        if slash.overDraft { return SlashMenu.models("", model) }
        return slash.dismissed ? nil : SlashCommand.menu(for: text, model)
    }

    private func choose(_ row: SlashRow) {
        switch row.choice {
        case .write(let written):
            text = written
            slash.caret += 1
        case .run(let action):
            // Opened over a message being written, the list leaves it alone.
            if slash.overDraft { slash.overDraft = false } else { text = "" }
            slash.problem = nil
            Task { slash.problem = await action(model) }
        case .fill(let fetch):
            text = ""
            slash.problem = nil
            Task {
                let fetched = await fetch(model)
                if let written = fetched.text, text.isEmpty {
                    text = written
                    slash.caret += 1
                } else {
                    slash.problem = fetched.problem ?? "The box was no longer empty, so the prompt was left out."
                }
            }
        }
        focused = true
    }

    private func take(_ key: SlashKeys.Key) -> Bool {
        guard let menu else {
            // Return on a command whose list was closed brings the list back: the command is never sent.
            guard key == .enter, SlashCommand.isCommand(text) else { return false }
            slash.dismissed = false
            return true
        }
        let rows = menu.rows
        let at = rows.firstIndex { $0.id == menu.highlighted(slash.picked)?.id }
        switch key {
        case .up, .down:
            if let at { slash.picked = rows[min(max(at + (key == .up ? -1 : 1), 0), rows.count - 1)].id }
        case .enter:
            if let at { choose(rows[at]) }
        case .escape:
            closeMenu()
        }
        return true
    }

    private func closeMenu() {
        // What a click wrote into an empty box goes with the list; what you typed stays.
        if slash.openedByClick { text = "" }
        slash.dismissed = !slash.overDraft
        slash.overDraft = false
        slash.openedByClick = false
    }

    private func toggleModels() {
        if menu?.id == "model" { return closeMenu() }
        slash.picked = nil
        if text.isEmpty {
            slash.openedByClick = true
            text = "/model "
        } else if SlashCommand.menu(for: text, model)?.id == "model" {
            slash.dismissed = false
        } else {
            slash.overDraft = true
        }
        focused = true
        slash.caret += 1
    }

    private func send() {
        // A command is never sent to the assistant.
        if !slash.overDraft {
            if let menu {
                if let row = menu.highlighted(slash.picked) { choose(row) }
                return
            }
            if SlashCommand.isCommand(text) {
                slash.dismissed = false
                return
            }
        }
        slash.overDraft = false
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let images = attached.images
        guard !trimmed.isEmpty || !images.isEmpty else { return }
        text = ""
        attached = Attached()
        onSend(trimmed, images)
    }

    var body: some View {
        VStack(spacing: large ? 8 : 4) {
            if !attached.images.isEmpty { AttachmentStrip(attached: $attached) }
            HStack(alignment: large ? .top : .center, spacing: large ? 10 : 8) {
                Text(">")
                    .font(.system(size: large ? 16 : 14, weight: .semibold, design: .monospaced))
                    .foregroundStyle(P.primary)
                    .accessibilityHidden(true)
                TextField(placeholder, text: $text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: large ? 16 : 13))
                    .lineLimit(large ? 2...6 : 1...4)
                    .focused($focused)
                    .onSubmit(send)
                AttachButton(attached: $attached, size: large ? 34 : 28)
                Button(action: send) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: large ? 14 : 12, weight: .bold))
                        .foregroundStyle(P.onPrimary)
                        .frame(width: large ? 34 : 28, height: large ? 34 : 28)
                        .background(P.primary, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Send")
            }
            HStack {
                if let problem = attached.problem ?? slash.problem {
                    Text(problem).foregroundStyle(P.caution)
                } else {
                    Text(dropping ? "Drop to attach" : menu == nil ? hint : "Up and Down to move, Return to choose, Esc to close")
                }
                Spacer()
                Button(action: toggleModels) {
                    Text(model.modelName ?? "no model set")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Model: \(model.modelName ?? "not set"). Change it")
                .help("Change the model. You can also type /model.")
            }
            .font(.system(size: 11))
            .foregroundStyle(P.textSecondary)
        }
        .padding(.leading, large ? 18 : 14)
        .padding(.trailing, large ? 12 : 10)
        .padding(.top, large ? 16 : 8)
        .padding(.bottom, large ? 10 : 6)
        .background(P.bg, in: RoundedRectangle(cornerRadius: large ? 20 : P.Radius.xl))
        .overlay(RoundedRectangle(cornerRadius: large ? 20 : P.Radius.xl).strokeBorder(focused || dropping ? P.primary : P.border, lineWidth: dropping ? 2 : 1))
        .overlay(ImageIntake(attached: $attached, targeted: $dropping))
        .overlay(SlashKeys(caret: slash.caret, text: text, take: take))
        .shadow(color: focused ? P.primary.opacity(0.18) : .black.opacity(0.12), radius: focused ? (large ? 12 : 7) : 6, y: 4)
        .animation(.easeOut(duration: 0.2), value: focused)
        // Above the box, outside its own height, so nothing moves when it comes and goes.
        .overlay(alignment: .top) {
            // Hung from a line along the box's top edge, so that its bottom sits there however tall it is.
            Color.clear.frame(height: 0).overlay(alignment: .bottomLeading) {
                if let menu {
                    SlashMenuView(menu: menu, highlighted: menu.highlighted(slash.picked)?.id, room: top - TitleBarChrome.barHeight - 14, choose: choose) { slash.picked = $0.id }
                        .offset(y: -6)
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { top = $0 }
        .holdsUnsent(!attached.images.isEmpty || (!SlashCommand.isCommand(text) && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
        .onChange(of: text) { slash.typed(text) }
        .onChange(of: menu?.id, initial: true) { menu?.opened(model) }
        .onAppear { if autofocus { focused = true } }
    }
}

/// Where the message box is with its command list.
private struct SlashState {
    /// The row the arrows or the pointer are on.
    var picked: String?
    /// Closed with Escape; the next change to the text brings it back.
    var dismissed = false
    /// The models, opened by a click while a message was being written.
    var overDraft = false
    var openedByClick = false
    var caret = 0
    /// Why the last command did not work.
    var problem: String?

    mutating func typed(_ text: String) {
        picked = nil
        dismissed = false
        overDraft = false
        problem = nil
        if text != "/model " { openedByClick = false }
    }
}

/// Leaves and arrives through a blur, as text does when it streams in.
private struct BlurFade: ViewModifier {
    let hidden: Bool
    var rise: CGFloat = 0
    func body(content: Content) -> some View {
        content.opacity(hidden ? 0 : 1).blur(radius: hidden ? 8 : 0).offset(y: hidden ? rise : 0)
    }
}

extension AnyTransition {
    static var blurFade: AnyTransition { .modifier(active: BlurFade(hidden: true), identity: BlurFade(hidden: false)) }
    static var blurRise: AnyTransition { .modifier(active: BlurFade(hidden: true, rise: 8), identity: BlurFade(hidden: false)) }
}

private struct GroupLabel: View {
    let title: String
    var count: Int?
    var body: some View {
        HStack(spacing: 8) {
            Text(title).fontWeight(.semibold)
            if let count { Text("\(count)") }
        }
        .font(.vMeta)
        .foregroundStyle(P.textSecondary)
        .padding(.horizontal, 8)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct HoverRow<Content: View>: View {
    var height: CGFloat
    /// Drawn as if hovered: the row for what is open now.
    var current = false
    var action: () -> Void
    @ViewBuilder var content: Content
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            content
                .padding(.horizontal, 8)
                .frame(minHeight: height)
                .background(hovering || current ? P.primaryLight : .clear, in: Rectangle())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
    }
}

/// What is bound to a task, as one glyph per kind of source.
private struct BoundGlyphs: View {
    let task: VTask
    var body: some View {
        HStack(spacing: 4) {
            ForEach(["jira", "gitlab", "slack", "session"].filter { kind in task.bindings.contains { $0.kind.rawValue == kind } }, id: \.self) { kind in
                Glyph(kind: kind, size: 14)
            }
        }
        .foregroundStyle(P.textSecondary)
    }
}

/// One task as a row: id, title, the latest event, what is bound, and when it last moved.
struct TaskRow: View {
    @Environment(AppModel.self) private var model
    let task: VTask
    /// The Tasks screen spells the bound things out instead of drawing glyphs.
    var spelled = false
    /// The rail is narrow: no glyphs, and the open task is marked.
    var compact = false
    var current = false

    private var boundText: String {
        task.bindings.isEmpty ? "nothing bound yet" : task.bindings.map { $0.kind == .session ? "\($0.label): \($0.ref)" : $0.name }.joined(separator: " · ")
    }

    var body: some View {
        HoverRow(height: spelled ? 46 : 48, current: current) {
            Task { await model.open(task.id) }
        } content: {
            HStack(spacing: spelled ? 12 : 10) {
                TaskChip(id: task.id, key: task.key)
                    .overlay(alignment: .topTrailing) {
                        if task.unreadCount > 0 {
                            UnreadBadge(count: task.unreadCount).offset(x: 7, y: -7).accessibilityLabel("\(task.unreadCount) unread")
                        }
                    }
                    .frame(minWidth: model.keyColumn)
                VStack(alignment: .leading, spacing: 0) {
                    Text(task.title).font(.vRowTitle).lineLimit(1)
                    // A waiting task says what for; the rest say what happened last.
                    if task.state == .waiting, let asks = task.asks, let first = asks.first {
                        HStack(spacing: 6) {
                            Text(first.plain).lineLimit(1)
                            if asks.count > 1 { Text("+\(asks.count - 1)").fontWeight(.semibold).fixedSize() }
                        }
                        .font(.vMeta).foregroundStyle(P.textSecondary)
                    } else if !task.last.isEmpty {
                        // With something unread the line reads as new.
                        Text(task.last).font(.vMeta.weight(task.unreadCount > 0 ? .semibold : .regular))
                            .foregroundStyle(task.unreadCount > 0 ? P.text : P.textSecondary).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if spelled {
                    Text(boundText).font(.vMono).lineLimit(1).truncationMode(.tail).frame(width: 300, alignment: .leading)
                } else if !compact {
                    BoundGlyphs(task: task)
                }
                Text(Rel.ago(task.updatedAt)).font(.vMeta).foregroundStyle(P.textSecondary).frame(minWidth: spelled ? 36 : 0, alignment: .trailing)
            }
        }
        .contextMenu {
            CopyKeyButton(key: task.key)
            DeleteTaskButton(task: task)
        }
    }
}

// MARK: - Home

/// Home, and the free chat it turns into: the chat keeps the centre of the window and your tasks sit in the rail beside
/// it. Typing on Home fades the greeting out, the message box glides to the bottom, and the conversation takes the
/// space above it.
struct HomeView: View {
    @Environment(AppModel.self) private var model

    static let column: CGFloat = 680

    private var chatting: Bool { model.route == .chat }

    private var subtitle: String {
        model.later.isEmpty ? "Open a task, or just start typing." : "\(Rich.count(model.later.count)) more can wait. Open a task, or just start typing."
    }

    var body: some View {
        VStack(spacing: 0) {
            if chatting {
                ChatLog().transition(.opacity)
            } else {
                VStack(spacing: 0) {
                    // A third of the way down when there is room, closer to the top when there is not.
                    Spacer(minLength: 28).frame(maxHeight: 130)
                    Orb().modifier(HomeSeat())
                    Text(model.headline)
                        .font(.vDisplay)
                        .multilineTextAlignment(.center)
                        .padding(.top, 12)
                    Text(subtitle)
                        .font(.system(size: 14))
                        .foregroundStyle(P.textSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.top, 6)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 18)
                .transition(.blurFade)
            }

            Composer(placeholder: chatting ? "Message Vision" : "Ask Vision, or say what you are working on", large: true, autofocus: true) { text, images in
                Task { await model.send(text, images: images) }
            }
            .frame(maxWidth: Self.column)
            .padding(.horizontal, 24)
            .padding(.bottom, chatting ? 22 : 0)

            if !chatting {
                VStack(spacing: 0) {
                    if let problem = model.problem {
                        Text(problem).font(.vMeta).foregroundStyle(P.caution).multilineTextAlignment(.center).padding(.top, 12).padding(.horizontal, 24)
                    }
                    Spacer(minLength: 0)
                }
                .transition(.blurFade)
            }
        }
    }
}

/// Your tasks, pinned to the right of Home, a chat and a task's flow, so any of them is one click away. Folds down to
/// a strip that keeps the count of what is waiting.
struct TaskRail: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let width: CGFloat = 360
    static let folded: CGFloat = 48

    private var openID: String? {
        if case .task(let id) = model.route { return id }
        return nil
    }

    private var toggle: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.26)) { model.railCollapsed.toggle() }
        } label: {
            Image(systemName: "sidebar.right")
                .font(.system(size: 13, weight: .medium))
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(QuietIconStyle())
        .help(model.railCollapsed ? "Show your tasks" : "Fold your tasks away")
        .accessibilityLabel(model.railCollapsed ? "Show your tasks" : "Fold your tasks away")
    }

    private var strip: some View {
        VStack(spacing: 12) {
            toggle
                .overlay(alignment: .topTrailing) {
                    if model.unreadTasks > 0 {
                        UnreadBadge(count: model.unreadTasks).offset(x: 6, y: -5)
                            .accessibilityLabel("\(model.unreadTasks) task\(model.unreadTasks == 1 ? " has" : "s have") something unread")
                    }
                }
            if !model.waiting.isEmpty {
                IDChip(text: "\(model.waiting.count)").help("\(model.headline)")
            }
            Circle().fill(P.success).frame(width: 6, height: 6).accessibilityLabel("Live")
        }
        .padding(.top, 12)
        .frame(width: Self.folded - 1)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var full: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        GroupLabel(title: "Waiting on you", count: model.waiting.count).padding(.bottom, -4)
                        toggle
                    }
                    .padding(.bottom, 4)
                    if model.loaded && model.tasks.isEmpty {
                        EmptyHome().padding(.top, 28).padding(.horizontal, 8)
                    } else {
                        if model.waiting.isEmpty {
                            Text("Nothing is waiting. New replies and mentions will land here.")
                                .font(.vBody).foregroundStyle(P.textSecondary).padding(8).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Rows(items: model.waiting) { TaskRow(task: $0, compact: true, current: $0.id == openID) }
                        GroupLabel(title: "Can wait", count: model.later.count).padding(.top, 14)
                        Rows(items: model.later) { TaskRow(task: $0, compact: true, current: $0.id == openID) }
                        // A done task is not listed here, unless it has news: the badge must lead somewhere.
                        let news = model.done.filter { $0.unreadCount > 0 }
                        if !news.isEmpty {
                            GroupLabel(title: "Done, with something new", count: news.count).padding(.top, 14)
                            Rows(items: news) { TaskRow(task: $0, compact: true, current: $0.id == openID) }
                        }
                        HStack(spacing: 8) {
                            Circle().fill(P.success).frame(width: 6, height: 6)
                            Text("Live on your tasks").fontWeight(.semibold)
                            Spacer()
                        }
                        .font(.vMeta).foregroundStyle(P.textSecondary).padding(.horizontal, 8).padding(.bottom, 4).padding(.top, 14)
                        Rows(items: model.stream) { StreamRow(event: $0) }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 12)
            }
            if !model.sessions.isEmpty {
                Rectangle().fill(P.border).frame(height: 1)
                SessionStrip().padding(.horizontal, 12).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        // A fixed width, so the rows do not reflow while the rail slides.
        .frame(width: Self.width - 1)
        .animation(.easeOut(duration: 0.3), value: model.tasks)
        .animation(.easeOut(duration: 0.4), value: model.stream)
    }

    var body: some View {
        HStack(spacing: 0) {
            Rectangle().fill(P.border).frame(width: 1)
            if model.railCollapsed {
                strip.transition(.opacity)
            } else {
                full.transition(.opacity)
            }
        }
        .frame(width: model.railCollapsed ? Self.folded : Self.width, alignment: .leading)
        .clipped()
    }
}

/// A bare icon that tints on hover and press.
private struct QuietIconStyle: ButtonStyle {
    @State private var hovering = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(hovering ? P.primary : P.textSecondary)
            .background(hovering || configuration.isPressed ? P.primaryLight : .clear, in: RoundedRectangle(cornerRadius: P.Radius.sm))
            .onHover { hovering = $0 }
    }
}

private struct EmptyHome: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack(spacing: 10) {
            Text("No tasks yet").font(.vHeading)
            Text("A task binds a Jira issue, merge requests, sessions and Slack. Create one, or load the sample set to look around.")
                .font(.vBody).foregroundStyle(P.textSecondary).multilineTextAlignment(.center).frame(maxWidth: 440)
            HStack(spacing: 8) {
                Button("New task") { model.route = .tasks }.buttonStyle(ActionButtonStyle(primary: true))
                Button("Load sample tasks") { Task { await model.loadSample() } }.buttonStyle(ActionButtonStyle())
            }
        }
    }
}

private struct StreamRow: View {
    @Environment(AppModel.self) private var model
    let event: FlowEvent
    var body: some View {
        HoverRow(height: 44) {
            if let id = event.taskId { Task { await model.open(id, showing: event.id) } }
        } content: {
            HStack(spacing: 10) {
                if let id = event.taskId {
                    TaskChip(id: id, key: model.key(of: id))
                        .overlay(alignment: .topTrailing) { if event.unread == true { UnreadDot().offset(x: 4, y: -4) } }
                        .frame(minWidth: model.keyColumn)
                }
                (Text(event.kind + ". ").fontWeight(.semibold) + Text(Markdown.preview(event.text))).font(.vBody).lineLimit(1)
                Spacer(minLength: 8)
                Text(Rel.ago(event.at)).font(.vMeta.weight(event.unread == true ? .semibold : .regular))
                    .foregroundStyle(event.unread == true ? P.primary : P.textSecondary)
            }
        }
        .transition(.asymmetric(insertion: .opacity.combined(with: .move(edge: .top)), removal: .opacity))
    }
}

private func sessionTint(_ state: String) -> Color {
    state == "waiting" ? P.caution : state == "working" ? P.primary : P.border
}

private struct SessionStrip: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        WrapLayout(spacing: 8) {
            Button("Sessions") { model.route = .sessions }.buttonStyle(QuietButtonStyle())
            ForEach(model.sessions.prefix(6)) { session in
                Button {
                    model.route = .sessions
                } label: {
                    HStack(spacing: 6) {
                        Circle().fill(sessionTint(session.state)).frame(width: 6, height: 6)
                        Text(session.title).font(.vMono)
                        Text(session.tool + (session.state == "waiting" ? " · needs input" : ""))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(session.state == "waiting" ? P.text : P.textSecondary)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(session.state == "waiting" ? P.cautionLight : P.bgSecondary, in: Capsule())
                    .overlay(Capsule().strokeBorder(P.border))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - Task flow

/// A text field drawn like the mockup's inputs rather than the system's.
private struct PlainField: View {
    let prompt: String
    @SwiftUI.Binding var text: String
    var onSubmit: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        TextField(prompt, text: $text)
            .textFieldStyle(.plain)
            .font(.vBody)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(P.bg, in: RoundedRectangle(cornerRadius: P.Radius.sm))
            .overlay(RoundedRectangle(cornerRadius: P.Radius.sm).strokeBorder(focused ? P.primary : P.border))
            .focused($focused)
            .onSubmit(onSubmit)
            .onAppear { focused = true }
    }
}

struct TaskView: View {
    @Environment(AppModel.self) private var model
    @State private var picker: Picking?
    /// The session binding whose prompt box is open.
    @State private var prompting: String? = Snapshotter.folder == nil ? nil : "review PAY-1312"

    enum Picking: Hashable { case session, slack, work, key }

    /// The reading column: wide enough for a sentence, with room to breathe on both sides.
    static let column: CGFloat = 800

    var body: some View {
        if let task = model.current {
            VStack(spacing: 0) {
                FollowingBottom(newest: task.flow?.last.map { Newest(id: $0.id, mine: $0.source == "you") }, showing: model.eventToShow(in: task), fromTop: task.asks?.isEmpty == false && model.eventToShow == nil, holding: picker != nil, shown: { model.eventToShow = nil }, resume: model.resume.flatMap { $0.task == task.id ? $0.place : nil }, moved: { model.scrollPlaces[task.id] = $0 }) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(spacing: 12) {
                                TaskChip(id: task.id, key: task.key).contextMenu { CopyKeyButton(key: task.key) }
                                Text(task.title).font(.system(size: 26, weight: .semibold))
                                Spacer()
                                Menu {
                                    ForEach(TaskState.allCases, id: \.self) { state in
                                        Button(state.label) { Task { await model.setState(task.id, state) } }
                                    }
                                } label: {
                                    Text(task.state.label).font(.vMeta).foregroundStyle(P.textSecondary)
                                }
                                .menuStyle(.button)
                                .buttonStyle(.plain)
                                .menuIndicator(.hidden)
                                .fixedSize()
                                TaskMoreMenu(task: task)
                            }
                            WrapLayout(spacing: 8) {
                                ForEach(task.bindings, id: \.self) { binding in
                                    // A connected session takes a prompt.
                                    let reachable = binding.kind == .session && model.connectedSession(named: binding.ref) != nil
                                    let reviewable = binding.kind == .gitlab && model.canReview(binding.ref)
                                    BindingChip(
                                        binding: binding,
                                        connected: model.toolsConnected,
                                        review: reviewable ? { Task { await model.openReview(task: task.id, ref: binding.ref) } } : nil,
                                        prompt: reachable ? { prompting = prompting == binding.ref ? nil : binding.ref } : nil
                                    )
                                }
                                Button("Bind a session") { picker = picker == .session ? nil : .session }.buttonStyle(QuietButtonStyle()).frame(height: BindingChip.height)
                                Button("Follow in Slack") { picker = picker == .slack ? nil : .slack }.buttonStyle(QuietButtonStyle()).frame(height: BindingChip.height)
                                Button("Bind an issue or merge request") { picker = picker == .work ? nil : .work }.buttonStyle(QuietButtonStyle()).frame(height: BindingChip.height)
                                Button(task.key == task.id ? "Add Jira key" : "Change Jira key") { picker = picker == .key ? nil : .key }.buttonStyle(QuietButtonStyle()).frame(height: BindingChip.height)
                            }
                            .padding(.top, 16)
                            if task.key != task.id && !model.toolsConnected.contains("jira") {
                                Text(KeyDraft.labelOnly(task.key)).font(.vMeta).foregroundStyle(P.textSecondary).padding(.top, 10)
                            }
                            if picker == .key {
                                KeyEditor(task: task) { picker = nil }.id(task.id).padding(.top, 12)
                            } else if let picker {
                                BindPicker(task: task, picking: picker) { self.picker = nil }.padding(.top, 12)
                            }
                            SuggestionList(task: task)
                            AskList(task: task)
                            PiecesSection(task: task.id)
                            if let ref = prompting, task.bindings.contains(where: { $0.kind == .session && $0.ref == ref }), let session = model.connectedSession(named: ref) {
                                PromptBox(session: session, taskId: task.id) { prompting = nil }.id(session.id).padding(.top, 12)
                            }
                            let flow = task.flow ?? []
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(flow) { event in
                                    FlowStep(task: task.id, event: event, last: event.id == flow.last?.id).modifier(EventMark(id: event.id, last: event.id == flow.last?.id)).id(event.id)
                                }
                            }
                            .padding(.top, 32)
                        }
                        .frame(maxWidth: TaskView.column, alignment: .leading)
                        .padding(.horizontal, 32)
                        .padding(.top, 36)
                        .padding(.bottom, 28)
                        .frame(maxWidth: .infinity)
                    }
                }
                // Each task opens at its own newest event, with no cross-fade from the last one.
                .id(task.id)
                .transition(.identity)
                VStack(spacing: 6) {
                    if let problem = model.taskProblem {
                        Text(problem).font(.vMeta).foregroundStyle(P.caution).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Composer(placeholder: "Ask about \(task.key), or tell Vision what to change", large: true) { text, images in
                        Task { await model.ask(about: task, text, images: images) }
                    }
                }
                .frame(maxWidth: TaskView.column)
                .padding(.horizontal, 32)
                .padding(.bottom, 22)
            }
            .animation(.easeOut(duration: 0.25), value: task.flow)
            .animation(.easeOut(duration: 0.2), value: picker)
        } else {
            ProgressView().controlSize(.small)
        }
    }
}

private struct FlowStep: View {
    @Environment(AppModel.self) private var model
    let task: String
    let event: FlowEvent
    let last: Bool
    @State private var hovering = false

    /// A GitLab comment, which says which thread it belongs to.
    private var thread: (discussion: String, place: String, detail: EventDetail)? {
        guard event.source == "gitlab", let detail = event.detail, let discussion = detail.discussion, let place = detail.place else { return nil }
        return (discussion, place, detail)
    }

    /// Written at length: an answer from Vision, a session's message, or anything with lines of its own. A GitLab
    /// comment here is one line and a button, so it stays a line.
    private var longForm: Bool {
        thread == nil && (event.text.contains("\n") || (event.source == "vision" && event.kind == "Answer") || (event.source == "session" && event.kind == "Message"))
    }

    /// The full path of the repository a GitLab event is from, or the name of a Jira issue's project.
    private var project: String? { event.source == "gitlab" || event.source == "jira" ? event.detail?.project : nil }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(spacing: 8) {
                Glyph(kind: event.source, size: 18).padding(.top, 1)
                if !last { Rectangle().fill(P.border).frame(width: 1).frame(maxHeight: .infinity) }
            }
            .frame(width: 18)
            content.padding(.bottom, last ? 0 : 26)
        }
        .fixedSize(horizontal: false, vertical: true)
        .transition(.opacity.combined(with: .offset(y: 6)))
    }

    @ViewBuilder private var content: some View {
        if let thread, let ref = thread.detail.ref, model.canReview(ref) {
            // The whole comment is the button; its text can be selected on the screen it opens.
            Button {
                Task { await model.openReview(task: task, ref: ref, discussion: thread.discussion) }
            } label: {
                words
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(hovering ? P.primaryLight : .clear, in: RoundedRectangle(cornerRadius: P.Radius.md).inset(by: -8))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help(project.map { "Open this thread in \($0)" } ?? "Open this thread")
        } else {
            words.textSelection(.enabled)
        }
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text([event.who, thread == nil ? nil : event.kind, Rel.ago(event.at)].compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 12, weight: .medium)).foregroundStyle(P.textSecondary)
            if let answers = thread?.detail.answers {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 1).fill(P.border).frame(width: 2)
                    Text("\(Text(answers.who).fontWeight(.semibold)): \(Markdown.preview(answers.excerpt))")
                        .font(.vMeta).foregroundStyle(P.textSecondary).lineLimit(2)
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("In reply to \(answers.who): \(Markdown.preview(answers.excerpt))")
            }
            if longForm {
                MarkdownText(source: event.text, size: 15, lineSpacing: 5)
            } else {
                Text(Rich.text(Markdown.preview(event.text), size: 15)).font(.system(size: 15)).lineSpacing(5)
            }
            if let images = model.taskImages[event.id] { SentImages(images: images) }
            if let thread { Text(thread.place).font(.vMono).foregroundStyle(P.textSecondary).lineLimit(1).truncationMode(.head) }
            if let project {
                // The project's own name in the line; a GitLab group path on hover. A Jira project's name is shown whole.
                let name = event.source == "gitlab" ? (project.split(separator: "/").last.map(String.init) ?? project) : project
                let rest = event.note.map { AttributedString(" · ") + Rich.text($0, size: 12) } ?? AttributedString()
                Text("\(Text(name).fontWeight(.semibold))\(Text(rest))").font(.vMeta).foregroundStyle(P.textSecondary).help(project)
            } else if let note = event.note {
                Text(Rich.text(note, size: 12)).font(.vMeta).foregroundStyle(P.textSecondary)
            }
        }
    }
}

/// The inline box that binds something to the task: a session, a Slack thread or channel, or an issue or merge request.
private struct BindPicker: View {
    @Environment(AppModel.self) private var model
    let task: VTask
    let picking: TaskView.Picking
    var done: () -> Void
    @State private var text = ""

    private var free: [AgentSession] {
        model.sessions.filter { session in !task.bindings.contains { $0.kind == .session && $0.ref == session.title } }
    }

    private func bind(_ kind: BindingKind, _ ref: String, _ label: String) {
        let value = ref.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else { return }
        Task { await model.bind(task.id, kind: kind, ref: value, label: label) }
        done()
    }

    private func typed(_ kind: BindingKind, _ label: String) {
        let value = text
        Task { await model.bindTyped(task.id, kind: kind, text: value, label: label) }
        done()
    }

    private func submit() {
        switch picking {
        case .session: bind(.session, text, "pi")
        case .slack:
            // A message's link follows its thread; a name follows the channel.
            typed(.slack, text.contains("/archives/") ? "thread, always" : "channel, when related")
        // The key has its own editor (JiraKey.swift).
        case .key: break
        case .work:
            // An issue's link has /browse/ or selectedIssue, whatever else is in it.
            let issueLink = text.contains("/browse/") || text.contains("selectedIssue=")
            let mergeRequest = !issueLink && (text.contains("merge_requests") || text.contains("!"))
            typed(mergeRequest ? .gitlab : .jira, "")
        }
    }

    var body: some View {
        WrapLayout(spacing: 8) {
            switch picking {
            case .session:
                Text(free.isEmpty ? "No open session to pick. Name one:" : "Bind which session?").font(.vMeta).foregroundStyle(P.textSecondary).frame(height: 30)
                ForEach(free.prefix(5)) { session in
                    Button("\(session.title) · \(session.tool)") { bind(.session, session.title, session.tool) }.buttonStyle(ActionButtonStyle())
                }
                PlainField(prompt: "Session name, like review PAY-1312", text: $text, onSubmit: submit).frame(width: 260)
            case .slack:
                PlainField(prompt: "Paste a message's link for its thread, or #channel", text: $text, onSubmit: submit).frame(width: 340)
            case .key:
                EmptyView()
            case .work:
                PlainField(prompt: "PAY-1312, or an issue or merge request link", text: $text, onSubmit: submit).frame(width: 320)
            }
            Button(picking == .slack ? "Follow" : "Bind", action: submit).buttonStyle(ActionButtonStyle(primary: true))
            Button("Cancel", action: done).buttonStyle(QuietButtonStyle())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(P.bgSecondary, in: RoundedRectangle(cornerRadius: P.Radius.base))
        .overlay(RoundedRectangle(cornerRadius: P.Radius.base).strokeBorder(P.border))
    }
}

// MARK: - Tasks

struct TasksView: View {
    @Environment(AppModel.self) private var model
    @State private var adding = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.openCount == 1 ? "One task is open." : "\(Rich.count(model.openCount)) tasks are open.").font(.vHeading)
                        Text("Each task keeps its Jira issue, merge requests, sessions and Slack in one place.")
                            .font(.vMeta).foregroundStyle(P.textSecondary)
                    }
                    Spacer()
                    Button("New task") { adding.toggle() }.buttonStyle(ActionButtonStyle())
                }
                .padding(.horizontal, 8)
                if adding {
                    NewTaskForm { adding = false }
                }
                ForEach([TaskState.waiting, .later, .done], id: \.self) { state in
                    let tasks = model.tasks.filter { $0.state == state }
                    VStack(spacing: 0) {
                        GroupLabel(title: state == .done ? "Done" : state.label, count: tasks.count)
                        if tasks.isEmpty {
                            Text("None.").font(.vBody).foregroundStyle(P.textSecondary).padding(8).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Rows(items: tasks) { TaskRow(task: $0, spelled: true) }
                    }
                }
            }
            .frame(maxWidth: 940, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.vertical, 22)
            .frame(maxWidth: .infinity)
        }
        .animation(.easeOut(duration: 0.2), value: adding)
    }
}

// MARK: - Sessions

struct SessionsView: View {
    @Environment(AppModel.self) private var model

    private var headline: String {
        let count = model.sessions.count
        guard count > 0 else { return "No sessions in the last week." }
        let needing = model.sessions.filter { $0.state == "waiting" }.count
        let open = "\(Rich.count(count)) session\(count == 1 ? " is" : "s are") open."
        return needing == 0 ? open : "\(open) \(Rich.count(needing)) need\(needing == 1 ? "s" : "") your input."
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(headline).font(.vHeading)
                    Text("From your terminal. A session binds to its task by name: an issue id, review plus an issue id, or qa plus an issue id.")
                        .font(.vMeta).foregroundStyle(P.textSecondary)
                    if model.piLink?.installed == false {
                        Text("To send pi sessions a prompt from here, install Vision's extension in Settings → Tools → pi sessions.")
                            .font(.vMeta).foregroundStyle(P.textSecondary)
                    }
                }
                .padding(.horizontal, 12)
                ForEach([("Task", "task"), ("Review", "review"), ("QA", "qa"), ("Not named for a task", "")], id: \.1) { label, role in
                    let sessions = model.sessions.filter { ($0.role ?? "") == role }
                    if !sessions.isEmpty {
                        VStack(spacing: 0) {
                            GroupLabel(title: label).padding(.leading, 4)
                            ForEach(sessions) { SessionRow(session: $0) }
                        }
                    }
                }
            }
            .frame(maxWidth: 760, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.vertical, 22)
            .frame(maxWidth: .infinity)
        }
    }
}

private struct SessionRow: View {
    @Environment(AppModel.self) private var model
    let session: AgentSession
    @State private var prompting = false

    var body: some View {
        let needs = session.state == "waiting"
        let connected = model.canSend(to: session)
        let said = model.piLink?.messages.first { $0.sessionId == session.id }
        VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 12) {
            Circle().fill(sessionTint(session.state)).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    if let id = session.taskId { TaskChip(id: id, key: model.key(of: id)) }
                    Text(session.title).font(.system(size: 13, weight: .semibold, design: .monospaced))
                    Text(session.tool).font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 6).background(P.bgSecondary, in: Capsule()).overlay(Capsule().strokeBorder(P.border))
                    Text("\(session.stateLabel) · \(Rel.ago(session.lastActivityAt))")
                        .font(.system(size: 12, weight: needs ? .semibold : .regular))
                        .foregroundStyle(needs ? P.text : P.textSecondary)
                    if session.tool == "pi" { PiReach(connected: connected) }
                }
                Text(session.cwd).font(.vBody).foregroundStyle(P.textSecondary).lineLimit(1).truncationMode(.head)
                if let said {
                    Text("Said \(Rel.ago(said.at)): \(Markdown.preview(said.text))").font(.vBody).lineLimit(2).textSelection(.enabled)
                }
            }
            Spacer()
            if connected {
                Button("Prompt") { prompting.toggle() }.buttonStyle(QuietButtonStyle())
            }
            if let id = session.taskId {
                Button("Open \(model.key(of: id))") { Task { await model.open(id) } }.buttonStyle(QuietButtonStyle())
            }
        }
        if prompting && connected {
            PromptBox(session: session) { prompting = false }.padding(.leading, 20)
        }
        }
        .onAppear { prompting = Snapshotter.folder != nil && session.name == "PAY-1287" }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.vertical, 10)
        .background(needs ? P.cautionLight : .clear, in: RoundedRectangle(cornerRadius: P.Radius.md))
    }
}

// MARK: - Watching

struct WatchingView: View {
    @Environment(AppModel.self) private var model

    private var summary: String {
        let live = model.sources.filter(\.on).count
        return "\(Rich.count(live)) source\(live == 1 ? " is" : "s are") live. Each one comes from an extension; more arrive as extensions are added."
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Here is what I keep an eye on.").font(.vHeading)
                    Text(summary).font(.vMeta).foregroundStyle(P.textSecondary)
                }
                Rows(items: model.sources) { source in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(source.label).font(.system(size: 14, weight: .medium))
                            Text(source.detail).font(.vMeta).foregroundStyle(P.textSecondary).textSelection(.enabled)
                        }
                        Spacer()
                        HStack(spacing: 6) {
                            Circle().fill(source.on ? P.success : P.border).frame(width: 6, height: 6)
                            Text(source.on ? "On" : "Off").font(.system(size: 12, weight: .semibold))
                        }
                    }
                    .padding(.vertical, 12)
                }
            }
            .frame(maxWidth: 560, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.vertical, 36)
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Chat

/// The conversation above the message box.
private struct ChatLog: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        FollowingBottom(newest: model.chat.last.map { Newest(id: $0.id, mine: $0.role == .user) }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(model.chat) { message in
                        ChatBubble(message: message).id(message.id)
                    }
                }
                .frame(maxWidth: HomeView.column, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity)
            }
        }
    }
}

private struct ChatBubble: View {
    let message: ChatMessage
    var body: some View {
        switch message.role {
        case .user:
            VStack(alignment: .trailing, spacing: 6) {
                if !message.images.isEmpty { SentImages(images: message.images) }
                if !message.text.isEmpty {
                    MarkdownText(source: message.text, size: 15, hugs: true)
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(P.primaryLight, in: RoundedRectangle(cornerRadius: 14))
                }
            }
                .frame(maxWidth: .infinity, alignment: .trailing)
                // Up out of the message box it was typed in.
                .transition(.asymmetric(insertion: .offset(y: 28).combined(with: .opacity), removal: .opacity))
        case .assistant:
            VStack(alignment: .leading, spacing: 10) {
                if !message.tools.isEmpty { ToolCallList(calls: message.tools) }
                if message.pending {
                    // Gone quickly, so the answer does not rise through it. A call that waits for you is not thinking.
                    if !message.tools.contains(where: { $0.status == "waiting" }) {
                        ThinkingPlaceholder().transition(.asymmetric(insertion: .blurRise, removal: .opacity.animation(.easeOut(duration: 0.12))))
                    }
                } else {
                    MarkdownText(source: message.text, size: 15, lineSpacing: 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .transition(.blurRise.animation(.easeOut(duration: 0.45).delay(0.12)))
                }
            }
        case .problem:
            VStack(alignment: .leading, spacing: 10) {
                if !message.tools.isEmpty { ToolCallList(calls: message.tools) }
                Text(message.text).font(.vBody).foregroundStyle(P.caution).textSelection(.enabled)
            }
            .transition(.blurRise.animation(.easeOut(duration: 0.45).delay(0.12)))
        }
    }
}

/// Holds the answer's place while the model works: a label and three lines with a slow shimmer passing over them.
private struct ThinkingPlaceholder: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sweep = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Thinking").font(.system(size: 12, weight: .semibold)).foregroundStyle(P.textSecondary)
            ForEach([520, 440, 260], id: \.self) { width in
                RoundedRectangle(cornerRadius: 5).fill(P.bgSecondary).frame(width: CGFloat(width), height: 10)
            }
        }
        .overlay {
            if !reduceMotion {
                GeometryReader { box in
                    LinearGradient(colors: [.clear, P.bg.opacity(0.85), .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 160)
                        .offset(x: sweep ? box.size.width : -160)
                        .animation(.linear(duration: 1.5).repeatForever(autoreverses: false), value: sweep)
                }
                .allowsHitTesting(false)
            }
        }
        .clipped()
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { sweep = true }
        .accessibilityElement()
        .accessibilityLabel("Thinking")
    }
}
