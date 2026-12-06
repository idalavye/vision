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

/// The review page's own measures. It is set tighter than the rest of Vision, so that more threads and more of a
/// conversation are in view at once; the shared theme stays as other pages have it.
private enum Tight {
    static let list: CGFloat = 280
    /// Lines longer than this are tiring to read, however wide the window is.
    static let reading: CGFloat = 720
    static let gutter: CGFloat = 16
    static let text: CGFloat = 13
    /// Three lines of a reply to begin with, about ten before it scrolls.
    static let editor: ClosedRange<CGFloat> = 52...180
}

/// ActionButtonStyle a size smaller, so that a thread's actions fit in one row.
private struct ReviewButtonStyle: ButtonStyle {
    var primary = false
    var height: CGFloat = 26
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(primary ? P.onPrimary : P.text)
            .fixedSize()
            .padding(.horizontal, 10)
            .frame(height: height)
            .background(primary ? P.primary : P.bgSecondary, in: RoundedRectangle(cornerRadius: P.Radius.sm))
            .overlay(RoundedRectangle(cornerRadius: P.Radius.sm).strokeBorder(primary ? .clear : P.border))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// A merge request's threads, one at a time and in order: what was said, the lines it is about, and the reply you are
/// writing. Nothing reaches GitLab until you press a button for it.
struct ReviewView: View {
    @Environment(AppModel.self) private var model
    @FocusState private var keys: Bool
    /// The window being typed in. A snapshot run, which never takes the keyboard, names its own.
    @MainActor static var keyboard: () -> NSWindow? = { NSApp.keyWindow }
    /// Told where each thread row lands, for a snapshot run to count the rows that fit.
    @MainActor static var rowPlaced: ((Int, CGRect) -> Void)?

    var body: some View {
        if let review = model.review {
            let index = review.threads.firstIndex { $0.id == model.reviewThread }
            HStack(spacing: 0) {
                ThreadList(review: review).frame(width: Tight.list)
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
                    Button("Back to \(model.key(of: task))") { Task { await model.open(task) } }.buttonStyle(QuietButtonStyle()).padding(.leading, -8)
                }
                Text(headline).font(.system(size: 14, weight: .semibold)).padding(.top, 2)
                Text(Rich.text("!\(review.iid) \(review.title)", size: 12)).font(.vMeta).foregroundStyle(P.textSecondary).padding(.top, 2)
                Text(review.label).font(.vMeta).foregroundStyle(P.textSecondary)
                VStack(spacing: 1) {
                    ForEach(Array(review.threads.enumerated()), id: \.element.id) { index, thread in
                        ThreadRow(number: index + 1, thread: thread, selected: thread.id == model.reviewThread)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { ReviewView.rowPlaced?(index, $0) }
                    }
                }
                .padding(.top, 8)
                // The rows reach closer to the edges than the heading, whose words line up with theirs.
                .padding(.horizontal, -8)
            }
            .padding(.horizontal, Tight.gutter)
            .padding(.vertical, 8)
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
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    // As wide for 1 as for 12, so the dots stand in one column.
                    IDChip(text: "\(number)").frame(minWidth: 24, alignment: .leading)
                    Circle().fill(thread.statusTint).frame(width: 6, height: 6)
                    Text(thread.statusLabel)
                        .font(.system(size: 12, weight: thread.status == "needs-reply" ? .semibold : .regular))
                        .foregroundStyle(thread.status == "set-aside" ? P.textSecondary : P.text)
                        .fixedSize()
                    Spacer(minLength: 4)
                    // Cut in the middle: both the folder and the file's name with its line tell threads apart.
                    Text(thread.place).font(.vMono).lineLimit(1).truncationMode(.middle)
                }
                HStack(spacing: 6) {
                    Text(preview).font(.vMeta).foregroundStyle(P.textSecondary).lineLimit(1)
                    Spacer(minLength: 0)
                    if let at = thread.notes.last?.at, !at.isEmpty { Text(Rel.ago(at)).font(.vMeta).foregroundStyle(P.textSecondary).fixedSize() }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected || hovering ? P.primaryLight : .clear, in: RoundedRectangle(cornerRadius: P.Radius.md))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(thread.place)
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
            HStack(spacing: 8) {
                Text("Thread \(index + 1) of \(review.threads.count)").font(.system(size: 13, weight: .semibold)).fixedSize()
                Text(thread.place).font(.vMono).lineLimit(1).truncationMode(.head)
                Spacer()
                Button("Previous") { model.stepThread(-1) }.buttonStyle(ReviewButtonStyle(height: 24)).disabled(index == 0)
                    .help("Previous thread (K)")
                Button("Next") { model.stepThread(1) }.buttonStyle(ReviewButtonStyle(height: 24)).disabled(index == review.threads.count - 1)
                    .help("Next thread (J)")
            }
            .padding(.horizontal, Tight.gutter)
            .frame(height: 36)
            Rectangle().fill(P.border).frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !thread.hunk.isEmpty { Hunk(lines: thread.hunk) }
                    ForEach(thread.notes) { note in NoteView(note: note) }
                    reply
                    if let problem = model.reviewProblem {
                        Text(problem).font(.vMeta).foregroundStyle(P.caution).textSelection(.enabled)
                    }
                }
                .frame(maxWidth: Tight.reading, alignment: .leading)
                .padding(.horizontal, Tight.gutter)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Rectangle().fill(P.border).frame(height: 1)
            // The sentence and the buttons share a line where they can; in a narrow window the buttons go under it, so
            // that the sentence is never cut or squeezed into a column.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    promise
                    Spacer(minLength: 0)
                    approval
                }
                VStack(alignment: .leading, spacing: 2) {
                    promise
                    HStack(spacing: 10) {
                        Spacer(minLength: 0)
                        approval
                    }
                }
            }
            .padding(.horizontal, Tight.gutter)
            .padding(.vertical, 4)
            .frame(minHeight: 36)
        }
        .onAppear { text = saved }
        .onChange(of: thread.draft) { _, draft in text = draft?.text ?? "" }
        .onDisappear(perform: commit)
    }

    private var promise: some View {
        Text("Nothing goes to GitLab until you press a button for it.").font(.vMeta).foregroundStyle(P.textSecondary).fixedSize()
    }

    @ViewBuilder private var approval: some View {
        if let url = review.url.flatMap(URL.init(string:)) {
            Link(destination: url) { Text("Open in GitLab").fixedSize().frame(height: 26).contentShape(Rectangle()) }
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(P.primary)
        }
        if review.approved == true {
            HStack(spacing: 6) {
                Circle().fill(P.success).frame(width: 6, height: 6)
                Text("Approved by you").font(.system(size: 12, weight: .semibold)).fixedSize()
            }
            Button("Revoke approval") { Task { await model.approveReview(revoke: true) } }.buttonStyle(QuietButtonStyle()).disabled(busy).fixedSize()
        } else {
            Button("Approve") { Task { await model.approveReview() } }.buttonStyle(ReviewButtonStyle()).disabled(busy)
        }
    }

    private var reply: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(thread.draft?.by == "vision" && text == saved ? "Drafted by Vision" : "Your reply").font(.system(size: 12, weight: .semibold))
                Text(text.isEmpty ? "" : "· not sent").font(.vMeta).foregroundStyle(P.textSecondary)
                Spacer()
                if let busy = model.reviewBusy { Text(busy).font(.vMeta).foregroundStyle(P.textSecondary) }
            }
            editor
            if revising {
                HStack(spacing: 6) {
                    TextField("What should change?", text: $instruction)
                        .textFieldStyle(.plain).font(.vBody).padding(.horizontal, 8).frame(height: 26)
                        .background(P.bg, in: RoundedRectangle(cornerRadius: P.Radius.sm))
                        .overlay(RoundedRectangle(cornerRadius: P.Radius.sm).strokeBorder(P.border))
                        .onSubmit(revise)
                        .holdsUnsent(!instruction.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("Revise", action: revise).buttonStyle(ReviewButtonStyle()).disabled(busy)
                }
            }
            // One row where it fits; where it does not, "no reply needed" goes under the reply's own buttons.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    replyActions
                    noReply.padding(.leading, 8)
                    Spacer(minLength: 8)
                    resolve
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        replyActions
                        Spacer(minLength: 8)
                        resolve
                    }
                    noReply
                }
            }
        }
        .padding(10)
        .background(P.bgSecondary, in: RoundedRectangle(cornerRadius: P.Radius.base))
        .overlay(RoundedRectangle(cornerRadius: P.Radius.base).strokeBorder(P.border))
    }

    /// A TextEditor takes whatever height it is offered, so a hidden copy of the words sizes it: three lines to begin
    /// with, then as tall as the text, up to a limit past which it scrolls.
    private var editor: some View {
        // The space gives a line the cursor has just started its height.
        Text(text + " ")
            .font(.system(size: Tight.text))
            .lineSpacing(2)
            // The room a TextEditor keeps at each side of its words, so both wrap at the same places.
            .padding(.horizontal, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: Tight.editor.lowerBound, maxHeight: Tight.editor.upperBound, alignment: .top)
            .hidden()
            .overlay {
                TextEditor(text: $text)
                    .font(.system(size: Tight.text))
                    .lineSpacing(2)
                    .scrollContentBackground(.hidden)
                    .holdsUnsent(text != saved)
            }
            .padding(6)
            .background(P.bg, in: RoundedRectangle(cornerRadius: P.Radius.sm))
            .overlay(RoundedRectangle(cornerRadius: P.Radius.sm).strokeBorder(P.border))
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text("Write a reply, or let Vision draft one").font(.system(size: Tight.text)).foregroundStyle(P.textSecondary).padding(.horizontal, 11).padding(.vertical, 6).allowsHitTesting(false)
                }
            }
    }

    @ViewBuilder private var replyActions: some View {
        Button("Send to GitLab") {
            let value = text
            Task { await model.sendReply(thread: thread, text: value) }
        }
        .buttonStyle(ReviewButtonStyle(primary: true))
        .disabled(busy || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .opacity(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.45 : 1)
        if text.isEmpty {
            Button("Draft with Vision") { Task { await model.draftReply(thread: thread, current: "", instruction: nil) } }
                .buttonStyle(ReviewButtonStyle()).disabled(busy)
        } else {
            Button("Ask for a revision") { revising.toggle() }.buttonStyle(ReviewButtonStyle()).disabled(busy)
            Button("Discard") {
                text = ""
                Task { await model.saveDraft(thread: thread.id, text: "", by: "you") }
            }
            .buttonStyle(QuietButtonStyle())
            .fixedSize()
        }
    }

    @ViewBuilder private var resolve: some View {
        if thread.resolvable {
            Button(thread.resolved ? "Reopen thread" : "Resolve thread") {
                Task { await model.setResolved(thread: thread, resolved: !thread.resolved) }
            }
            .buttonStyle(QuietButtonStyle())
            .disabled(busy)
            .fixedSize()
        }
    }

    /// For a thread that asks nothing of you: set it aside, here only or with a reaction on GitLab.
    @ViewBuilder private var noReply: some View {
        if thread.awaitsReply {
            HStack(spacing: 6) {
                Button("No reply needed") { Task { await model.setAside(thread: thread) } }
                    .buttonStyle(ReviewButtonStyle()).disabled(busy)
                    .help("Set aside in Vision only (N)")
                Button("Send 👍 to GitLab") { Task { await model.thumbsUp(thread: thread) } }
                    .buttonStyle(ReviewButtonStyle()).disabled(busy)
                    .help("👍 also sets the thread aside")
            }
        } else if thread.status == "set-aside" {
            HStack(spacing: 6) {
                Text("You said this needs no reply.").font(.vMeta).foregroundStyle(P.textSecondary).fixedSize()
                Button("Needs a reply after all") { Task { await model.setAside(thread: thread, aside: false) } }
                    .buttonStyle(ReviewButtonStyle()).disabled(busy)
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
        // Long lines scroll sideways rather than wrap, so a hunk is only as tall as it has lines.
        ViewThatFits(in: .horizontal) {
            rows
            ScrollView(.horizontal) { rows.fixedSize(horizontal: true, vertical: false) }
        }
        .padding(.vertical, 3)
        .background(P.bgSecondary, in: RoundedRectangle(cornerRadius: P.Radius.md))
        .clipShape(RoundedRectangle(cornerRadius: P.Radius.md))
        .overlay(RoundedRectangle(cornerRadius: P.Radius.md).strokeBorder(P.border))
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                HStack(alignment: .top, spacing: 6) {
                    Text(line.n.map(String.init) ?? "").foregroundStyle(P.textSecondary).frame(width: 30, alignment: .trailing)
                    Text(line.sign == " " ? " " : line.sign).foregroundStyle(P.textSecondary)
                    Text(line.text).textSelection(.enabled)
                    Spacer(minLength: 0)
                }
                .font(.system(size: 11, design: .monospaced))
                .padding(.vertical, 1)
                .padding(.horizontal, 6)
                .background(line.sign == "+" ? P.success.opacity(0.14) : line.sign == "-" ? P.caution.opacity(0.14) : .clear)
            }
        }
    }
}

private struct NoteView: View {
    let note: MRNote
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(note.mine ? "You" : String(note.who.prefix(1)).uppercased())
                .font(.system(size: note.mine ? 8 : 9, weight: .bold))
                .foregroundStyle(note.mine ? P.onPrimary : P.text)
                .frame(width: 20, height: 20)
                .background(note.mine ? P.primary : P.bgHover, in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(note.who).font(.system(size: 12, weight: .semibold))
                    if !note.at.isEmpty { Text("· \(Rel.ago(note.at))").font(.vMeta).foregroundStyle(P.textSecondary) }
                }
                MarkdownText(source: note.body, size: Tight.text, lineSpacing: 2)
            }
            // The name's line is as tall as the avatar is round, and sits level with it.
            .padding(.top, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
