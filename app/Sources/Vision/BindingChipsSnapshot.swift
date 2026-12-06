import AppKit
import SwiftUI

// Checks of the binding chips' rules and clicks, and pictures of a task page with one of each. The addresses are on
// example.com; the opener and the clipboard are stand-ins, so no browser opens and your clipboard is left alone.

extension Snapshotter {
    static func bindingChips(to folder: URL, model: AppModel) async {
        let open = BindingChip.open
        let board = BindingChip.board
        var opened: [URL] = []
        BindingChip.open = { opened.append($0) }
        BindingChip.board = .withUniqueName()
        defer {
            BindingChip.board.releaseGlobally()
            BindingChip.open = open
            BindingChip.board = board
        }
        bindingChipRules()
        await bindingChipPictures(to: folder, model: model)
        await bindingChipClicks(opened: { opened })
    }

    private static func chipCheck(_ ok: Bool, _ what: String) { print("binding chips: \(ok ? "ok" : "FAIL") \(what)") }

    private static func bound(_ kind: String, _ ref: String, _ label: String, _ url: String? = nil) -> Binding {
        Binding(kind: BindingKind(rawValue: kind), ref: ref, label: label, url: url)
    }

    private static let longRef = "payments/platform/webhook-dispatcher!479"

    /// One of each kind, short and very long, with and without an address.
    private static let chipSamples: [Binding] = [
        bound("jira", "SAS-5555", "In Review", "https://example.com/browse/SAS-5555"),
        bound("gitlab", "pay/api!482", "open", "https://example.com/pay/api/-/merge_requests/482"),
        bound("gitlab", longRef, "open · pipeline failed on integration tests", "https://example.com/mr/479"),
        bound("slack", "C0THREAD99:1700000000.000100", "#payments-engineering-incident-response thread, always", "https://example.com/archives/C0THREAD99/p1700000000000100"),
        bound("session", "review PAY-1312", "pi"),
        bound("jira", "PLATFORMINFRASTRUCTURE-104512", "Waiting for the security team to sign off", "https://example.com/browse/X-1"),
        bound("jira", "PAY-1400", "To Do"),
        bound("slack", "#incidents", "channel, when related"),
        bound("github", "someone/a-very-long-repository-name#1234", "open", "https://example.com/pull/1234"),
        bound("session", "a session with a very long name that is gone", "opencode"),
    ]

    private static func bindingChipRules() {
        let cut = BindingFace.middle(longRef, limit: 12)
        chipCheck(cut.count == 12 && cut.hasPrefix("payme") && cut.hasSuffix("!479") && cut.contains("…"), "a long ref loses its middle and keeps its number (\(cut))")
        chipCheck(BindingFace.middle("SAS-5555", limit: 12) == "SAS-5555" && BindingFace.middle("!482", limit: 4) == "!482", "a ref that fits is left whole")
        let long = BindingFace(binding: chipSamples[2], shares: true)
        chipCheck(long.ref == cut && long.words == chipSamples[2].label && long.full == "\(longRef) · \(chipSamples[2].label)", "the tooltip and VoiceOver get the whole ref and label")
        chipCheck(
            BindingFace(binding: chipSamples[4], shares: true).ref == "review PAY-1312" && BindingFace(binding: bound("slack", "#payments-eng", "thread, always")).ref == "#payments-eng",
            "short words, or no second button, leave a longer ref its room"
        )
        let thread = BindingFace(binding: chipSamples[3])
        chipCheck(thread.ref == nil && thread.words == chipSamples[3].label && thread.full == chipSamples[3].label, "a Slack thread is called by its name, not its numbers")

        let kinds = ["jira", "gitlab", "slack", "session", "github", ""].map { PlatformColor(kind: $0) }
        chipCheck(kinds == [.jira, .gitlab, .slack, .neutral, .neutral, .neutral], "each platform has its colour; a session and an unknown kind are neutral")
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            var inks: Set<String> = []
            var lowest = 21.0
            NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
                for platform in PlatformColor.allCases {
                    inks.insert("\(NSColor(platform.ink).usingColorSpace(.sRGB)!)")
                    let ground = blend(NSColor(platform.hoverFill), over: NSColor(P.bg))
                    // The label is the faintest words on a chip that can be pressed.
                    lowest = min(lowest, contrast(blend(NSColor(P.text).withAlphaComponent(0.75), over: ground), ground))
                }
            }
            chipCheck(inks.count == PlatformColor.allCases.count && lowest >= 4.5, "the colours differ and words read on them in \(appearance == .aqua ? "light" : "dark") (lowest contrast \(String(format: "%.1f", lowest)))")
        }

        func page(_ url: String?, _ kind: String = "jira") -> URL? { BindingFace(binding: bound(kind, "X-1", "", url)).page }
        chipCheck(page("https://example.com/browse/X-1") != nil && page("http://127.0.0.1:8080/browse/X-1") != nil, "a web address opens")
        let refused = ["javascript:alert(1)", "file:///etc/passwd", "vision://task/T-1", "slack://open", "https:", "example.com/x", ""]
        chipCheck(refused.allSatisfy { page($0) == nil } && page(nil) == nil && page("https://example.com", "session") == nil, "nothing else does, and a session has no page")

        let why = { (kind: String, ref: String, url: String?, connected: Set<String>) in BindingFace(binding: bound(kind, ref, "", url)).why(connected: connected) }
        chipCheck(
            why("jira", "X-1", nil, []) == "No page yet. Connect Jira in Settings." && why("jira", "X-1", nil, ["jira"]) == "No page known yet."
                && why("gitlab", "!482", nil, ["gitlab"]) == "No page. Bind it again from its link." && why("session", "a", nil, []) == "A session has no web page."
                && why("github", "a#1", nil, []) == "No web page for this." && why("jira", "X-1", "file:///x", []) == "Its address is not a web page."
                && why("jira", "X-1", "https://example.com", []) == nil,
            "a chip without a page says why"
        )

        let sizes = chipSamples.flatMap { binding in
            [NSHostingView(rootView: BindingChip(binding: binding)).fittingSize, NSHostingView(rootView: BindingChip(binding: binding, review: {})).fittingSize,
             NSHostingView(rootView: BindingChip(binding: binding, prompt: {})).fittingSize]
        }
        chipCheck(sizes.allSatisfy { $0 == CGSize(width: BindingChip.width, height: BindingChip.height) }, "every chip is \(Int(BindingChip.width)) by \(Int(BindingChip.height)), whatever it says")

        let link = URL(string: "https://example.com/browse/SAS-5555")!
        BindingChip.copy(link)
        chipCheck(BindingChip.board.string(forType: .string) == link.absoluteString, "Copy link puts the address on the clipboard")
    }

    private static func blend(_ top: NSColor, over bottom: NSColor) -> NSColor {
        let above = top.usingColorSpace(.sRGB)!
        return bottom.usingColorSpace(.sRGB)!.blended(withFraction: above.alphaComponent, of: above.withAlphaComponent(1))!
    }

    /// The WCAG contrast ratio of two opaque colours.
    private static func contrast(_ one: NSColor, _ other: NSColor) -> Double {
        func light(_ color: NSColor) -> Double {
            let linear = [color.redComponent, color.greenComponent, color.blueComponent].map { part in
                part <= 0.04045 ? Double(part) / 12.92 : pow((Double(part) + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
        }
        let pair = [light(one), light(other)].sorted()
        return (pair[1] + 0.05) / (pair[0] + 0.05)
    }

    private static func bindingChipPictures(to folder: URL, model: AppModel) async {
        await model.createTask("Binding chips")
        let connected = model.toolsConnected
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let suffix = appearance == .aqua ? "light" : "dark"
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1200, height: 760), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: appearance)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            let host = NSHostingView(rootView: RootView().environment(model))
            window.contentView = host
            window.setContentSize(CGSize(width: 1200, height: 760))
            try? await Task.sleep(for: .milliseconds(600))
            // Set on the page only: GitLab counts as connected, and one session as able to take a prompt.
            model.toolsConnected.insert("gitlab")
            model.sessions = [AgentSession(tool: "pi", id: "chips", name: "review PAY-1312", cwd: "/Users/you/work", lastActivityAt: "", state: "waiting", role: nil, issue: nil, taskId: nil)]
            model.piLink = PiLink(available: true, installed: true, outdated: false, path: "", connected: ["chips"], messages: [])
            model.current?.bindings = chipSamples
            try? await Task.sleep(for: .milliseconds(700))
            write(host.superview ?? host, to: folder.appendingPathComponent("binding-chips-\(suffix).png"))
        }
        model.toolsConnected = connected
        model.route = .home
    }

    /// Real clicks, in a window far outside every screen.
    private static func bindingChipClicks(opened: () -> [URL]) async {
        var ran: [String] = []
        let linked = chipSamples[0]
        let chips = VStack(alignment: .leading, spacing: 10) {
            BindingChip(binding: linked)
            BindingChip(binding: chipSamples[1], review: { ran.append("threads") })
            BindingChip(binding: chipSamples[4], prompt: { ran.append("prompt") })
            BindingChip(binding: chipSamples[6])
        }
        .frame(width: 300, height: 200, alignment: .topLeading)
        let window = NSWindow(contentRect: CGRect(x: -4000, y: -4000, width: 300, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: chips)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        try? await Task.sleep(for: .milliseconds(500))

        /// A click in the chip in row `row`, `x` points from its left edge.
        func click(_ row: Int, _ x: CGFloat) async {
            let y = CGFloat(row) * (BindingChip.height + 10) + BindingChip.height / 2
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: kind, location: CGPoint(x: x, y: 200 - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
            try? await Task.sleep(for: .milliseconds(400))
        }
        // A window's first click is not always passed on, so one lands on nothing first.
        await click(4, 280)
        chipCheck(opened().isEmpty && ran.isEmpty, "nothing opens until a chip is clicked")
        await click(0, 60)
        chipCheck(opened().map(\.absoluteString) == [linked.url!] && ran.isEmpty, "a click on a chip opens its own address")
        await click(1, 60)
        chipCheck(opened().last?.absoluteString == chipSamples[1].url && opened().count == 2 && ran.isEmpty, "so does the body of one that has threads")
        await click(1, BindingChip.width - 24)
        chipCheck(ran == ["threads"] && opened().count == 2, "Threads, at its end, opens the review and no page")
        await click(2, 60)
        await click(2, BindingChip.width - 24)
        chipCheck(ran == ["threads", "prompt", "prompt"] && opened().count == 2, "a connected session's chip and its Prompt both open the prompt box")
        await click(3, 60)
        chipCheck(ran.count == 3 && opened().count == 2, "a chip with no address does nothing")
    }
}
