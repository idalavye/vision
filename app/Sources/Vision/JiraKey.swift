import AppKit
import Observation
import SwiftUI

// A task's key: its Jira issue's, or its id when it has none. The core works it out (`VTask.key`); the app only shows
// it, and offers one field for giving it. Nothing here writes to Jira.

extension AppModel {
    /// What a task is called on screen, where only its id is at hand.
    func key(of id: String) -> String {
        tasks.first { $0.id == id }?.key ?? (current?.id == id ? current?.key : nil) ?? id
    }

    /// Room for the chips in a list, wide enough that titles still line up once some tasks go by an issue key.
    var keyColumn: CGFloat { tasks.contains { $0.key != $0.id } ? 68 : 38 }

    /// Gives a task its key, changes it, or with an empty string removes it. Returns why it could not, or nil.
    func setKey(_ id: String, _ text: String) async -> String? {
        guard let core else { return problem ?? "Vision's core is not running." }
        do {
            let _: VTask = try await core.call("tasks.setKey", ["id": .string(id), "jiraKey": .string(text)])
            await refresh()
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}

/// A task's chip. The id stays one hover away.
struct TaskChip: View {
    let id: String
    let key: String

    var body: some View {
        IDChip(text: key)
            .help(key == id ? "Task \(id)" : "\(key) · task \(id)")
            .accessibilityLabel(key == id ? "Task \(id)" : "\(key), task \(id)")
    }
}

/// For a menu: puts the task's key on the clipboard.
struct CopyKeyButton: View {
    let key: String

    var body: some View {
        Button("Copy \(key)") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(key, forType: .string)
        }
    }
}

/// What the "Jira key" field holds and what the core makes of it, apart from the view so that a render or a check can
/// drive it.
@MainActor
@Observable
final class KeyDraft {
    /// The core's reading of the text: the issue, and the other tasks that already go by its key.
    struct Read: Decodable, Equatable, Sendable {
        struct Other: Decodable, Equatable, Sendable {
            var id: String
            var title: String
        }

        var ref: String
        var label: String
        var title: String
        var shared: [Other]
    }

    enum State: Equatable {
        case empty, looking
        case read(Read)
        /// Not a key or a link, or not an issue Jira has: the sentence says which.
        case refused(String)
    }

    typealias Reader = @MainActor (_ text: String, _ task: String?) async throws -> Read

    var text = "" {
        didSet { if typed != oldValue.trimmingCharacters(in: .whitespacesAndNewlines) { look() } }
    }
    private(set) var state = State.empty

    /// The task being re-keyed, which does not count as another with the same key.
    @ObservationIgnored let task: String?
    @ObservationIgnored private let reader: Reader
    @ObservationIgnored private var pending: Task<Void, Never>?

    init(task: String? = nil, text: String = "", reader: @escaping Reader = KeyDraft.askCore) {
        self.task = task
        self.reader = reader
        self.text = text
        // `didSet` does not run for what an initializer assigns.
        if !typed.isEmpty { look() }
    }

    var typed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var isRefused: Bool {
        if case .refused = state { return true }
        return false
    }

    /// Waits for a reading still on its way, then says whether what is typed can be used: nothing, or a key.
    func settled() async -> Bool {
        let asked = typed
        await pending?.value
        return typed == asked && state != .looking && !isRefused
    }

    /// The core would not have it after all.
    func refuse(_ why: String) { state = .refused(why) }

    func abandon() { pending?.cancel() }

    private func look() {
        pending?.cancel()
        let asked = typed
        guard !asked.isEmpty else {
            state = .empty
            return
        }
        state = .looking
        pending = Task { [reader, task] in
            // A key typed by hand passes through shorter keys on the way; wait for the typing to pause.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            do {
                let read = try await reader(asked, task)
                if !Task.isCancelled { state = .read(read) }
            } catch {
                if !Task.isCancelled { state = .refused(error.localizedDescription) }
            }
        }
    }

    static func askCore(_ text: String, _ task: String?) async throws -> Read {
        guard let core = AppModel.shared.core else { throw CoreError(message: "Vision's core is not running.") }
        var params: [String: JSON] = ["jiraKey": .string(text)]
        if let task { params["id"] = .string(task) }
        return try await core.call("tasks.readKey", params)
    }

    /// The quiet lines under the field, once the text has been read.
    static func notes(for read: Read, jiraConnected: Bool) -> [String] {
        var lines = [jiraConnected
            ? [read.ref, read.label, read.title].filter { !$0.isEmpty }.joined(separator: " · ")
            : labelOnly(read.ref)]
        if !read.shared.isEmpty {
            let others = read.shared.map { "\($0.id) “\($0.title)”" }
            let named = others.count == 1 ? others[0] : others.dropLast().joined(separator: ", ") + " and " + (others.last ?? "")
            lines.append("\(named) also \(others.count == 1 ? "has" : "have") this key.")
        }
        return lines
    }

    static func labelOnly(_ key: String) -> String { "Jira is not connected, so \(key) is only a label." }
}

/// The field itself, with what the core made of the text under it.
struct KeyField: View {
    @Environment(AppModel.self) private var model
    let draft: KeyDraft
    var prompt = "Jira key (optional)"
    var autofocus = false
    var onSubmit: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var draft = draft
        VStack(alignment: .leading, spacing: 4) {
            TextField(prompt, text: $draft.text)
                .textFieldStyle(.plain)
                .font(.vBody)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(P.bg, in: RoundedRectangle(cornerRadius: P.Radius.sm))
                .overlay(RoundedRectangle(cornerRadius: P.Radius.sm).strokeBorder(draft.isRefused ? P.caution : focused ? P.primary : P.border))
                .focused($focused)
                .onSubmit(onSubmit)
                .onAppear { if autofocus { focused = true } }
                .accessibilityLabel("Jira key or issue link, optional")
            switch draft.state {
            case .empty:
                EmptyView()
            case .looking:
                note("Looking it up…")
            case .read(let read):
                ForEach(KeyDraft.notes(for: read, jiraConnected: model.toolsConnected.contains("jira")), id: \.self) { note($0) }
            case .refused(let why):
                note(why, tint: P.caution)
            }
        }
        // The lines appear while focus stays in the field, so VoiceOver has to be told.
        .onChange(of: draft.state) { _, state in
            switch state {
            case .read(let read):
                AccessibilityNotification.Announcement(KeyDraft.notes(for: read, jiraConnected: model.toolsConnected.contains("jira")).joined(separator: " ")).post()
            case .refused(let why): AccessibilityNotification.Announcement(why).post()
            case .empty, .looking: break
            }
        }
    }

    private func note(_ words: String, tint: Color = P.textSecondary) -> some View {
        Text(words).font(.vMeta).foregroundStyle(tint).fixedSize(horizontal: false, vertical: true)
    }
}

/// Sets, changes or removes the key of a task that exists, under its bindings.
struct KeyEditor: View {
    @Environment(AppModel.self) private var model
    let task: VTask
    var done: () -> Void
    @State private var draft: KeyDraft
    @State private var saving = false

    /// `draft` is for the pictures; the page starts from the key the task has.
    init(task: VTask, draft: KeyDraft? = nil, done: @escaping () -> Void) {
        self.task = task
        self.done = done
        _draft = State(initialValue: draft ?? KeyDraft(task: task.id, text: task.key == task.id ? "" : task.key))
    }

    private var keyed: Bool { task.key != task.id }

    private func save() {
        guard !saving, !draft.typed.isEmpty else { return }
        saving = true
        Task {
            defer { saving = false }
            guard await draft.settled() else { return }
            if let why = await model.setKey(task.id, draft.typed) { draft.refuse(why) } else { done() }
        }
    }

    private func remove() {
        Task {
            if let why = await model.setKey(task.id, "") { draft.refuse(why) } else { done() }
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            KeyField(draft: draft, prompt: "SAS-5555, or the issue's link", autofocus: true, onSubmit: save)
                .frame(maxWidth: 360)
            Button("Save", action: save)
                .buttonStyle(ActionButtonStyle(primary: true))
                .disabled(draft.typed.isEmpty || saving)
                .opacity(draft.typed.isEmpty ? 0.5 : 1)
            if keyed {
                Button("Remove key", action: remove).buttonStyle(ActionButtonStyle())
            }
            Button("Cancel", action: done).buttonStyle(QuietButtonStyle())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(P.bgSecondary, in: RoundedRectangle(cornerRadius: P.Radius.base))
        .overlay(RoundedRectangle(cornerRadius: P.Radius.base).strokeBorder(P.border))
        .onExitCommand(perform: done)
    }
}

/// The Tasks screen's form: a title, and a Jira key when the work has one.
struct NewTaskForm: View {
    @Environment(AppModel.self) private var model
    var cancel: () -> Void
    @State private var title: String
    @State private var key: KeyDraft
    @State private var creating = false
    @FocusState private var focused: Bool

    /// `title` and `key` are for the pictures; the screen starts it empty.
    init(title: String = "", key: KeyDraft? = nil, cancel: @escaping () -> Void) {
        self.cancel = cancel
        _title = State(initialValue: title)
        _key = State(initialValue: key ?? KeyDraft())
    }

    private func create() {
        let value = title.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty, !creating else { return }
        creating = true
        Task {
            defer { creating = false }
            // Text in the key field that is not a key keeps the form open, with why under it.
            guard await key.settled() else { return }
            if let why = await model.createTask(value, jiraKey: key.typed) { key.refuse(why) } else { cancel() }
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            TextField("What is the work?", text: $title)
                .textFieldStyle(.plain)
                .font(.vBody)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(P.bg, in: RoundedRectangle(cornerRadius: P.Radius.sm))
                .overlay(RoundedRectangle(cornerRadius: P.Radius.sm).strokeBorder(focused ? P.primary : P.border))
                .focused($focused)
                .onSubmit(create)
                .onAppear { focused = true }
                .holdsUnsent(!title.trimmingCharacters(in: .whitespaces).isEmpty)
            KeyField(draft: key, onSubmit: create).frame(width: 260)
            Button("Create", action: create).buttonStyle(ActionButtonStyle(primary: true))
            Button("Cancel", action: cancel).buttonStyle(QuietButtonStyle())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(P.bgSecondary, in: RoundedRectangle(cornerRadius: P.Radius.base))
        .overlay(RoundedRectangle(cornerRadius: P.Radius.base).strokeBorder(P.border))
    }
}
