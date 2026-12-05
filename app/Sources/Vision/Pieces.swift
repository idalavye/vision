import AppKit
import SwiftUI

// A task split into pieces, each run by its own session in its own git worktree. The core's `delegation` extension does
// the work and says what can be pressed; this only shows it. Every start, merge and removal is one press here.

struct TaskPieces: Codable, Hashable, Sendable {
    struct Repo: Codable, Hashable, Sendable {
        var path: String
        var base: String
        var test: String
    }

    var repo: Repo?
    var pieces: [Piece]
}

struct Piece: Codable, Identifiable, Hashable, Sendable {
    struct Test: Codable, Hashable, Sendable {
        var command: String
        /// "running", "passed", "failed" or "stopped".
        var state: String
        var output: String
    }

    var id: String
    var number: Int
    var title: String
    var brief: String
    var state: String
    var base: String?
    var branch: String?
    var worktree: String?
    var session: String?
    var ahead: Int?
    var clean: Bool?
    var said: String
    var conflicts: [String]
    var test: Test?
    /// What takes the session over in a terminal.
    var command: String?
    /// One sentence, when something waits for you or needs saying.
    var note: String?
    var actions: [String]

    func can(_ action: String) -> Bool { actions.contains(action) }

    /// Branch, commits and cleanliness on one line.
    var gitLine: String {
        var parts = [branch].compactMap { $0 }
        if let ahead { parts.append("\(ahead) commit\(ahead == 1 ? "" : "s") ahead of \(base ?? "base")") }
        if let clean { parts.append(clean ? "clean" : "uncommitted changes") }
        return parts.joined(separator: " · ")
    }
}

extension AppModel {
    func loadPieces() async {
        guard let core, case .task(let id) = route, !deletedTasks.contains(id) else { return }
        // A core without the extension simply has no pieces to show.
        if let data: TaskPieces = try? await core.call("delegation.get", ["taskId": .string(id)]) { pieces[id] = data }
    }

    /// One press, one call. Returns why it was refused, or nil.
    func pressPiece(_ method: String, task: String, _ params: [String: JSON]) async -> String? {
        guard let core else { return "Vision's core is not running." }
        do {
            pieces[task] = try await core.call("delegation.\(method)", params)
            await refresh()
            return nil
        } catch {
            await refresh()
            return error.localizedDescription
        }
    }
}

/// The question asked before work is thrown away. As with deleting a task, Return presses nothing.
@MainActor
enum PieceConfirmation {
    enum Choice { case keepBranch, deleteBranch }

    static func alert(for piece: Piece, action: String) -> (alert: NSAlert, choices: [Choice]) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        let branch = piece.branch ?? "its branch"
        var lines: [String] = []
        var choices: [(String, Choice)] = []
        let unmerged = piece.state != "merged" && (piece.ahead ?? 1) > 0
        switch action {
        case "deleteBranch":
            alert.messageText = "Delete the branch \(branch)?"
            lines.append(piece.state == "merged" ? "Its commits are already in \(piece.base ?? "the base branch")." : "Commits on it that were never merged are lost.")
            choices = [("Delete branch", .deleteBranch)]
        default:
            let merged = action == "remove"
            alert.messageText = merged ? "Remove the worktree of “\(piece.title)”?" : "Discard “\(piece.title)”?"
            if piece.state == "running" { lines.append("Its session is stopped.") }
            lines.append("The worktree folder is removed.")
            if piece.state == "running" || piece.clean == false { lines.append("Changes in it that are not committed are lost.") }
            lines.append(unmerged ? "Deleting the branch as well loses the commits that were not merged." : "The branch can stay or go.")
            choices = [(merged ? "Remove" : "Discard", .keepBranch), (merged ? "Remove and delete branch" : "Discard and delete branch", .deleteBranch)]
        }
        alert.informativeText = lines.joined(separator: " ")
        for (title, _) in choices {
            let button = alert.addButton(withTitle: title)
            button.hasDestructiveAction = true
            button.keyEquivalent = ""
        }
        alert.addButton(withTitle: "Cancel")
        return (alert, choices.map(\.1))
    }

    static func ask(for piece: Piece, action: String, _ answer: @escaping (Choice) -> Void) {
        let (alert, choices) = alert(for: piece, action: action)
        let answered: (NSApplication.ModalResponse) -> Void = { response in
            let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            if choices.indices.contains(index) { answer(choices[index]) }
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            alert.beginSheetModal(for: window, completionHandler: answered)
        } else {
            answered(alert.runModal())
        }
    }
}

/// The "Pieces" section of a task. Until a task has any, it is one quiet button.
struct PiecesSection: View {
    @Environment(AppModel.self) private var model
    let task: String
    @State private var choosingRepo = false
    @State private var adding = false

    /// `repo` and `add` open a form from the start, for the pictures.
    init(task: String, repo: Bool = false, add: Bool = false) {
        self.task = task
        _choosingRepo = State(initialValue: repo)
        _adding = State(initialValue: add)
    }

    var body: some View {
        if let data = model.pieces[task] {
            if data.repo == nil && data.pieces.isEmpty && !choosingRepo {
                Button("Split into pieces") { choosingRepo = true }
                    .buttonStyle(QuietButtonStyle())
                    .padding(.top, 12)
                    .padding(.leading, -8)
            } else {
                section(data)
            }
        }
    }

    private func section(_ data: TaskPieces) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Pieces").font(.system(size: 12, weight: .semibold)).foregroundStyle(P.textSecondary)
                Spacer()
                if let repo = data.repo, !choosingRepo {
                    Text([(repo.path as NSString).abbreviatingWithTildeInPath, repo.base, repo.test.isEmpty ? nil : "tests: \(repo.test)"].compactMap { $0 }.joined(separator: " · "))
                        .font(.vMeta).foregroundStyle(P.textSecondary).lineLimit(1).truncationMode(.middle)
                    Button("Change") { choosingRepo = true }.buttonStyle(QuietButtonStyle())
                }
            }
            if choosingRepo || data.repo == nil {
                RepoForm(task: task, repo: data.repo) { choosingRepo = false }
            }
            if !data.pieces.isEmpty {
                VStack(spacing: 0) {
                    ForEach(data.pieces) { piece in
                        if piece.id != data.pieces.first?.id { Rectangle().fill(P.border).frame(height: 1) }
                        PieceRow(task: task, piece: piece)
                    }
                }
                .background(P.bgSecondary, in: RoundedRectangle(cornerRadius: P.Radius.base))
                .overlay(RoundedRectangle(cornerRadius: P.Radius.base).strokeBorder(P.border))
            }
            if data.repo != nil {
                if adding {
                    PieceForm(task: task) { adding = false }
                } else {
                    Button("Add a piece") { adding = true }.buttonStyle(QuietButtonStyle()).padding(.leading, -8)
                }
            }
        }
        .padding(.top, 24)
    }
}

private struct PieceField: View {
    let prompt: String
    @SwiftUI.Binding var text: String

    var body: some View {
        TextField(prompt, text: $text)
            .textFieldStyle(.plain)
            .font(.vBody)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(P.bg, in: RoundedRectangle(cornerRadius: P.Radius.sm))
            .overlay(RoundedRectangle(cornerRadius: P.Radius.sm).strokeBorder(P.border))
    }
}

private struct Problem: View {
    let text: String?

    var body: some View {
        if let text {
            Text(text).font(.vMeta).foregroundStyle(P.caution).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct RepoForm: View {
    @Environment(AppModel.self) private var model
    let task: String
    var close: () -> Void
    @State private var path: String
    @State private var base: String
    @State private var test: String
    @State private var problem: String?

    init(task: String, repo: TaskPieces.Repo?, close: @escaping () -> Void) {
        self.task = task
        self.close = close
        _path = State(initialValue: repo?.path ?? "")
        _base = State(initialValue: repo?.base ?? "")
        _test = State(initialValue: repo?.test ?? "")
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url { path = url.path }
    }

    private func save() {
        Task {
            problem = await model.pressPiece("setRepo", task: task, ["taskId": .string(task), "path": .string(path), "base": .string(base), "test": .string(test)])
            if problem == nil { close() }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("The repository on this Mac that this task's pieces work in. Vision touches no other.")
                .font(.vMeta).foregroundStyle(P.textSecondary)
            HStack(spacing: 8) {
                PieceField(prompt: "Folder of the repository", text: $path)
                Button("Choose…", action: choose).buttonStyle(ActionButtonStyle())
            }
            HStack(spacing: 8) {
                PieceField(prompt: "Base branch (the one checked out, if empty)", text: $base)
                PieceField(prompt: "Test command after a merge (optional)", text: $test)
            }
            HStack(spacing: 8) {
                Button("Save", action: save).buttonStyle(ActionButtonStyle(primary: true)).disabled(path.isEmpty).opacity(path.isEmpty ? 0.45 : 1)
                Button("Cancel", action: close).buttonStyle(QuietButtonStyle())
                Problem(text: problem)
            }
        }
        .padding(12)
        .background(P.bgSecondary, in: RoundedRectangle(cornerRadius: P.Radius.base))
        .overlay(RoundedRectangle(cornerRadius: P.Radius.base).strokeBorder(P.border))
    }
}

private struct PieceForm: View {
    @Environment(AppModel.self) private var model
    let task: String
    var close: () -> Void
    @State private var title = ""
    @State private var brief = ""
    @State private var problem: String?

    private var empty: Bool {
        title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func add() {
        Task {
            problem = await model.pressPiece("add", task: task, ["taskId": .string(task), "title": .string(title), "brief": .string(brief)])
            if problem == nil { close() }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PieceField(prompt: "Title", text: $title)
                .holdsUnsent(!(title + brief).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            ZStack(alignment: .topLeading) {
                if brief.isEmpty {
                    Text("Brief: what to do, where, and what done looks like. The session sees only this and the titles.")
                        .font(.vBody).foregroundStyle(P.textSecondary).padding(.horizontal, 10).padding(.vertical, 7).allowsHitTesting(false)
                }
                TextEditor(text: $brief)
                    .font(.vBody)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 7)
            }
            .frame(height: 96)
            .background(P.bg, in: RoundedRectangle(cornerRadius: P.Radius.sm))
            .overlay(RoundedRectangle(cornerRadius: P.Radius.sm).strokeBorder(P.border))
            HStack(spacing: 8) {
                Button("Add piece", action: add).buttonStyle(ActionButtonStyle(primary: true)).disabled(empty).opacity(empty ? 0.45 : 1)
                Button("Cancel", action: close).buttonStyle(QuietButtonStyle())
                if let problem {
                    Problem(text: problem)
                } else {
                    Text("Nothing runs until you press Start.").font(.vMeta).foregroundStyle(P.textSecondary)
                }
            }
        }
        .padding(12)
        .background(P.bgSecondary, in: RoundedRectangle(cornerRadius: P.Radius.base))
        .overlay(RoundedRectangle(cornerRadius: P.Radius.base).strokeBorder(P.border))
    }
}

private struct PieceRow: View {
    @Environment(AppModel.self) private var model
    let task: String
    let piece: Piece
    @State private var busy = false
    @State private var problem: String?

    private var tint: Color {
        switch piece.state {
        case "finished", "failed", "resolving": P.caution
        case "running": P.primary
        case "merged": piece.test?.state == "failed" ? P.caution : P.success
        default: P.textSecondary
        }
    }

    private func press(_ method: String, _ more: [String: JSON] = [:]) {
        busy = true
        problem = nil
        Task {
            problem = await model.pressPiece(method, task: task, more.merging(["id": .string(piece.id)]) { _, id in id })
            busy = false
        }
    }

    private func throwAway(_ action: String) {
        // A draft has nothing on disk to lose.
        if action == "discard" && piece.state == "drafted" { return press("discard") }
        PieceConfirmation.ask(for: piece, action: action) { choice in
            press("discard", ["deleteBranch": .bool(choice == .deleteBranch), "loseChanges": .bool(piece.state == "running" || piece.clean == false)])
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("\(piece.number)").font(.vMono).foregroundStyle(P.textSecondary)
                Text(piece.title).font(.system(size: 14, weight: .medium)).textSelection(.enabled)
                Spacer(minLength: 8)
                Circle().fill(tint).frame(width: 6, height: 6)
                Text(piece.state).font(.vMeta).foregroundStyle(P.textSecondary)
            }
            if piece.state == "drafted" {
                Text(Markdown.preview(piece.brief)).font(.vBody).foregroundStyle(P.textSecondary).lineLimit(3).textSelection(.enabled)
            }
            if !piece.gitLine.isEmpty && piece.state != "discarded" {
                Text(piece.gitLine).font(.system(size: 11, design: .monospaced)).foregroundStyle(P.textSecondary).textSelection(.enabled)
            }
            if let session = piece.session, piece.state != "discarded" {
                HStack(spacing: 5) {
                    Glyph(kind: "session", size: 12)
                    Text(session).font(.vMeta).lineLimit(1)
                }
                .foregroundStyle(P.textSecondary)
            }
            if !piece.said.isEmpty && (piece.state == "finished" || piece.state == "failed") {
                Text("“\(Markdown.preview(piece.said))”").font(.vBody).foregroundStyle(P.textSecondary).lineLimit(4).textSelection(.enabled)
            }
            if !piece.conflicts.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Conflicts in").font(.vMeta).foregroundStyle(P.textSecondary)
                    ForEach(piece.conflicts.prefix(12), id: \.self) { file in
                        Text(file).font(.system(size: 11, weight: .semibold, design: .monospaced)).textSelection(.enabled)
                    }
                    if piece.conflicts.count > 12 {
                        Text("and \(piece.conflicts.count - 12) more").font(.vMeta).foregroundStyle(P.textSecondary)
                    }
                }
            }
            if let test = piece.test {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Tests \(test.state): \(test.command)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(test.state == "failed" ? P.caution : test.state == "passed" ? P.success : P.textSecondary)
                    if test.state == "failed" && !test.output.isEmpty {
                        // The end of the output, where a test runner says what broke.
                        Text(test.output.split(separator: "\n", omittingEmptySubsequences: false).suffix(8).joined(separator: "\n"))
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .background(P.bg, in: RoundedRectangle(cornerRadius: P.Radius.sm))
                    }
                }
            }
            if let note = piece.note {
                Text(note).font(.vBody).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if let command = piece.command, piece.state != "merged", piece.state != "discarded" {
                Text(command).font(.system(size: 11, design: .monospaced)).foregroundStyle(P.textSecondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    .help("Takes the session over in a terminal")
            }
            if !piece.actions.isEmpty {
                WrapLayout(spacing: 8) {
                    if piece.can("start") {
                        Button(piece.state == "failed" ? "Start again" : "Start") { press("start") }.buttonStyle(ActionButtonStyle(primary: true))
                    }
                    if piece.can("merge") {
                        Button("Merge into \(piece.base ?? "base")") { press("merge") }.buttonStyle(ActionButtonStyle(primary: piece.conflicts.isEmpty))
                    }
                    if piece.can("resolve") {
                        Button("Resolve by hand") { press("merge", ["byHand": true]) }.buttonStyle(ActionButtonStyle())
                    }
                    if piece.can("test") {
                        Button("Run tests") { press("test") }.buttonStyle(ActionButtonStyle())
                    }
                    if piece.can("remove") {
                        Button("Remove worktree…") { throwAway("remove") }.buttonStyle(QuietButtonStyle())
                    }
                    if piece.can("deleteBranch") {
                        Button("Delete branch…") { throwAway("deleteBranch") }.buttonStyle(QuietButtonStyle())
                    }
                    if piece.can("discard") {
                        Button(piece.state == "drafted" ? "Discard" : "Discard…") { throwAway("discard") }.buttonStyle(QuietButtonStyle())
                    }
                }
                .disabled(busy)
                .opacity(busy ? 0.6 : 1)
                .padding(.top, 2)
            }
            Problem(text: problem)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .opacity(piece.state == "discarded" ? 0.6 : 1)
    }
}
