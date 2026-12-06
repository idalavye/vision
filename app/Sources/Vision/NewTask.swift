import Observation
import SwiftUI

/// The "+" in the title bar and File ▸ New Task open the same popover: one field for a title, or for a link or key
/// that a connected tool can name.
@MainActor
@Observable
final class NewTask {
    static let shared = NewTask()

    private(set) var draft = NewTaskDraft()
    /// Every opening starts empty, and closing gives up on whatever was still being looked up.
    var isOpen = false {
        didSet {
            if isOpen, !oldValue { draft = NewTaskDraft() }
            if !isOpen { draft.abandon() }
        }
    }

    /// From the menu, which also works with the window closed. A window just brought back has to be on screen
    /// before a popover can hang from it.
    func start() {
        let shown = MainWindow.onScreen
        MainWindow.show()
        guard !shown else {
            isOpen = true
            return
        }
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            isOpen = true
        }
    }
}

/// What the popover holds, apart from the view so that a render or a check can drive it.
@MainActor
@Observable
final class NewTaskDraft {
    /// What a tool made of the pasted text.
    struct Found: Equatable, Sendable {
        var kind: BindingKind
        var ref: String
        var label: String
        var title: String
    }

    enum Lookup: Equatable {
        /// Ordinary words: nothing to look up.
        case none
        case looking
        case found(Found)
        /// It looked like a link or key, but the task will be a plain one; the sentence says why.
        case plain(String)
    }

    struct Plan: Equatable {
        var title: String
        var binding: Found?
        /// What the "Jira key" field holds. Empty for none.
        var jiraKey = ""
    }

    typealias Resolve = @MainActor (BindingKind, String) async throws -> Found

    var text = "" {
        didSet { if typed != oldValue.trimmingCharacters(in: .whitespacesAndNewlines) { look() } }
    }
    private(set) var lookup = Lookup.none
    /// The "Jira key" field.
    let key: KeyDraft

    @ObservationIgnored private let resolve: Resolve
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var abandoned = false
    @ObservationIgnored private var planning = false

    init(resolve: @escaping Resolve = NewTaskDraft.askCore, key: KeyDraft? = nil) {
        self.resolve = resolve
        self.key = key ?? KeyDraft()
    }

    var typed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    func abandon() {
        abandoned = true
        pending?.cancel()
        key.abandon()
    }

    /// What Return makes. It waits for a lookup still on its way, so a quick paste and Return still binds. Nil when
    /// nothing is typed, when the "Jira key" field holds something that is not one, or when the popover closed or the
    /// text changed during the wait.
    func plan() async -> Plan? {
        let asked = typed
        guard !asked.isEmpty, !planning, !abandoned else { return nil }
        planning = true
        defer { planning = false }
        await pending?.value
        guard await key.settled(), !abandoned, typed == asked else { return nil }
        if case .found(let found) = lookup { return Plan(title: found.title, binding: found, jiraKey: key.typed) }
        return Plan(title: asked, jiraKey: key.typed)
    }

    private func look() {
        pending?.cancel()
        let asked = typed
        guard let kind = Self.kind(of: asked) else {
            lookup = .none
            return
        }
        guard AppModel.shared.toolsConnected.contains(kind.rawValue) else {
            let name = Tool.all.first { $0.id == kind.rawValue }?.name ?? kind.rawValue
            lookup = .plain("\(name) is not connected, so this will be a plain task.")
            return
        }
        lookup = .looking
        pending = Task { [resolve] in
            // A key typed by hand passes through shorter keys on the way; wait for the typing to pause.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            do {
                let found = try await resolve(kind, asked)
                if !Task.isCancelled { lookup = .found(found) }
            } catch {
                if !Task.isCancelled { lookup = .plain("\(error.localizedDescription) This will be a plain task.") }
            }
        }
    }

    /// Which tool could name this. Only a lone link or key counts, so a title that merely mentions one stays a title.
    /// The shapes are the ones each extension's resolver accepts.
    static func kind(of text: String) -> BindingKind? {
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        let key = /[A-Za-z][A-Za-z0-9_]*-[0-9]+/
        if text.wholeMatch(of: key) != nil { return .jira }
        if text.wholeMatch(of: /[A-Za-z0-9_.\-]+(\/[A-Za-z0-9_.\-]+)+![0-9]+/) != nil { return .gitlab }
        guard let link = URLComponents(string: text), link.scheme == "https" || link.scheme == "http" else { return nil }
        if link.path.firstMatch(of: /\/archives\/[A-Z0-9]+\/p[0-9]{16}/) != nil { return .slack }
        if link.path.firstMatch(of: /\/-\/merge_requests\/[0-9]+/) != nil { return .gitlab }
        let selected = link.queryItems?.first { $0.name == "selectedIssue" }?.value
        let issue = link.path.firstMatch(of: /\/(browse|issues)\/([^\/]+)\/?$/).map { String($0.2) } ?? selected
        return issue?.wholeMatch(of: key) != nil ? .jira : nil
    }

    /// The same resolvers a task's bind box uses. They only read.
    static func askCore(_ kind: BindingKind, _ text: String) async throws -> Found {
        struct Resolved: Decodable, Sendable {
            let ref: String
            let label: String
            let title: String?
        }
        guard let core = AppModel.shared.core else { throw CoreError(message: "Vision's core is not running.") }
        let resolved: Resolved = try await core.call("\(kind.rawValue).resolve", ["text": .string(text)])
        // A Slack thread has no title of its own; its label starts with the channel, "#name thread, always".
        let fallback = kind == .slack ? "Thread in \(resolved.label.components(separatedBy: " thread").first ?? resolved.label)" : resolved.ref
        let title = resolved.title.flatMap { $0.isEmpty ? nil : $0 } ?? fallback
        return Found(kind: kind, ref: resolved.ref, label: resolved.label, title: title)
    }
}

/// The title bar's "+". It takes the bar's own button style from where it is placed.
struct NewTaskButton: View {
    @State private var newTask = NewTask.shared

    var body: some View {
        Button {
            newTask.isOpen.toggle()
        } label: {
            Image(systemName: "plus").font(.system(size: 13, weight: .semibold))
        }
        .accessibilityLabel("New task")
        .help("New task")
        .popover(isPresented: $newTask.isOpen, arrowEdge: .bottom) {
            NewTaskPopover(draft: newTask.draft) { newTask.isOpen = false }
                .presentationBackground(P.bg)
        }
    }
}

struct NewTaskPopover: View {
    let draft: NewTaskDraft
    var close: () -> Void
    @FocusState private var focused: Bool

    private func submit() {
        Task {
            guard let plan = await draft.plan() else { return }
            close()
            await AppModel.shared.createTask(plan.title, binding: plan.binding, jiraKey: plan.jiraKey)
        }
    }

    var body: some View {
        @Bindable var draft = draft
        VStack(alignment: .leading, spacing: 8) {
            Text("New task").font(.vRowTitle).accessibilityAddTraits(.isHeader)
            TextField("Title, or paste a link or issue key", text: $draft.text)
                .textFieldStyle(.plain)
                .font(.vBody)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(P.bg, in: RoundedRectangle(cornerRadius: P.Radius.sm))
                .overlay(RoundedRectangle(cornerRadius: P.Radius.sm).strokeBorder(focused ? P.primary : P.border))
                .focused($focused)
                .onSubmit(submit)
                .accessibilityLabel("Task title, link or issue key")
                .holdsUnsent(!draft.typed.isEmpty)
            switch draft.lookup {
            case .none:
                EmptyView()
            case .looking:
                Text("Looking it up…").font(.vMeta).foregroundStyle(P.textSecondary)
            case .found(let found):
                FoundCard(found: found)
            case .plain(let why):
                Text(why).font(.vMeta).foregroundStyle(P.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            KeyField(draft: draft.key, onSubmit: submit)
            HStack {
                Text("Return to create · Esc to close").font(.system(size: 11)).foregroundStyle(P.textSecondary)
                Spacer()
                Button("Create", action: submit)
                    .buttonStyle(ActionButtonStyle(primary: true))
                    .disabled(draft.typed.isEmpty)
                    .opacity(draft.typed.isEmpty ? 0.5 : 1)
            }
        }
        .padding(14)
        .frame(width: 340)
        .environment(AppModel.shared)
        .background(P.bg)
        .foregroundStyle(P.text)
        .onAppear { focused = true }
        .onExitCommand(perform: close)
        // The card appears while focus stays in the field, so VoiceOver has to be told.
        .onChange(of: draft.lookup) { _, lookup in
            switch lookup {
            case .found(let found): AccessibilityNotification.Announcement("Will bind \(found.ref), \(found.title)").post()
            case .plain(let why): AccessibilityNotification.Announcement(why).post()
            case .none, .looking: break
            }
        }
    }
}

/// What Return is about to bind, and the title the task will take.
private struct FoundCard: View {
    let found: NewTaskDraft.Found

    /// A Slack ref is a channel id and a timestamp, so its label speaks for it.
    private var detail: String {
        found.kind == .slack ? found.label : [found.ref, found.label].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Creates this task and binds it").font(.system(size: 11)).foregroundStyle(P.textSecondary)
            HStack(alignment: .top, spacing: 8) {
                Glyph(kind: found.kind.rawValue, size: 14).foregroundStyle(P.primary).padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(found.title).font(.vRowTitle).lineLimit(2)
                    Text(detail).font(.vMeta).foregroundStyle(P.textSecondary).lineLimit(1).truncationMode(.middle)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(P.bgSecondary, in: RoundedRectangle(cornerRadius: P.Radius.md))
        .overlay(RoundedRectangle(cornerRadius: P.Radius.md).strokeBorder(P.border))
        .accessibilityElement(children: .combine)
    }
}

/// File ▸ New Task takes the place of New Window, which held Cmd+N. Vision has one window, and the Dock, the notch and
/// a notification still bring it back.
struct NewTaskCommands: Commands {
    var body: some Commands {
        CommandGroup(replacing: .newItem) { NewTaskMenuItem() }
    }
}

private struct NewTaskMenuItem: View {
    var body: some View {
        // During the first run the title bar has no "+" to hang the popover from.
        Button("New Task") { NewTask.shared.start() }
            .keyboardShortcut("n")
            .disabled(!AppModel.shared.onboarded)
    }
}
