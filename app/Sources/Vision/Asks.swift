import SwiftUI

/// Something a task is waiting on you for, as the core reports it.
struct Ask: Codable, Identifiable, Hashable, Sendable {
    var id: Int
    var key: String
    var text: String
    var source: String
    var detail: AskDetail?
    var openedAt: String

    /// The sentence without its code marks, for one-line places.
    var plain: String { text.replacingOccurrences(of: "`", with: "") }

    /// The sentence, with what sits between backticks (a file and line) set in mono.
    var sentence: AttributedString {
        text.split(separator: "`", omittingEmptySubsequences: false).enumerated().reduce(into: AttributedString()) { whole, part in
            if part.offset % 2 == 0 {
                whole += Rich.text(String(part.element), size: 14)
            } else {
                var code = AttributedString(String(part.element))
                code.font = .system(size: 12, weight: .semibold, design: .monospaced)
                code.backgroundColor = P.primaryLight
                whole += code
            }
        }
    }
}

/// What it takes to get to the thing asked about. Any extension may open an ask, so a field of another shape is skipped.
struct AskDetail: Codable, Hashable, Sendable {
    var ref: String?
    var discussion: String?
    var excerpt: String?
    /// Why a channel message was matched to the task.
    var reason: String?
    /// The page to answer on, for what Vision cannot answer itself.
    var url: String?

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        ref = try? values.decode(String.self, forKey: .ref)
        discussion = try? values.decode(String.self, forKey: .discussion)
        excerpt = try? values.decode(String.self, forKey: .excerpt)
        reason = try? values.decode(String.self, forKey: .reason)
        url = try? values.decode(String.self, forKey: .url)
    }
}

/// Above a task's flow: what it is waiting on you for. Nothing here sends anything anywhere; "Done" and "Not needed"
/// only take the line off this list.
struct AskList: View {
    let task: VTask

    private var asks: [Ask] { task.asks ?? [] }

    var body: some View {
        if !asks.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(task.state == .waiting ? "Waiting on you for" : "Still open, though this can wait")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(P.textSecondary)
                VStack(spacing: 0) {
                    ForEach(asks) { ask in
                        if ask.id != asks.first?.id { Rectangle().fill(P.border).frame(height: 1) }
                        AskLine(task: task.id, ask: ask)
                    }
                }
                .background(P.bgSecondary, in: RoundedRectangle(cornerRadius: P.Radius.base))
                .overlay(RoundedRectangle(cornerRadius: P.Radius.base).strokeBorder(P.border))
            }
            .padding(.top, 24)
        } else if task.state == .waiting {
            Text(task.waitingBy == "you" ? "You moved this here." : "No reason is recorded for why this is waiting.")
                .font(.vBody)
                .foregroundStyle(P.textSecondary)
                .padding(.top, 24)
        }
    }
}

private struct AskLine: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let task: String
    let ask: Ask

    /// A Jira issue is answered in Jira: Vision only reads it.
    private var issue: URL? {
        guard ask.source == "jira", let url = ask.detail?.url.flatMap(URL.init(string:)), url.scheme == "https" || url.scheme == "http" else { return nil }
        return url
    }

    /// A merge request discussion is answered on the review screen.
    private var thread: (ref: String, discussion: String)? {
        guard ask.source == "gitlab", let ref = ask.detail?.ref, let discussion = ask.detail?.discussion else { return nil }
        return (ref, discussion)
    }

    private var meta: String {
        let ago = Rel.ago(ask.openedAt)
        var parts = [ago.isEmpty ? "" : ago == "now" ? "just now" : "\(ago) ago"]
        // A Slack ref is an id or a channel the sentence already names; a merge request's says where.
        if ask.source == "gitlab", let ref = ask.detail?.ref { parts.append(ref) }
        if let reason = ask.detail?.reason { parts.append(reason) }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func settle() {
        Task { await model.settleAsk(task, ask.id) }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Glyph(kind: ask.source, size: 16).padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(ask.sentence).font(.system(size: 14, weight: .medium)).textSelection(.enabled)
                if let excerpt = ask.detail?.excerpt, !excerpt.isEmpty {
                    Text("“\(Markdown.preview(excerpt))”").font(.vBody).foregroundStyle(P.textSecondary).lineLimit(3).textSelection(.enabled)
                }
                Text(meta).font(.vMeta).foregroundStyle(P.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 6) {
                if let thread {
                    Button("Not needed", action: settle).buttonStyle(QuietButtonStyle())
                    Button("Open thread") {
                        Task { await model.openReview(task: task, ref: thread.ref, discussion: thread.discussion) }
                    }
                    .buttonStyle(ActionButtonStyle())
                } else if let issue {
                    Button("Done", action: settle).buttonStyle(QuietButtonStyle())
                    Button("Open issue") { openURL(issue) }.buttonStyle(ActionButtonStyle())
                } else {
                    Button("Done", action: settle).buttonStyle(ActionButtonStyle())
                }
            }
            .fixedSize()
        }
        .padding(12)
    }
}
