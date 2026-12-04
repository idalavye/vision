import AppKit
import SwiftUI

// Checks of the Markdown rules and pictures of a review note and a chat answer that use every construct. The words are
// made up; the addresses are on example.com and nothing asks for them.

extension Snapshotter {
    static func markdown(to folder: URL, model: AppModel) async {
        markdownRules()
        await markdownScreens(to: folder, model: model)
        await markdownInAWindow(model: model)
    }

    private static let everything = """
    ## What was checked

    **Bold**, *italic*, ***both***, ~~struck~~, `inline_code(SAS-7864)` and a [link to the docs](https://example.com/docs). \
    References such as SAS-7864, T-6 and !482 stand out; @deniz and #45 stay as written. :tada: :not_a_known_one:
    A second line of the same paragraph, with a bare address https://example.com/a_b and an image ![the diagram](https://example.com/d.png).

    - A bullet with a longer line, so that you can see where a wrapped line starts again under the words above it and not under the dot
    - Another
      - Nested once
        1. Numbered inside
        2. And again
    - [x] A task that is done
    - [ ] A task that is not

    3. Starts at three
    4. Four, with code under it:
       ```go
       return s.cache.Set(key, v, s.cfg.SessionTTL)
       ```

    > A quote, which can hold **bold** and
    > - a list
    >
    > > and a quote within it.

    ```swift
    func withUpdatedContent(_ content: Brief, aiSources: [AiSource]? = nil) -> Brief { Brief(content: content, aiSources: aiSources ?? self.aiSources) } // long enough to scroll sideways
    let kept = true
    ```

    ---

    | Field | Rule | Status |
    |:------|:----:|-------:|
    | `title` | up to 120 characters | ✅ |
    | `aiSources` | no limit, see SAS-7864 | :warning: |
    """

    private static let bot = """
    <!-- reviewer-bot: summary -->
    ### Review summary

    Two things to look at before merging.

    <details>
    <summary><b>Acceptance criteria</b> (4 of 5)</summary>

    | Criterion | Result |
    | --- | --- |
    | AC-1 create validation | passed |
    | AC-5 invalid enum 400 | **not met** |

    </details>

    <details><summary>Files looked at</summary>
    <table>
      <tr><th>File</th><th>Notes</th></tr>
      <tr><td><code>common/Brief.ts</code></td><td>shared &amp; tested</td></tr>
      <tr><td><a href="https://example.com/f">request.ts</a></td><td><sub>no limit</sub></td></tr>
    </table>
    </details>

    <img src="https://example.com/badge.png" alt="coverage"> and <script>alert("never run")</script> stay as text.
    """

    private static func markdownRules() {
        func check(_ passed: Bool, _ what: String) { print("markdown: \(passed ? "ok" : "FAIL") \(what)") }
        func read(_ text: String) -> [MDBlock] { Markdown.parse(text) }
        func words(_ text: String) -> String { Markdown.inline(text).map(\.text).joined() }
        func links(_ text: String) -> [String] { Markdown.inline(text).compactMap { $0.link?.absoluteString } }
        func run(_ text: String, _ word: String) -> MDRun? { Markdown.inline(text).first { $0.text == word } }

        let marks = "**b** *i* ~~s~~ `c`"
        check(run(marks, "b")?.bold == true && run(marks, "i")?.italic == true && run(marks, "s")?.strike == true && run(marks, "c")?.code == true && words(marks) == "b i s c",
              "bold, italic, struck and code")
        check(links("[docs](https://example.com/d) http://example.com/e") == ["https://example.com/d", "http://example.com/e"], "links, written out or bare")
        check(read("one\ntwo\n\nthree") == [.paragraph("one\ntwo"), .paragraph("three")], "paragraphs keep their lines")
        check(read("# A\n### B ###\nC\n---\n#45 is open") == [.heading(1, "A"), .heading(3, "B"), .heading(2, "C"), .paragraph("#45 is open")], "headings, and a number is not one")
        func item(_ text: String, _ number: Int? = nil, checked: Bool? = nil, under: [MDBlock] = []) -> MDItem {
            MDItem(number: number, checked: checked, blocks: [.paragraph(text)] + under)
        }
        check(read("- a\n  - b\n    1. c\n- d") == [.list([item("a", under: [.list([item("b", under: [.list([item("c", 1)])])])]), item("d")])], "lists nest")
        check(read("3. a\n\n4. b") == [.list([item("a", 3), item("b", 4)])], "a numbered list keeps its start across blank lines")
        check(read("- [x] done\n- [ ] not") == [.list([item("done", checked: true), item("not", checked: false)])], "task lists")
        check(read("> a\nb\n> > c") == [.quote([.paragraph("a\nb"), .quote([.paragraph("c")])])], "quotes, nested and wrapped")
        check(read("```go\n**x** <!-- kept -->\n\n```\nafter") == [.code(language: "go", text: "**x** <!-- kept -->\n"), .paragraph("after")], "a fence keeps its text as written")
        check(read("- a:\n  ```\n  b\n  ```") == [.list([item("a:", under: [.code(language: "", text: "b")])])], "a fence inside a list")
        check(read("a\n\n---\n\n***") == [.paragraph("a"), .rule, .rule], "rules")
        check(read("| a | b |\n|:-:|--:|\n| x \\| y |\n| 1 | 2 | 3 |") == [.table(MDTable(header: ["a", "b"], align: [.center, .right], rows: [["x | y", ""], ["1", "2"]]))], "tables")
        check(read("a | b\nc") == [.paragraph("a | b\nc")], "bars alone make no table")

        check(read("<!-- a -->\nx <!-- b\nc --> y\n`<!-- d -->`") == [.paragraph("x \ny\n`<!-- d -->`")], "comments are hidden, except in code")
        check(read("see <!-- never closed\nmore") == [.paragraph("see <!-- never closed\nmore")], "an unfinished comment hides nothing")
        check(read("<details open>\n<summary><b>More</b></summary>\n\n  - a\n</details>\nafter") == [.details(summary: "**More**", blocks: [.list([item("a")])]), .paragraph("after")], "details and summary")
        check(read("<details><summary>S</summary>body</details> tail") == [.details(summary: "S", blocks: [.paragraph("body")]), .paragraph("tail")], "details on one line, with words after it")
        check(read("<details>\n<details>\nx\n</details>\n</details>") == [.details(summary: "Details", blocks: [.details(summary: "Details", blocks: [.paragraph("x")])])], "details within details")
        check(read("<table>\n<tr><th>a</th></tr>\n<tr><td><code>b</code><br>c &amp; d</td></tr>\n</table>") == [.table(MDTable(header: ["a"], align: [.left], rows: [["`b`\nc &amp; d"]]))]
              && words("c &amp; d") == "c & d", "a plain HTML table")
        check(read("<table>\n<tr><td colspan=\"2\">a</td></tr>\n<tr><td>b</td><td>c</td></tr>\n</table>") == [.plain("a\nb  c")], "a table with spans is shown as its words")

        // Unfinished, as a text that is still being written.
        check(words("so **half") == "so **half" && words("so `half") == "so `half" && words("[half](https://") == "[half](https://", "unfinished marks stay as written")
        check(read("a\n```\nb\n\n") == [.paragraph("a"), .code(language: "", text: "b")], "an unfinished fence holds the rest")
        check(read("a\n-") == [.paragraph("a\n-")], "a list marker being typed does not turn the line above into a heading")
        check(!read("<details>\n<summary>S</summary>\nx").contains { if case .details = $0 { true } else { false } }, "unfinished details stay as text")
        let whole = everything + "\n\n" + bot
        check((0...whole.count).allSatisfy { count in
            let part = String(whole.prefix(count))
            return !Markdown.parse(part).isEmpty || part.allSatisfy(\.isWhitespace) || "<!-- reviewer-bot: summary -->".hasPrefix(part)
        }, "every beginning of a long text can be read")

        // Hostile.
        let hostile = ["[a](javascript:alert(1))", "[a](file:///etc/passwd)", "[a](vision://x)", "<javascript:alert(1)>", "[a](data:text/html,x)", "[a](//example.com)",
                       "[a](/uploads/x.png)", "![a](file:///etc/hosts)", "<mailto:a@example.com>", "[a](JaVaScRiPt:alert(1))"]
        check(hostile.allSatisfy { links($0).isEmpty }, "only http and https addresses are links")
        let image = Markdown.inline("![chart](https://example.com/c.png) ![](https://example.com/e.png)")
        check(image.map(\.text) == ["chart", " ", "image"] && image.compactMap(\.link).count == 2, "a picture is its words and a link to it, never fetched")
        let script = "<script>alert(1)</script>\n<img src=x onerror=alert(1)>\n<iframe src=\"https://example.com\"></iframe>"
        check(read(script) == [.paragraph(script)] && words(script) == script, "other HTML is shown as text")
        check(run("`SAS-1 :tada: **x**`", "SAS-1 :tada: **x**")?.code == true && words(":tada: :nope: a:+1:") == "🎉 :nope: a👍", "known emoji, and none in code")
        let wide = "|" + String(repeating: "h|", count: 40) + "\n|" + String(repeating: "-|", count: 40) + "\n"
        let long = "| a | b |\n|---|---|\n" + String(repeating: "| 1 | 2 |\n", count: 5_000)
        func isCode(_ blocks: [MDBlock]) -> Bool { if case .code(language: "table", _) = blocks.first { blocks.count == 1 } else { false } }
        check(isCode(read(wide)) && isCode(read(long)), "a huge table is shown as its source")
        func depth(_ blocks: [MDBlock]) -> Int {
            blocks.map { block in
                switch block {
                case .quote(let inner), .details(_, let inner): 1 + depth(inner)
                case .list(let items): 1 + (items.map { depth($0.blocks) }.max() ?? 0)
                default: 0
                }
            }.max() ?? 0
        }
        let quotes = String(repeating: ">", count: 5_000) + " deep"
        let lists = (0..<60).map { String(repeating: "  ", count: $0) + "- level \($0)" }.joined(separator: "\n")
        let folds = String(repeating: "<details>\n", count: 60) + String(repeating: "</details>\n", count: 60)
        check([quotes, lists, folds].allSatisfy { depth(read($0)) == Markdown.deepest }, "nesting stops at \(Markdown.deepest) deep")
        let started = Date.now
        for text in [String(repeating: "<details>\n", count: 8_000), String(repeating: "<table>\n", count: 8_000), String(repeating: "a <!-- ", count: 8_000),
                     String(repeating: "[", count: 20_000), String(repeating: "**a ", count: 5_000), long] {
            _ = Markdown.parse(text).map { if case .paragraph(let inner) = $0 { _ = Markdown.inline(inner) } }
        }
        let took = Date.now.timeIntervalSince(started)
        check(took < 5, "long and broken texts are read quickly (\(String(format: "%.2f", took)) s)")
        let huge = String(repeating: "a", count: Markdown.longest + 1)
        check(read(huge) == [.plain(huge)], "an endless text is shown as written")

        check(Markdown.preview("**Nelere bakıldı:** `x` and [d](https://example.com)\n\n- one\n- two") == "Nelere bakıldı: x and d one two", "a preview has no marks")
        check(Markdown.preview("“#### (Reviewer) <details><summary>**cut sho…”") == "“(Reviewer) cut sho…”", "a quoted, cut preview has none either")
        check(Markdown.preview("<!-- bot -->\n2 * 3 and snake_case_name, SAS-1, Array<T>") == "2 * 3 and snake_case_name, SAS-1, Array<T>", "a preview leaves ordinary words alone")

        let first = MarkdownRender.segments(everything, MarkdownStyle()), second = MarkdownRender.segments(everything, MarkdownStyle())
        if case .words(let a) = first.first?.kind, case .words(let b) = second.first?.kind {
            check(a === b, "a text is read once, not on every redraw")
            let set = a.string as NSString
            func at(_ word: String, _ key: NSAttributedString.Key) -> Any? {
                let found = set.range(of: word)
                return found.location == NSNotFound ? nil : a.attribute(key, at: found.location, effectiveRange: nil)
            }
            func mono(_ word: String) -> Bool { (at(word, .font) as? NSFont)?.isFixedPitch == true }
            check(mono("SAS-7864, T-6") && at("SAS-7864, T-6", .backgroundColor) != nil && !mono("References"), "references are highlighted in ordinary words")
            let code = set.range(of: "inline_code(SAS-7864)")
            var span = NSRange()
            _ = a.attribute(.font, at: code.location, effectiveRange: &span)
            check(span == code, "and not inside code")
            check(at("link to the docs", .toolTip) as? String == "https://example.com/docs", "a link shows its address on hover")
            check(a.string.contains("What was checked") && a.string.contains("A task that is not"), "one selection runs from the heading through the lists")
        } else {
            check(false, "the first stretch of a message is words")
        }
    }

    private static func markdownScreens(to folder: URL, model: AppModel) async {
        let chatBefore = model.chat
        let reviewBefore = model.review
        defer {
            model.chat = chatBefore
            model.review = reviewBefore
        }
        var review = MRReview.sample
        review.threads[0].notes = [
            MRNote(id: 1, who: "Deniz", mine: false, body: everything, at: ""),
            MRNote(id: 2, who: "Review bot", mine: false, body: bot, at: ""),
        ]
        review.threads[0].draft = nil
        model.review = review
        model.reviewThread = review.threads[0].id
        model.chat = [
            ChatMessage(role: .user, text: "Can you check `aiSources` for **SAS-7864**?\n\n- limits\n- the legacy read"),
            ChatMessage(role: .assistant, text: everything),
            ChatMessage(role: .user, text: "Thanks"),
            ChatMessage(role: .assistant, text: "Still writing: **this is not closed, and\n\n```ts\nconst half = "),
        ]

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let suffix = appearance == .aqua ? "light" : "dark"
            for (name, route, open, width, height) in [
                ("review", AppModel.Route.review("T-6", review.ref), false, 1200.0, 1600.0), ("review-open", .review("T-6", review.ref), true, 1200, 1900),
                ("chat", .chat, false, 1200, 1500), ("review-narrow", .review("T-6", review.ref), true, 760, 1900), ("chat-narrow", .chat, false, 760, 1700),
            ] {
                model.route = route
                let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: appearance)
                window.titlebarAppearsTransparent = true
                window.titleVisibility = .hidden
                let host = NSHostingView(rootView: RootView().environment(model).environment(\.markdownDetailsOpen, open))
                window.contentView = host
                window.setContentSize(CGSize(width: width, height: height))
                try? await Task.sleep(for: .milliseconds(1200))
                write(host.superview ?? host, to: folder.appendingPathComponent("markdown-\(name)-\(suffix).png"))
            }
        }
        model.route = .home

        // A task's flow: an answer at length, a session's message, and a quoted comment on one line.
        if let task = model.tasks.first {
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                let suffix = appearance == .aqua ? "light" : "dark"
                await model.open(task.id)
                if var shown = model.current {
                    shown.flow = [
                        FlowEvent(id: 9101, kind: "Comment", source: "gitlab", who: "Deniz", text: "“**Nelere bakıldı:** `BriefAiSourcesRequest` and SAS-7864”", at: ""),
                        FlowEvent(id: 9102, kind: "Answer", source: "vision", who: "Vision", text: "The limit is **missing**:\n\n1. `title` has one\n2. `aiSources` has none", at: ""),
                        FlowEvent(id: 9103, kind: "Message", source: "session", who: "PAY-1287 · pi", text: "Tests pass. Nothing is `committed` yet.", at: ""),
                    ]
                    shown.asks = []
                    model.current = shown
                }
                let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1200, height: 900), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: appearance)
                window.titlebarAppearsTransparent = true
                window.titleVisibility = .hidden
                let host = NSHostingView(rootView: RootView().environment(model))
                window.contentView = host
                window.setContentSize(CGSize(width: 1200, height: 900))
                try? await Task.sleep(for: .milliseconds(900))
                write(host.superview ?? host, to: folder.appendingPathComponent("markdown-task-\(suffix).png"))
                model.route = .home
            }
        }
    }

    /// Clicking a link, copying and the review's keys, in a window far outside every screen.
    private static func markdownInAWindow(model: AppModel) async {
        func check(_ passed: Bool, _ what: String) { print("markdown: \(passed ? "ok" : "FAIL") \(what)") }
        let reviewBefore = model.review
        defer { model.review = reviewBefore }
        var review = MRReview.sample
        review.threads[1].notes = [MRNote(id: 3, who: "Deniz", mine: false, body: "See [the docs](https://example.com/docs).\n\n```\ncopy me\n```", at: "")]
        model.review = review
        model.reviewThread = review.threads[1].id
        model.route = .review("T-6", review.ref)
        let window = NSWindow(contentRect: CGRect(x: -4000, y: -4000, width: 1200, height: 760), styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: RootView().environment(model))
        window.contentView = host
        window.orderFrontRegardless()
        ReviewView.keyboard = { window }
        let opener = MarkdownTextView.open
        var opened: [URL] = []
        MarkdownTextView.open = { opened.append($0) }
        defer {
            ReviewView.keyboard = { NSApp.keyWindow }
            MarkdownTextView.open = opener
            window.orderOut(nil)
            model.route = .home
        }
        func settle() async { try? await Task.sleep(for: .milliseconds(700)) }
        await settle()

        func texts(_ view: NSView) -> [MarkdownTextView] { ((view as? MarkdownTextView).map { [$0] } ?? []) + view.subviews.flatMap(texts) }
        guard let text = texts(host).first(where: { $0.string.contains("the docs") }) else { return check(false, "the note's text was not found") }
        check(!text.isEditable && text.isSelectable && text.frame.height > 10 && text.frame.width > 100, "a note can be selected and not edited")

        let place = (text.string as NSString).range(of: "the docs").location
        text.clicked(onLink: URL(string: "https://example.com/docs")!, at: place)
        text.clicked(onLink: URL(string: "javascript:alert(1)")!, at: place)
        text.clicked(onLink: URL(fileURLWithPath: "/etc/hosts"), at: place)
        check(opened.map(\.absoluteString) == ["https://example.com/docs"], "a click opens a web address and nothing else")

        let board = NSPasteboard.withUniqueName()
        text.selectAll(nil)
        // As Command-C does, to a clipboard of the check's own.
        let wrote = text.writeSelection(to: board, types: text.writablePasteboardTypes)
        check(wrote && board.string(forType: .string)?.contains("See the docs.") == true, "selected words are copied without marks")
        let clipboard = MarkdownClipboard.board
        MarkdownClipboard.board = board
        MarkdownClipboard.copy("copy me")
        MarkdownClipboard.board = clipboard
        check(board.string(forType: .string) == "copy me", "a code block's text is copied")
        board.releaseGlobally()

        guard window.makeFirstResponder(text), let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "j", charactersIgnoringModifiers: "j", isARepeat: false, keyCode: 38
        ) else { return check(false, "the note's text could not be focused") }
        window.sendEvent(event)
        await settle()
        check(model.reviewThread == review.threads[2].id, "with a note's text selected, J still moves to the next thread")
    }
}
