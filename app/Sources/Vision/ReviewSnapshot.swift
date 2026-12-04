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
