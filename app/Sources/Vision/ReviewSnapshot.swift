import AppKit
import SwiftUI

// The review screen's keys, pressed as the keyboard sends them: J and K move between threads, except while a reply is
// being typed, where they are letters.

extension Snapshotter {
    static func reviewKeys(model: AppModel) async {
        func check(_ ok: Bool, _ what: String) { print("review keys: \(ok ? "ok" : "FAIL") \(what)") }
        let threads = MRReview.sample.threads
        guard threads.count > 2 else { return }
        model.review = .sample
        model.reviewThread = threads[1].id
        model.route = .review("T-6", MRReview.sample.ref)
        // Put far outside every screen: a view only takes key presses in a window that is on the screen list.
        let window = NSWindow(contentRect: CGRect(x: -4000, y: -4000, width: 1200, height: 760), styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: RootView().environment(model))
        window.contentView = host
        window.orderFrontRegardless()
        // A snapshot run never takes the keyboard from you, so the screen is told which window is typed in.
        ReviewView.keyboard = { window }
        defer {
            ReviewView.keyboard = { NSApp.keyWindow }
            window.orderOut(nil)
        }
        func settle() async { try? await Task.sleep(for: .milliseconds(600)) }
        await settle()
        // The reply box: the notes above it are text views too, which cannot be typed in.
        func find(in view: NSView) -> NSTextView? {
            (view as? NSTextView).flatMap { $0.isEditable ? $0 : nil } ?? view.subviews.lazy.compactMap { find(in: $0) }.first
        }
        func press(_ key: String, _ code: UInt16) {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                               context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code) else { return }
            window.sendEvent(event)
        }
        press("j", 38)
        await settle()
        check(model.reviewThread == threads[2].id, "J moves to the next thread")
        press("k", 40)
        await settle()
        check(model.reviewThread == threads[1].id, "K moves back")

        guard let editor = find(in: host), window.makeFirstResponder(editor) else {
            check(false, "the reply box could not be focused")
            return
        }
        for (key, code) in [("o", UInt16(31)), ("k", 40), ("j", 38)] { press(key, code) }
        await settle()
        check(model.reviewThread == threads[1].id && editor.string.hasSuffix("okj"), "typed into a reply, K and J are letters and the thread stays")

        press("\u{1B}", 53)
        await settle()
        press("j", 38)
        await settle()
        check(model.reviewThread == threads[2].id, "Escape leaves the reply box, and J moves again")
    }
}

// A merge request with a lot in it: twelve threads and a long conversation, to see how much of both is in view.

extension Snapshotter {
    static func reviewMany(to folder: URL, model: AppModel) async {
        func check(_ ok: Bool, _ what: String) { print("review: \(ok ? "ok" : "FAIL") \(what)") }
        let before = (model.review, model.reviewThread, model.route, model.reviewProblem)
        // A problem an earlier check left behind is not part of these pictures.
        model.reviewProblem = nil
        defer {
            (model.review, model.reviewThread, model.route, model.reviewProblem) = before
            ReviewView.rowPlaced = nil
        }

        let review = manyThreads()
        model.review = review
        model.reviewThread = review.threads[0].id
        model.route = .review("T-6", review.ref)

        func shown(width: CGFloat, height: CGFloat, appearance: NSAppearance.Name) async -> (NSWindow, NSView) {
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: appearance)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            let host = NSHostingView(rootView: RootView().environment(model))
            window.contentView = host
            window.setContentSize(CGSize(width: width, height: height))
            try? await Task.sleep(for: .milliseconds(1200))
            return (window, host)
        }
        // The reply box is the one text view that can be typed in.
        func box(in view: NSView) -> NSTextView? {
            (view as? NSTextView).flatMap { $0.isEditable ? $0 : nil } ?? view.subviews.lazy.compactMap { box(in: $0) }.first
        }

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let suffix = appearance == .aqua ? "light" : "dark"
            var rows: [Int: CGRect] = [:]
            ReviewView.rowPlaced = { rows[$0] = $1 }
            let (_, host) = await shown(width: 1200, height: 760, appearance: appearance)
            write(host.superview ?? host, to: folder.appendingPathComponent("review-many-\(suffix).png"))
            if appearance == .aqua {
                let fitting = rows.values.filter { $0.minY >= 0 && $0.maxY <= host.bounds.height }.count
                let tall = rows[0]?.height ?? 0
                check(fitting >= 10, "at 1200×760, \(fitting) of \(review.threads.count) thread rows fit, each \(Int(tall)) points high")
            }
            ReviewView.rowPlaced = nil

            // The whole of the same conversation.
            let (_, whole) = await shown(width: 1200, height: 1500, appearance: appearance)
            write(whole.superview ?? whole, to: folder.appendingPathComponent("review-many-whole-\(suffix).png"))

            // The smallest window, with the footer at its fullest.
            var approved = review
            approved.approved = true
            approved.url = "https://example.com/demo/payments/-/merge_requests/7"
            model.review = approved
            let (_, narrow) = await shown(width: 760, height: 560, appearance: appearance)
            write(narrow.superview ?? narrow, to: folder.appendingPathComponent("review-many-narrow-\(suffix).png"))
            // A thread that waits for a reply, where the row of actions is at its fullest.
            model.reviewThread = review.threads[1].id
            let (_, waiting) = await shown(width: 760, height: 560, appearance: appearance)
            write(waiting.superview ?? waiting, to: folder.appendingPathComponent("review-many-narrow-waiting-\(suffix).png"))
            model.review = review
            model.reviewThread = review.threads[0].id
        }

        // The reply box: its height with nothing in it, with a few lines, and with far more than it shows.
        var heights: [CGFloat] = []
        for words in ["", Array(repeating: "A line.", count: 6).joined(separator: "\n"), Array(repeating: "A line.", count: 60).joined(separator: "\n")] {
            var one = review
            one.threads[1].draft = words.isEmpty ? nil : MRDraft(text: words, by: "you", at: "")
            model.review = one
            model.reviewThread = one.threads[1].id
            let (_, host) = await shown(width: 1200, height: 760, appearance: .aqua)
            heights.append(box(in: host)?.enclosingScrollView?.frame.height ?? 0)
        }
        check(heights[0] >= 40 && heights[0] <= 64 && heights[1] > heights[0] + 30 && heights[2] > heights[1] && heights[2] <= 190,
              "the reply box starts at three lines and grows to a limit (\(heights.map { Int($0) }) points)")

        // Sentences that wrap, in paragraphs: the box must be tall enough that none of them is out of sight.
        let sentence = "The default stays at 30 minutes, so production is unchanged, and staging can set a shorter one in its own values file without a new build. "
        var wrapped = review
        wrapped.threads[1].draft = MRDraft(text: String(repeating: sentence, count: 2) + "\n\n" + sentence + "\n", by: "you", at: "")
        model.review = wrapped
        model.reviewThread = wrapped.threads[1].id
        let (_, host) = await shown(width: 1200, height: 760, appearance: .aqua)
        write(host.superview ?? host, to: folder.appendingPathComponent("review-many-long-reply-light.png"))
        let editor = box(in: host)
        let inside = editor?.frame.height ?? .infinity, outside = editor?.enclosingScrollView?.frame.height ?? 0
        check(inside <= outside + 1, "a reply of a few paragraphs shows whole (\(Int(inside)) of words in \(Int(outside)) points)")
    }

    private static func manyThreads() -> MRReview {
        let clock = ISO8601DateFormatter()
        clock.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func ago(_ minutes: Double) -> String { clock.string(from: .now.addingTimeInterval(-minutes * 60)) }
        var review = MRReview.sample
        let said: [(String, String)] = [
            ("You", "The TTL is hard-coded here. Should it come from config so staging can run a shorter one?"),
            ("Deniz", "Agreed, moved it into config in a3f9c1e."),
            ("Elif", "The default should stay at 30 minutes, or sessions in production get shorter."),
            ("Deniz", "It does:\n\n```go\ncfg.SessionTTL = env.Duration(\"SESSION_TTL\", 30*time.Minute)\n```"),
            ("You", "What happens with `SESSION_TTL=0`?"),
            ("Deniz", "The cache takes zero as **no expiry**. I added a check that refuses it."),
            ("Elif", "Please log the value at start, so we can see what each environment runs."),
            ("Deniz", "Logged next to the other limits."),
            ("Deniz", "Can you take another look?"),
        ]
        review.threads[0].notes = said.enumerated().map { index, note in
            MRNote(id: 100 + index, who: note.0, mine: note.0 == "You", body: note.1, at: ago(Double(200 - index * 20)))
        }
        review.threads[0].hunk[2].text = "    return s.cache.Set(key, v, s.cfg.SessionTTL) // from SESSION_TTL, 30 minutes unless the environment says otherwise, and never zero"
        let more: [(String, String, Int, String)] = [
            ("needs-reply", "internal/platform/configuration/environment_loader.go", 214, "Should a bad duration stop the start?"),
            ("replied", "cmd/server/main.go", 48, "Wired it in."),
            ("resolved", "deploy/values.yaml", 12, "Added the variable."),
            ("needs-reply", "session/middleware.go", 77, "This reads the old constant."),
            ("resolved", "README.md", 130, "Documented."),
            ("needs-reply", "session/metrics.go", 19, "Can we count expiries?"),
            ("set-aside", "go.mod", 5, "Dependency bumped."),
        ]
        review.threads += more.enumerated().map { index, thread in
            MRThread(id: "m\(index)", resolvable: true, resolved: thread.0 == "resolved", status: thread.0, file: thread.1, line: thread.2, hunk: [],
                     notes: [MRNote(id: 200 + index, who: thread.0 == "replied" ? "You" : "Elif", mine: thread.0 == "replied", body: thread.3, at: ago(Double(60 + index * 300)))], draft: nil)
        }
        return review
    }
}
