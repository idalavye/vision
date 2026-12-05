import AppKit
import SwiftUI

/// What a binding's chip says, and what pressing it can do. Kept apart from the view so that the rules can be checked.
struct BindingFace {
    let binding: Binding
    /// A second button at the end takes some of the room.
    var shares = false

    /// The thing's own page: only an address the core gave, and only one that may be opened. A session has none.
    var page: URL? {
        binding.kind == .session ? nil : Markdown.safe(binding.url.flatMap { URL(string: $0) })
    }

    /// A Slack thread's ref is only numbers, so its chip says its name and nothing else.
    private var named: Bool { binding.isOpaque && !binding.label.isEmpty }

    /// The reference, set in mono. It is cut in the middle, because both its start and its number tell it apart. Short
    /// words after it leave it more room.
    var ref: String? {
        named ? nil : Self.middle(binding.ref, limit: binding.label.isEmpty ? 22 : max(shares ? 12 : 15, 18 - binding.label.count))
    }

    /// The words after the reference. The view cuts them at the end when they do not fit.
    var words: String { binding.label }

    /// Everything the chip may have cut, for the tooltip and for VoiceOver.
    var full: String {
        named ? binding.label : [binding.ref, binding.label].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Why pressing the chip cannot open a page, in a few words; nil when it can. `connected` is the tools set up.
    func why(connected: Set<String>) -> String? {
        guard page == nil else { return nil }
        if binding.kind == .session { return "A session has no web page." }
        if binding.url != nil { return "Its address is not a web page." }
        let names = ["jira": "Jira", "gitlab": "GitLab", "slack": "Slack"]
        guard let name = names[binding.kind.rawValue] else { return "No web page for this." }
        if binding.kind == .gitlab && !binding.ref.contains("/") { return "No page. Bind it again from its link." }
        return connected.contains(binding.kind.rawValue) ? "No page known yet." : "No page yet. Connect \(name) in Settings."
    }

    /// `text` in at most `limit` characters, with the middle left out.
    static func middle(_ text: String, limit: Int) -> String {
        guard text.count > limit, limit > 1 else { return text }
        let kept = limit - 1
        return "\(text.prefix(kept / 2))…\(text.suffix(kept - kept / 2))"
    }
}

/// One thing a task follows: a chip of one size in its platform's colour. Pressing it opens the thing's own page. What
/// the app itself does with it (review threads, send a prompt) is a second, smaller button at its end.
struct BindingChip: View {
    static let width: CGFloat = 232
    static let height: CGFloat = 30

    /// How a page is opened, and where a copied link goes. A check puts its own here.
    static var open: (URL) -> Void = { NSWorkspace.shared.open($0) }
    static var board = NSPasteboard.general

    let binding: Binding
    /// The tools set up, to say why a chip has no page.
    var connected: Set<String> = []
    /// Opens the in-app review, for a merge request that can be reviewed.
    var review: (() -> Void)?
    /// Opens or closes the prompt box, for a connected session.
    var prompt: (() -> Void)?

    @State private var hovering = false

    private var face: BindingFace { BindingFace(binding: binding, shares: action != nil) }
    private var platform: PlatformColor { PlatformColor(kind: binding.kind.rawValue) }

    /// What pressing the chip itself does. A session has no page, so there it opens the prompt box.
    private var press: (() -> Void)? {
        if let page = face.page { return { Self.open(page) } }
        return binding.kind == .session ? prompt : nil
    }

    private var action: (title: String, spoken: String, run: () -> Void)? {
        if let review { return ("Threads", "Open the threads of \(binding.ref)", review) }
        if let prompt { return ("Prompt", "Send a prompt to \(binding.ref)", prompt) }
        return nil
    }

    var body: some View {
        // A chip that does nothing when pressed is drawn a little fainter.
        let quiet = press == nil
        HStack(spacing: 0) {
            main
            if let action {
                Rectangle().fill(platform.border).frame(width: 1, height: 16)
                Button(action: action.run) {
                    Text(action.title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(P.primary)
                        .fixedSize()
                        .padding(.leading, 8)
                        .padding(.trailing, 11)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .help(action.spoken)
                .accessibilityLabel(action.spoken)
            }
        }
        .frame(width: Self.width, height: Self.height)
        .background(quiet ? platform.faintFill : hovering ? platform.hoverFill : platform.fill, in: Capsule())
        .overlay(Capsule().strokeBorder(quiet ? platform.faintBorder : platform.border))
        .clipShape(Capsule())
        .contextMenu {
            if let page = face.page {
                Button("Open in browser") { Self.open(page) }
                Button("Copy link") { Self.copy(page) }
            }
            if let review { Button("Open threads", action: review) }
            if let prompt { Button("Send a prompt", action: prompt) }
        }
    }

    static func copy(_ page: URL) {
        board.clearContents()
        board.setString(page.absoluteString, forType: .string)
    }

    @ViewBuilder private var main: some View {
        let why = face.why(connected: connected)
        let tooltip = [face.full, why].compactMap { $0 }.joined(separator: "\n")
        if let press {
            Button(action: press) { content(quiet: false) }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .onHover { hovering = $0 }
                .help(tooltip)
                .accessibilityLabel(face.full)
                .accessibilityHint(face.page != nil ? "Opens in your browser" : "Opens the prompt box")
        } else {
            content(quiet: true)
                .help(tooltip)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(face.full)
                .accessibilityHint(why ?? "")
        }
    }

    private func content(quiet: Bool) -> some View {
        HStack(spacing: 6) {
            Glyph(kind: binding.kind.rawValue, size: 14).foregroundStyle(platform.ink).opacity(quiet ? 0.65 : 1)
            if let ref = face.ref {
                Text(ref).font(.vMono).foregroundStyle(quiet ? P.text.opacity(0.75) : P.text).lineLimit(1).fixedSize()
                Text(face.words).font(.vMeta).foregroundStyle(P.text.opacity(quiet ? 0.6 : 0.75)).lineLimit(1).truncationMode(.tail)
            } else {
                Text(face.words).font(.vMeta).foregroundStyle(quiet ? P.text.opacity(0.75) : P.text).lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 11)
        .padding(.trailing, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
    }
}
