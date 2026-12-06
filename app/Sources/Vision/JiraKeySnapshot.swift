import AppKit
import SwiftUI

/// The pictures and checks of tasks' Jira keys, in a snapshot run's throwaway core with no tool connected.
extension Snapshotter {
    static func jiraKeys(to folder: URL, model: AppModel) async {
        func check(_ ok: Bool, _ what: String) { print("jira key: \(ok ? "ok" : "FAIL") \(what)") }

        let connectedBefore = model.toolsConnected
        defer { model.toolsConnected = connectedBefore }
        model.toolsConnected = []
        await model.refresh()

        // One whose key no other task has; the checks above may have made a second task for an issue.
        guard let keyed = model.tasks.first(where: { task in task.key.hasPrefix("PAY-") && model.tasks.filter { $0.key == task.key }.count == 1 }) else {
            check(false, "a sample task goes by its issue's key")
            return
        }
        check(keyed.key != keyed.id && keyed.bindings.first { $0.kind == .jira }?.ref == keyed.key, "a task with a Jira issue goes by its key")
        await model.createTask("Write the on-call notes")
        guard let plain = model.current else {
            check(false, "a task without a key is created")
            return
        }
        check(plain.key == plain.id && model.key(of: plain.id) == plain.id && model.key(of: keyed.id) == keyed.key && model.key(of: "T-999999") == "T-999999", "without one it goes by its id, wherever only the id is at hand")
        check(model.name(of: .task(keyed.id)) == keyed.key && model.name(of: .review(keyed.id, "!1")) == "\(keyed.key) threads", "“Back to” names a task by its key")
        check(DeleteConfirmation.alert(for: keyed).messageText == "Delete \(keyed.key) “\(keyed.title)”?", "the delete question names it by its key")
        let news = [FlowEvent(id: 1, kind: "Reply", source: "gitlab", who: "Elif", text: "Done.", at: keyed.updatedAt, taskId: keyed.id)]
        let notice = Notice.make(for: news, titles: [keyed.id: keyed.title], keys: [keyed.id: keyed.key]).first
        check(notice?.title == "\(keyed.key) · \(keyed.title)" && notice?.task == keyed.id, "a notification is titled with the key and still opens by the id")

        // The field, against the real core.
        let draft = KeyDraft()
        let blank = await draft.settled()
        check(blank && draft.state == .empty, "an empty field is fine to create with")
        draft.text = "the refund one"
        let nonsense = await draft.settled()
        check(!nonsense && draft.state == .refused("“the refund one” is not a Jira key or issue link. Write a key like SAS-5555, or paste the issue's link."), "text that is not a key is refused in a sentence")
        draft.text = "https://yourteam.atlassian.net/browse/sas-5555"
        let linked = await draft.settled()
        var read: KeyDraft.Read?
        if case .read(let found) = draft.state { read = found }
        check(linked && read?.ref == "SAS-5555" && read.map { KeyDraft.notes(for: $0, jiraConnected: false) } == ["Jira is not connected, so SAS-5555 is only a label."], "a link is read as its key; without Jira it is only a label")
        let twin = KeyDraft(text: keyed.key.lowercased())
        _ = await twin.settled()
        var notes: [String] = []
        if case .read(let found) = twin.state { notes = KeyDraft.notes(for: found, jiraConnected: false) }
        check(notes.last == "\(keyed.id) “\(keyed.title)” also has this key.", "a key another task has is said so, and not blocked")
        let own = KeyDraft(task: keyed.id, text: keyed.key)
        _ = await own.settled()
        if case .read(let found) = own.state { check(found.shared.isEmpty, "a task's own key is not shared with itself") } else { check(false, "a task's own key is read") }

        let count = model.tasks.count
        let bad = NewTaskDraft()
        bad.text = "Refused"
        bad.key.text = "nope"
        let nothing = await bad.plan()
        check(nothing == nil && bad.key.isRefused, "the “+” popover creates nothing while the key field is refused")
        let why = await model.createTask("Refused", jiraKey: "nope")
        check(why?.hasPrefix("“nope” is not a Jira key") == true && model.tasks.count == count, "and the core creates nothing for such text either")
        let good = NewTaskDraft()
        good.text = "Totals drift"
        good.key.text = "sas-7831"
        let plan = await good.plan()
        check(plan == .init(title: "Totals drift", jiraKey: "sas-7831"), "Return waits for the key to be read")
        await model.createTask("Totals drift", jiraKey: "sas-7831")
        let made = model.current
        check(made?.key == "SAS-7831" && made.map { model.route == .task($0.id) } == true && made?.id.hasPrefix("T-") == true, "a task created with a key goes by it and keeps its id")

        let set = await model.setKey(plain.id, "SAS-1000")
        let afterSet = model.key(of: plain.id)
        let changed = await model.setKey(plain.id, "SAS-1001")
        let afterChange = model.tasks.first { $0.id == plain.id }
        check(set == nil && afterSet == "SAS-1000" && changed == nil && afterChange?.key == "SAS-1001" && afterChange?.bindings.map(\.ref) == ["SAS-1001"], "the task page sets and changes a key")
        let refused = await model.setKey(plain.id, "not a key")
        check(refused?.contains("is not a Jira key") == true && model.key(of: plain.id) == "SAS-1001", "bad text leaves the key as it was")
        let removed = await model.setKey(plain.id, "")
        check(removed == nil && model.key(of: plain.id) == plain.id, "and removes it")

        await model.refresh()
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let suffix = appearance == .aqua ? "light" : "dark"
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1200, height: 900), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: appearance)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            let host = NSHostingView(rootView: RootView().environment(model))
            window.contentView = host
            model.route = .tasks
            try? await Task.sleep(for: .milliseconds(700))
            write(host.superview ?? host, to: folder.appendingPathComponent("key-tasks-\(suffix).png"))
            for (name, id) in [("keyed", keyed.id), ("plain", plain.id)] {
                await model.open(id)
                try? await Task.sleep(for: .milliseconds(700))
                write(host.superview ?? host, to: folder.appendingPathComponent("key-task-\(name)-\(suffix).png"))
            }
            window.contentView = nil

            /// One view on its own, sized to what it holds.
            func picture(_ name: String, width: CGFloat, _ view: some View) async {
                let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: appearance)
                let host = NSHostingView(rootView: view.frame(width: width).background(P.bg).foregroundStyle(P.text).environment(model))
                window.contentView = host
                // Past the field's pause before it reads.
                try? await Task.sleep(for: .milliseconds(900))
                window.setContentSize(host.fittingSize)
                try? await Task.sleep(for: .milliseconds(100))
                write(host, to: folder.appendingPathComponent("\(name)-\(suffix).png"))
            }

            let fields: [(name: String, title: String, key: String)] = [
                ("empty", "", ""),
                ("filled", "Totals drift after a currency switch", "https://yourteam.atlassian.net/browse/SAS-5555"),
                ("shared", "Second pass on the refund", keyed.key),
                ("refused", "Totals drift after a currency switch", "the refund one"),
            ]
            for field in fields {
                await picture("key-create-\(field.name)", width: 940, NewTaskForm(title: field.title, key: KeyDraft(text: field.key)) {}.padding(12))
                let popover = NewTaskDraft(key: KeyDraft(text: field.key))
                popover.text = field.title
                await picture("key-popover-\(field.name)", width: 340, NewTaskPopover(draft: popover) {})
            }
            await picture("key-editor", width: 800, KeyEditor(task: keyed) {}.padding(12))
        }
    }
}
