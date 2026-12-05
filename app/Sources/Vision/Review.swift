import SwiftUI

// MARK: - What the GitLab extension returns

struct HunkLine: Codable, Hashable, Sendable {
    var n: Int?
    var sign: String
    var text: String
}

struct MRNote: Codable, Identifiable, Hashable, Sendable {
    var id: Int
    var who: String
    var mine: Bool
    var body: String
    var at: String
}

/// A reply written in Vision and not yet sent.
struct MRDraft: Codable, Hashable, Sendable {
    var text: String
    var by: String
    var at: String
}

struct MRThread: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var resolvable: Bool
    var resolved: Bool
    /// "needs-reply", "draft", "replied", "set-aside" or "resolved".
    var status: String
    var file: String?
    var line: Int?
    var hunk: [HunkLine]
    var notes: [MRNote]
    var draft: MRDraft?

    /// "session/store.go:83", or "General" for a comment on the merge request as a whole.
    var place: String {
        guard let file else { return "General" }
        return line.map { "\(file):\($0)" } ?? file
    }

    var statusLabel: String {
        switch status {
        case "needs-reply": "Needs your reply"
        case "draft": "Draft, not sent"
        case "resolved": "Resolved"
        case "set-aside": "No reply needed"
        default: "You replied"
        }
    }

    var statusTint: Color {
        switch status {
        case "needs-reply": P.caution
        case "draft": P.primary
        case "resolved": P.success
        case "set-aside": P.textSecondary.opacity(0.5)
        default: P.border
        }
    }

    /// Someone else spoke last and you have neither answered nor set it aside, with a draft or without.
    var awaitsReply: Bool { status == "needs-reply" || (status == "draft" && notes.last?.mine == false) }
}

/// A merge request's review threads, in the order GitLab lists them.
struct MRReview: Codable, Hashable, Sendable {
    var ref: String
    var iid: Int
    var title: String
    var state: String
    var label: String
    var url: String?
    /// Whether you have approved it.
    var approved: Bool?
    var threads: [MRThread]

    /// For snapshot renders.
    static let sample = MRReview(
        ref: "demo/payments!7", iid: 7, title: "Move the session TTL into config", state: "opened", label: "open · pipeline passed", url: nil,
        threads: [
            MRThread(
                id: "d1", resolvable: true, resolved: false, status: "draft", file: "session/store.go", line: 83,
                hunk: [
                    HunkLine(n: 82, sign: " ", text: "func (s *Store) Put(key string, v Session) error {"),
                    HunkLine(n: 83, sign: "-", text: "    return s.cache.Set(key, v, 30*time.Minute)"),
                    HunkLine(n: 83, sign: "+", text: "    return s.cache.Set(key, v, s.cfg.SessionTTL)"),
                    HunkLine(n: 84, sign: " ", text: "}"),
                ],
                notes: [
                    MRNote(id: 1, who: "You", mine: true, body: "The TTL is hard-coded here. Should it come from config so staging can run a shorter one?", at: ""),
                    MRNote(id: 2, who: "Deniz", mine: false, body: "Agreed, moved it into config in a3f9c1e. Can you take another look?", at: ""),
                ],
                draft: MRDraft(text: "Looks good. The TTL now comes from config with a 30 minute default, so production is unchanged. Resolving.", by: "vision", at: "")
            ),
            MRThread(
                id: "d2", resolvable: true, resolved: false, status: "needs-reply", file: "session/store_test.go", line: 112, hunk: [],
                notes: [MRNote(id: 3, who: "Deniz", mine: false, body: "Added a fake clock test", at: "")], draft: nil
            ),
            MRThread(
                id: "d3", resolvable: false, resolved: false, status: "replied", file: nil, line: nil, hunk: [],
                notes: [MRNote(id: 4, who: "You", mine: true, body: "LGTM once the TTL thread closes", at: "")], draft: nil
            ),
            MRThread(
                id: "d4", resolvable: true, resolved: true, status: "resolved", file: "cache/keys.go", line: 31, hunk: [],
                notes: [MRNote(id: 5, who: "Elif", mine: false, body: "Renamed the key prefix", at: "")], draft: nil
            ),
            MRThread(
                id: "d5", resolvable: false, resolved: false, status: "set-aside", file: nil, line: nil, hunk: [],
                notes: [MRNote(id: 6, who: "Review bot", mine: false, body: "Reviewer guide: start with session/store.go.", at: "")], draft: nil
            ),
        ]
    )
}

// MARK: - The screen

/// A merge request's threads, one at a time and in order: what was said, the lines it is about, and the reply you are
/// writing. Nothing reaches GitLab until you press a button for it.
struct ReviewView: View {
    @Environment(AppModel.self) private var model
    @FocusState private var keys: Bool
    /// The window being typed in. A snapshot run, which never takes the keyboard, names its own.
    @MainActor static var keyboard: () -> NSWindow? = { NSApp.keyWindow }

    var body: some View {
        if let review = model.review {
            let index = review.threads.firstIndex { $0.id == model.reviewThread }
            HStack(spacing: 0) {
                ThreadList(review: review).frame(width: 340)
                Rectangle().fill(P.border).frame(width: 1)
                if let index {
                    ThreadDetail(review: review, thread: review.threads[index], index: index)
                        // A fresh editor for each thread; leaving one saves what was typed.
                        .id(review.threads[index].id)
                } else {
                    Text(review.threads.isEmpty ? "No one has commented on this merge request yet." : "Pick a thread.")
                        .font(.vBody).foregroundStyle(P.textSecondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .focusable()
            .focusEffectDisabled()
            .focused($keys)
            .onAppear { keys = true }
            .onKeyPress { press in
                // A press reaches here from the reply box too. While you are typing, J and K are letters, and Escape
                // leaves the box so that they move again.
                // Only a box you can type in: text you selected to copy does not take the keys.
                if (Self.keyboard()?.firstResponder as? NSText)?.isEditable == true {
                    guard press.key == .escape else { return .ignored }
                    keys = true
                    return .handled
                }
                switch press.characters {
                case "j": model.stepThread(1)
                case "k": model.stepThread(-1)
                case "n":
                    // Once per press: a held key must not run through the threads.
                    guard press.phase == .down, let thread = review.threads.first(where: { $0.id == model.reviewThread }), thread.awaitsReply else { return .ignored }
                    Task { await model.setAside(thread: thread) }
                default: return .ignored
                }
                return .handled
            }
        } else if let problem = model.reviewProblem {
            Text(problem).font(.vBody).foregroundStyle(P.caution).textSelection(.enabled).padding(40).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct ThreadList: View {
    @Environment(AppModel.self) private var model
    let review: MRReview

    private var headline: String {
        let count = review.threads.count
        let waiting = review.threads.filter { $0.status == "needs-reply" }.count
        guard count > 0 else { return "No threads yet" }
        let threads = "\(Rich.count(count)) thread\(count == 1 ? "" : "s")"
        return waiting == 0 ? "\(threads), none need you" : "\(threads), \(Rich.count(waiting).lowercased()) need\(waiting == 1 ? "s" : "") your reply"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if case .review(let task, _) = model.route {
                    Button("Back to \(task)") { Task { await model.open(task) } }.buttonStyle(QuietButtonStyle()).padding(.leading, -8)
                }
                Text(headline).font(.system(size: 18, weight: .semibold)).padding(.top, 6)
                Text(Rich.text("!\(review.iid) \(review.title)", size: 12)).font(.vMeta).foregroundStyle(P.textSecondary).padding(.top, 4)
                Text(review.label).font(.vMeta).foregroundStyle(P.textSecondary)
                VStack(spacing: 2) {
                    ForEach(Array(review.threads.enumerated()), id: \.element.id) { index, thread in
                        ThreadRow(number: index + 1, thread: thread, selected: thread.id == model.reviewThread)
                    }
                }
                .padding(.top, 14)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct ThreadRow: View {
    @Environment(AppModel.self) private var model
    let number: Int
    let thread: MRThread
    let selected: Bool
    @State private var hovering = false

    private var preview: String {
        guard let last = thread.notes.last else { return "" }
        return "\(last.who): \(Markdown.preview(last.body))"
    }

    var body: some View {
        Button {
            model.reviewThread = thread.id
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    IDChip(text: "\(number)")
                    Circle().fill(thread.statusTint).frame(width: 6, height: 6)
                    Text(thread.statusLabel)
                        .font(.system(size: 12, weight: thread.status == "needs-reply" ? .semibold : .regular))
                        .foregroundStyle(thread.status == "set-aside" ? P.textSecondary : P.text)
                    Spacer()
                    if let at = thread.notes.last?.at, !at.isEmpty { Text(Rel.ago(at)).font(.vMeta).foregroundStyle(P.textSecondary) }
                }
                Text(thread.place).font(.vMono).lineLimit(1).truncationMode(.head)
                Text(preview).font(.vMeta).foregroundStyle(P.textSecondary).lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected || hovering ? P.primaryLight : .clear, in: RoundedRectangle(cornerRadius: P.Radius.md))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

private struct ThreadDetail: View {
    @Environment(AppModel.self) private var model
    let review: MRReview
    let thread: MRThread
    let index: Int
    @State private var text = ""
    @State private var revising = false
    @State private var instruction = ""

    private var busy: Bool { model.reviewBusy != nil }
    private var saved: String { thread.draft?.text ?? "" }

    /// Keeps what was typed beside the thread, so stepping away loses nothing.
    private func commit() {
        guard text != saved else { return }
        let value = text
        Task { await model.saveDraft(thread: thread.id, text: value, by: "you") }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Thread \(index + 1) of \(review.threads.count)").font(.system(size: 13, weight: .semibold))
                Text(thread.place).font(.vMono).lineLimit(1).truncationMode(.head)
                Spacer()
                Text("J and K to move").font(.vMeta).foregroundStyle(P.textSecondary)
                Button("Previous") { model.stepThread(-1) }.buttonStyle(ActionButtonStyle()).disabled(index == 0)
                Button("Next") { model.stepThread(1) }.buttonStyle(ActionButtonStyle()).disabled(index == review.threads.count - 1)
            }
            .padding(.horizontal, 28)
            .frame(height: 52)
            Rectangle().fill(P.border).frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !thread.hunk.isEmpty { Hunk(lines: thread.hunk) }
                    ForEach(thread.notes) { note in NoteView(note: note) }
                    reply
                    noReply
                    if let problem = model.reviewProblem {
                        Text(problem).font(.vMeta).foregroundStyle(P.caution).textSelection(.enabled)
                    }
                }
                .frame(maxWidth: 760, alignment: .leading)
                .padding(.horizontal, 28)
                .padding(.vertical, 22)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Rectangle().fill(P.border).frame(height: 1)
            HStack(spacing: 10) {
                Text("Nothing goes to GitLab until you press a button for it.").font(.vMeta).foregroundStyle(P.textSecondary)
                Spacer()
                if let url = review.url.flatMap(URL.init(string:)) {
                    Link("Open in GitLab", destination: url).font(.system(size: 12, weight: .semibold)).foregroundStyle(P.primary)
                }
                if review.approved == true {
                    HStack(spacing: 6) {
                        Circle().fill(P.success).frame(width: 6, height: 6)
                        Text("Approved by you").font(.system(size: 12, weight: .semibold))
                    }
                    Button("Revoke approval") { Task { await model.approveReview(revoke: true) } }.buttonStyle(QuietButtonStyle()).disabled(busy)
                } else {
                    Button("Approve") { Task { await model.approveReview() } }.buttonStyle(ActionButtonStyle()).disabled(busy)
                }
            }
            .padding(.horizontal, 28)
            .frame(height: 52)
        }
        .onAppear { text = saved }
        .onChange(of: thread.draft) { _, draft in text = draft?.text ?? "" }
        .onDisappear(perform: commit)
    }

    private var reply: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(thread.draft?.by == "vision" && text == saved ? "Drafted by Vision" : "Your reply").font(.system(size: 12, weight: .semibold))
                Text(text.isEmpty ? "" : "· not sent").font(.vMeta).foregroundStyle(P.textSecondary)
                Spacer()
                if let busy = model.reviewBusy { Text(busy).font(.vMeta).foregroundStyle(P.textSecondary) }
            }
            TextEditor(text: $text)
                .font(.system(size: 14))
                .lineSpacing(3)
                .scrollContentBackground(.hidden)
                .holdsUnsent(text != saved)
                .frame(minHeight: 84)
                .padding(8)
                .background(P.bg, in: RoundedRectangle(cornerRadius: P.Radius.sm))
                .overlay(RoundedRectangle(cornerRadius: P.Radius.sm).strokeBorder(P.border))
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text("Write a reply, or let Vision draft one").font(.system(size: 14)).foregroundStyle(P.textSecondary).padding(.horizontal, 13).padding(.vertical, 8).allowsHitTesting(false)
                    }
                }
            if revising {
                HStack(spacing: 8) {
                    TextField("What should change?", text: $instruction)
                        .textFieldStyle(.plain).font(.vBody).padding(.horizontal, 10).frame(height: 30)
                        .background(P.bg, in: RoundedRectangle(cornerRadius: P.Radius.sm))
                        .overlay(RoundedRectangle(cornerRadius: P.Radius.sm).strokeBorder(P.border))
                        .onSubmit(revise)
                        .holdsUnsent(!instruction.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("Revise", action: revise).buttonStyle(ActionButtonStyle()).disabled(busy)
                }
            }
            HStack(spacing: 8) {
                Button("Send to GitLab") {
                    let value = text
                    Task { await model.sendReply(thread: thread, text: value) }
                }
                .buttonStyle(ActionButtonStyle(primary: true))
                .disabled(busy || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .opacity(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.45 : 1)
                if text.isEmpty {
                    Button("Draft with Vision") { Task { await model.draftReply(thread: thread, current: "", instruction: nil) } }
                        .buttonStyle(ActionButtonStyle()).disabled(busy)
                } else {
                    Button("Ask for a revision") { revising.toggle() }.buttonStyle(ActionButtonStyle()).disabled(busy)
                    Button("Discard") {
                        text = ""
                        Task { await model.saveDraft(thread: thread.id, text: "", by: "you") }
                    }
                    .buttonStyle(QuietButtonStyle())
                }
                Spacer()
                if thread.resolvable {
                    Button(thread.resolved ? "Reopen thread" : "Resolve thread") {
                        Task { await model.setResolved(thread: thread, resolved: !thread.resolved) }
                    }
                    .buttonStyle(QuietButtonStyle())
                    .disabled(busy)
                }
            }
        }
        .padding(14)
        .background(P.bgSecondary, in: RoundedRectangle(cornerRadius: P.Radius.base))
        .overlay(RoundedRectangle(cornerRadius: P.Radius.base).strokeBorder(P.border))
    }

    /// For a thread that asks nothing of you: set it aside, here only or with a reaction on GitLab.
    @ViewBuilder private var noReply: some View {
        if thread.awaitsReply {
            HStack(spacing: 8) {
                Button("No reply needed") { Task { await model.setAside(thread: thread) } }
                    .buttonStyle(ActionButtonStyle()).disabled(busy)
                Button("Send 👍 to GitLab") { Task { await model.thumbsUp(thread: thread) } }
                    .buttonStyle(ActionButtonStyle()).disabled(busy)
                Text("N for no reply needed. 👍 also sets it aside.").font(.vMeta).foregroundStyle(P.textSecondary)
            }
        } else if thread.status == "set-aside" {
            HStack(spacing: 8) {
                Text("You said this needs no reply.").font(.vMeta).foregroundStyle(P.textSecondary)
                Button("Needs a reply after all") { Task { await model.setAside(thread: thread, aside: false) } }
                    .buttonStyle(ActionButtonStyle()).disabled(busy)
            }
        }
    }

    private func revise() {
        let ask = instruction.trimmingCharacters(in: .whitespaces)
        guard !ask.isEmpty else { return }
        let current = text
        instruction = ""
        revising = false
        Task { await model.draftReply(thread: thread, current: current, instruction: ask) }
    }
}

/// The lines a thread is about: added lines tinted green, removed lines amber.
private struct Hunk: View {
    let lines: [HunkLine]
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                HStack(alignment: .top, spacing: 8) {
                    Text(line.n.map(String.init) ?? "").foregroundStyle(P.textSecondary).frame(width: 34, alignment: .trailing)
                    Text(line.sign == " " ? " " : line.sign).foregroundStyle(P.textSecondary)
                    Text(line.text).textSelection(.enabled)
                    Spacer(minLength: 0)
                }
                .font(.system(size: 12, design: .monospaced))
                .padding(.vertical, 3)
                .padding(.horizontal, 8)
                .background(line.sign == "+" ? P.success.opacity(0.14) : line.sign == "-" ? P.caution.opacity(0.14) : .clear)
            }
        }
        .padding(.vertical, 4)
        .background(P.bgSecondary, in: RoundedRectangle(cornerRadius: P.Radius.md))
        .clipShape(RoundedRectangle(cornerRadius: P.Radius.md))
        .overlay(RoundedRectangle(cornerRadius: P.Radius.md).strokeBorder(P.border))
    }
}

private struct NoteView: View {
    let note: MRNote
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(note.mine ? "You" : String(note.who.prefix(1)).uppercased())
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(note.mine ? P.onPrimary : P.text)
                .frame(width: 28, height: 28)
                .background(note.mine ? P.primary : P.bgHover, in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(note.who).font(.system(size: 13, weight: .semibold))
                    if !note.at.isEmpty { Text("· \(Rel.ago(note.at))").font(.vMeta).foregroundStyle(P.textSecondary) }
                }
                MarkdownText(source: note.body)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
