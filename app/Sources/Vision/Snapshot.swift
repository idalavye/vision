import AppKit
import SwiftUI

/// A window a snapshot run orders front without anyone seeing it. Clicks and key presses only reach a window that is
/// on the screen list, so it has to be ordered front. macOS brings a titled window back onto a screen when it is, and
/// leaves a borderless one where it was put, so this one is always borderless and still takes the keyboard.
final class OffscreenWindow: NSWindow {
    /// Far outside every screen.
    static let corner = CGPoint(x: -4000, y: -4000)

    convenience init(size: CGSize) {
        self.init(contentRect: CGRect(origin: Self.corner, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// `Vision --snapshot <folder>` renders each screen to a PNG and quits. A development aid for comparing the app with
/// the mockups; it draws into an offscreen window, so nothing is captured from the display.
@MainActor
enum Snapshotter {
    /// True for a run that writes pictures and quits: `--snapshot`, `--icon` or the installer's art.
    static var writesPictures: Bool { folder != nil || leadFolder != nil || iconFolder != nil || installerArtFolder != nil }

    static var folder: URL? {
        let arguments = CommandLine.arguments
        guard let flag = arguments.firstIndex(of: "--snapshot"), arguments.indices.contains(flag + 1) else { return nil }
        return URL(fileURLWithPath: arguments[flag + 1])
    }

    /// Images the message box starts with in the pictures of attaching; empty in a real run.
    static var attachments: [Attachment] = []
    /// Text the message box starts with in the pictures of its command list; empty in a real run.
    static var draft = ""

    /// The tool whose form a render of Settings shows open.
    static var openTool = "gitlab"

    /// The MCP server a render of Settings shows open.
    static var openServer = "tracker"

    /// What the Jira extension writes into a task, on the sample task that binds PAY-1312.
    private static func sampleJira(into model: AppModel) {
        let clock = ISO8601DateFormatter()
        clock.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let ago = { (minutes: Double) in clock.string(from: .now.addingTimeInterval(-minutes * 60)) }
        let page = "https://yourteam.atlassian.net/browse/PAY-1312"
        let about = #""ref":"PAY-1312","project":"Payments / Checkout","url":"\#(page)""#
        let events = """
        [{"id":9001,"kind":"Status","source":"jira","who":"Elif","text":"PAY-1312 moved from In Progress to In Review.","note":"Refund 500 on partial capture","detail":{\(about)},"at":"\(ago(40))"},
         {"id":9002,"kind":"Mention","source":"jira","who":"Elif","text":"“@you can you check the rounding before this ships?”","note":"On PAY-1312 Refund 500 on partial capture","detail":{\(about)},"at":"\(ago(12))"}]
        """
        let ask = """
        {"id":9001,"key":"issue:PAY-1312:comment:1","source":"jira","text":"Answer Elif on PAY-1312","detail":{"ref":"PAY-1312","url":"\(page)","excerpt":"@you can you check the rounding before this ships?"},"openedAt":"\(ago(12))"}
        """
        let decoder = JSONDecoder()
        guard let added = try? decoder.decode([FlowEvent].self, from: Data(events.utf8)), let asked = try? decoder.decode(Ask.self, from: Data(ask.utf8)) else { return }
        guard var shown = model.current else { return }
        shown.flow = (shown.flow ?? []) + added
        shown.asks = [asked] + (shown.asks ?? [])
        model.current = shown
    }

    /// Call before anything starts the core: a snapshot run gets its own throwaway data folder (it seeds sample tasks,
    /// so never the real one), any free port for webhooks, and settings that stay in memory.
    static func isolate() {
        guard writesPictures else { return }
        Settings.ephemeral = true
        setenv("VISION_DATA_DIR", scratch.path, 1)
        // And never the real Anthropic: a closed port on this computer.
        setenv("VISION_ANTHROPIC_URL", "http://127.0.0.1:9", 1)
        setenv("VISION_HOOKS_PORT", "0", 1)
        // Never your own pi: the pictures show the sample sessions below.
        setenv("VISION_PI_SESSIONS_DIR", scratch.appendingPathComponent("pi-sessions").path, 1)
        setenv("VISION_PI_AGENT_DIR", scratch.appendingPathComponent("pi-agent").path, 1)
    }

    private static func sampleSessions(into model: AppModel) {
        let clock = ISO8601DateFormatter()
        clock.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let now = clock.string(from: .now)
        func session(_ tool: String, _ id: String, _ name: String?, _ state: String, _ role: String?, _ task: String?) -> AgentSession {
            AgentSession(tool: tool, id: id, name: name, cwd: "/Users/you/work/payments", lastActivityAt: now, state: state, role: role, issue: nil, taskId: task)
        }
        model.sessions = [
            session("pi", "s1", "PAY-1287", "working", "task", "T-1"),
            session("pi", "s2", "review PAY-1312", "waiting", "review", "T-5"),
            session("opencode", "s3", "qa PAY-1298", "idle", "qa", "T-4"),
            session("pi", "s4", nil, "idle", nil, nil),
        ]
        model.piLink = PiLink(
            available: true, installed: true, outdated: false, path: "/Users/you/.pi/agent/extensions/vision.js", connected: ["s1", "s2"],
            messages: [PiLink.Said(sessionId: "s1", name: "PAY-1287", text: "Capture retry tests pass. Nothing is committed yet; say when.", at: now)]
        )
    }

    private static let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("vision-snapshot-\(UUID().uuidString)")

    /// A snapshot run must not put a window where the person at this Mac can see it.
    private static func checkOffscreen() {
        let window = OffscreenWindow(size: CGSize(width: 1200, height: 760))
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        let hidden = window.isVisible && !NSScreen.screens.contains { $0.frame.intersects(window.frame) }
        print("snapshot: \(hidden ? "ok" : "FAIL") a window ordered front for a check stays outside every screen")
    }

    static func run(to folder: URL) async {
        let model = AppModel.shared
        await model.start()
        if model.tasks.isEmpty { await model.loadSample() }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        checkOffscreen()

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let suffix = appearance == .aqua ? "light" : "dark"
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1200, height: 760), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: appearance)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            let host = NSHostingView(rootView: RootView().environment(model))
            window.contentView = host

            // First run: the onboarding steps, then the app itself.
            model.onboarded = false
            for step in 1...5 {
                model.onboardingStep = step
                try? await Task.sleep(for: .milliseconds(1000))
                write(host.superview ?? host, to: folder.appendingPathComponent("onboarding-\(step)-\(suffix).png"))
            }
            model.onboarded = true
            model.route = .home

            // Home giving way to a chat: frames through the glide, the message landing, and the placeholder.
            if appearance == .aqua {
                model.chat = []
                try? await Task.sleep(for: .milliseconds(400))
                Task { await model.send("What is a sane backoff for queue retries?") }
                var elapsed = 0
                for mark in [120, 260, 480, 800, 1500] {
                    try? await Task.sleep(for: .milliseconds(mark - elapsed))
                    elapsed = mark
                    write(host.superview ?? host, to: folder.appendingPathComponent("glide-\(mark).png"))
                }
                model.route = .home
            }

            let firstWaiting = model.waiting.first?.id ?? model.tasks.first?.id
            var screens: [(String, AppModel.Route)] = [("home", .home), ("tasks", .tasks), ("sessions", .sessions), ("watching", .watching), ("setup", .setup), ("chat", .chat), ("review", .review("T-6", MRReview.sample.ref))]
            if let firstWaiting { screens.insert(("task", .task(firstWaiting)), at: 1) }
            model.chat = [
                ChatMessage(role: .user, text: "What is a sane backoff for queue retries?"),
                ChatMessage(role: .assistant, text: "Exponential with jitter: start near one second, double on each attempt, cap around five minutes, and dead-letter after a fixed number of tries."),
                ChatMessage(role: .user, text: "And for T-3?"),
                ChatMessage(role: .assistant, text: "Thinking", pending: true),
            ]
            model.review = .sample
            model.reviewThread = MRReview.sample.threads.first?.id
            for (name, route) in screens {
                if case .task(let id) = route { await model.open(id) } else { model.route = route }
                sampleSessions(into: model)
                try? await Task.sleep(for: .milliseconds(500))
                // The frame view, so the traffic lights are in the picture.
                write(host.superview ?? host, to: folder.appendingPathComponent("\(name)-\(suffix).png"))
            }

            // Review on a thread that waits for a reply, then on one set aside.
            model.route = .review("T-6", MRReview.sample.ref)
            for (name, thread) in [("review-needs-reply", "d2"), ("review-set-aside", "d5")] {
                model.reviewThread = thread
                try? await Task.sleep(for: .milliseconds(500))
                write(host.superview ?? host, to: folder.appendingPathComponent("\(name)-\(suffix).png"))
            }

            // A task whose session can take a prompt.
            if let task = model.tasks.first(where: { $0.bindings.contains { $0.ref == "review PAY-1312" } }) {
                await model.open(task.id)
                sampleSessions(into: model)
                try? await Task.sleep(for: .milliseconds(500))
                write(host.superview ?? host, to: folder.appendingPathComponent("task-prompt-\(suffix).png"))
            }

            // GitLab's row once connected, with instant updates switched on. The values are made up.
            let connectedBefore = model.toolsConnected
            let sourcesBefore = model.sources
            model.toolsConnected.insert("gitlab")
            if let index = model.sources.firstIndex(where: { $0.id == "gitlab" }) {
                model.sources[index].detail = "Connected as @you. Listens for GitLab's webhook (no events yet); also checks 2 merge requests every 30 seconds."
            }
            model.gitlabWebhook = GitLabWebhook(on: true, url: "http://127.0.0.1:4747/hooks/gitlab/events", token: "sample-secret-token-not-a-real-one", lastEventAt: nil)
            let tools = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 648, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
            tools.appearance = NSAppearance(named: appearance)
            let list = NSHostingView(rootView: ToolsList().padding(24).frame(width: 648, height: 900, alignment: .top).background(P.bg).foregroundStyle(P.text).environment(model))
            tools.contentView = list
            try? await Task.sleep(for: .milliseconds(500))
            write(list, to: folder.appendingPathComponent("gitlab-instant-\(suffix).png"))
            model.toolsConnected = connectedBefore
            model.sources = sourcesBefore
            model.gitlabWebhook = nil

            // A task with what Jira brings: its events and an ask answered in Jira. Taller, so the flow is in the picture.
            if let task = model.tasks.first(where: { $0.bindings.contains { $0.kind == .jira && $0.ref == "PAY-1312" } }) {
                model.route = .home
                window.setContentSize(CGSize(width: 1200, height: 1100))
                await model.open(task.id)
                sampleSessions(into: model)
                try? await Task.sleep(for: .milliseconds(300))
                sampleJira(into: model)
                try? await Task.sleep(for: .milliseconds(700))
                write(host.superview ?? host, to: folder.appendingPathComponent("task-jira-\(suffix).png"))
                window.setContentSize(CGSize(width: 1200, height: 760))
            }

            // Settings with the Jira form open, in a window tall enough to show it.
            openTool = "jira"
            model.route = .home
            try? await Task.sleep(for: .milliseconds(300))
            window.setContentSize(CGSize(width: 1200, height: 1400))
            model.route = .setup
            try? await Task.sleep(for: .milliseconds(700))
            write(host.superview ?? host, to: folder.appendingPathComponent("setup-jira-\(suffix).png"))
            openTool = "gitlab"
            window.setContentSize(CGSize(width: 1200, height: 760))

            // A task opened from an activity row, on one of its older events.
            if let firstWaiting {
                await model.open(firstWaiting)
                let older = model.current?.flow?.dropFirst(2).first?.id
                model.route = .home
                await model.open(firstWaiting, showing: older)
                try? await Task.sleep(for: .milliseconds(900))
                write(host.superview ?? host, to: folder.appendingPathComponent("task-event-\(suffix).png"))
            }

            // Home with the rail folded away.
            model.route = .home
            model.railCollapsed = true
            try? await Task.sleep(for: .milliseconds(600))
            write(host.superview ?? host, to: folder.appendingPathComponent("home-folded-\(suffix).png"))
            model.railCollapsed = false
        }
        await notch(to: folder, model: model)
        await homeMark(to: folder, model: model)
        await history(to: folder, model: model)
        await updates(to: folder, model: model)
        await loginItem(to: folder)
        await permissions(to: folder)
        await reviewKeys(model: model)
        await reviewMany(to: folder, model: model)
        clock()
        await markdown(to: folder, model: model)
        await pieces(to: folder, model: model)
        await settingsSections(to: folder, model: model)
        // Last, because it writes into tasks the pictures above show as they were seeded.
        await unread(to: folder, model: model)
        await delete(to: folder, model: model)
        await newTask(to: folder, model: model)
        await images(to: folder, model: model)
        await harness(to: folder, model: model)
        await slashCommands(to: folder, model: model)
        await bindingChips(to: folder, model: model)
        // After everything: it gives sample tasks other keys.
        await jiraKeys(to: folder, model: model)
        try? FileManager.default.removeItem(at: scratch)
        NSApp.terminate(nil)
    }

    /// The title bar's way home: at rest and under the pointer away from Home, in a narrow window, and on Home itself.
    private static func homeMark(to folder: URL, model: AppModel) async {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let suffix = appearance == .aqua ? "light" : "dark"
            for (name, route, hovered, width) in [
                ("rest", AppModel.Route.tasks, false, 1200.0), ("hover", .tasks, true, 1200), ("narrow", .tasks, true, 760), ("home", .home, false, 1200),
            ] {
                model.route = route
                let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: 760), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: appearance)
                window.titlebarAppearsTransparent = true
                window.titleVisibility = .hidden
                let host = NSHostingView(rootView: RootView().environment(model).environment(\.homeMarkHovered, hovered))
                window.contentView = host
                window.setContentSize(CGSize(width: width, height: 760))
                try? await Task.sleep(for: .milliseconds(600))
                write(host.superview ?? host, to: folder.appendingPathComponent("home-mark-\(name)-\(suffix).png"))
            }
        }

        // The shortcut, sent to a window as the keyboard would send it, from a chat.
        model.route = .chat
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1200, height: 760), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: RootView().environment(model))
        try? await Task.sleep(for: .milliseconds(600))
        if let press = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "H", charactersIgnoringModifiers: "h", isARepeat: false, keyCode: 4) {
            let handled = window.performKeyEquivalent(with: press)
            print("home: \(handled && model.route == .home ? "ok" : "FAIL") ⇧⌘H goes home from a chat")
        }
        model.route = .home
    }

    /// Back and forward: nothing to do on a fresh Home, then one step to take back. And checks that the steps, their
    /// shortcuts and the place a task was left at behave.
    private static func history(to folder: URL, model: AppModel) async {
        func check(_ passed: Bool, _ what: String) { print("history: \(passed ? "ok" : "FAIL") \(what)") }
        guard let task = model.tasks.first(where: { $0.id == "T-6" }) else { return }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let suffix = appearance == .aqua ? "light" : "dark"
            model.route = .home
            model.history = History()
            // Short, so that the task's flow has somewhere to scroll.
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1200, height: 560), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: appearance)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            let host = NSHostingView(rootView: RootView().environment(model))
            window.contentView = host
            window.setContentSize(CGSize(width: 1200, height: 560))
            func settle() async { try? await Task.sleep(for: .milliseconds(700)) }
            await settle()
            write(host.superview ?? host, to: folder.appendingPathComponent("history-fresh-\(suffix).png"))
            await model.open(task.id)
            await settle()
            write(host.superview ?? host, to: folder.appendingPathComponent("history-back-\(suffix).png"))
            guard appearance == .aqua else { continue }

            /// The task's flow: the scroll view furthest to the left.
            func flow(_ view: NSView) -> [NSScrollView] { (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(flow) }
            func list() -> NSScrollView? {
                flow(host).filter { ($0.documentView?.frame.height ?? 0) > $0.contentView.bounds.height }
                    .min { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
            }
            func press(_ key: String, _ code: UInt16) -> Bool {
                guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code) else { return false }
                return window.performKeyEquivalent(with: event)
            }

            if let scroll = list() {
                scroll.contentView.scroll(to: CGPoint(x: 0, y: 90))
                scroll.reflectScrolledClipView(scroll.contentView)
                await settle()
                let left = scroll.contentView.bounds.minY
                model.route = .tasks
                await settle()
                let handled = press("[", 33)
                await settle()
                check(handled && model.route == .task(task.id), "⌘[ goes back to the task")
                let found = list()?.contentView.bounds.minY ?? -1
                check(abs(found - left) < 2, "the task is where it was left (\(Int(left)), now \(Int(found)))")
                let onward = press("]", 30)
                await settle()
                check(onward && model.route == .tasks && model.history.forward.isEmpty, "⌘] goes forward again")

                // By way of another task, so that the flow has to be read again before the place exists.
                model.goBack()
                await settle()
                if let other = model.tasks.first(where: { $0.id != task.id }) { await model.open(other.id) }
                await settle()
                model.goBack()
                await settle()
                let again = list()?.contentView.bounds.minY ?? -1
                check(model.route == .task(task.id) && abs(again - left) < 2, "the place survives a visit to another task (\(Int(left)), now \(Int(again)))")
            } else {
                check(false, "found the task's flow to scroll")
            }

            model.route = .home
            model.history = History()
            model.route = .tasks
            model.route = .tasks
            await model.open(task.id)
            model.route = .setup
            check(model.history.back.map(\.route) == [.home, .tasks, .task(task.id)], "each change of screen is remembered once")
            model.goBack()
            model.goBack()
            check(model.route == .tasks && model.history.forward.map(\.route) == [.setup, .task(task.id)], "back steps through them and keeps the way forward")
            model.route = .watching
            check(model.history.forward.isEmpty, "going somewhere new drops the way forward")
            // As deleting does, without deleting anything the other pictures need.
            model.history = History()
            model.route = .home
            await model.open(task.id)
            model.route = .home
            model.route = .tasks
            model.deletedTasks.insert(task.id)
            model.forgetVisits()
            model.goBack()
            let once = model.route
            check(once == .home && model.history.back.map(\.route) == [.watching], "a deleted task is stepped over, without stopping twice on one screen")
            model.deletedTasks.remove(task.id)
        }
        model.route = .home
        model.history = History()
    }

    /// News on a few tasks (open, quiet and done ones), and the notification settings, which sit below the fold.
    private static func unread(to folder: URL, model: AppModel) async {
        let news: [(task: String, source: String, who: String, text: String)] = [
            ("T-6", "gitlab", "Elif", "“Does the retry cover a 502?”"),
            ("T-6", "slack", "Selin · #payments-eng", "“Still timing out on staging.”"),
            ("T-6", "gitlab", "Pipeline", "Failed on !476."),
            ("T-1", "session", "PAY-1287 · pi", "All 12 capture retry tests pass."),
            ("T-3", "gitlab", "Elif", "Merged !489."),
        ]
        model.route = .home
        let _: VTask? = try? await model.core?.call("tasks.setState", ["id": "T-3", "state": "done"])
        for event in news {
            let _: VTask? = try? await model.core?.call("tasks.addEvent", [
                "id": .string(event.task), "kind": "Update", "source": .string(event.source), "who": .string(event.who), "text": .string(event.text),
            ])
        }
        await model.refresh()

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let suffix = appearance == .aqua ? "light" : "dark"
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1200, height: 760), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: appearance)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            let host = NSHostingView(rootView: RootView().environment(model))
            window.contentView = host
            func picture(_ name: String, height: CGFloat = 760) async {
                window.setContentSize(CGSize(width: 1200, height: height))
                try? await Task.sleep(for: .milliseconds(700))
                write(host.superview ?? host, to: folder.appendingPathComponent("\(name)-\(suffix).png"))
            }

            model.route = .home
            await picture("unread-home")
            // The whole rail, down to the stream.
            await picture("unread-rail", height: 1100)
            model.railCollapsed = true
            await picture("unread-folded")
            model.railCollapsed = false
            model.route = .tasks
            await picture("unread-tasks")
            model.route = .setup
            await picture("settings-interruptions", height: 1500)
            model.notificationPermission = .denied
            await picture("settings-interruptions-denied", height: 1500)
            model.notificationPermission = .notAsked
        }
    }

    /// The question asked before a task goes, then the app once the open task is gone. The "…" button shows in the task
    /// pictures; the menu it opens, and a row's context menu, are macOS's own and cannot be drawn offscreen.
    private static func delete(to folder: URL, model: AppModel) async {
        guard let doomed = model.tasks.first(where: { $0.id == "T-6" }) else { return }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let suffix = appearance == .aqua ? "light" : "dark"
            // The alert itself, laid out in its own window and never shown. macOS's backing behind it is not part of the
            // drawing, so the window's colour stands in for it.
            let alert = DeleteConfirmation.alert(for: doomed)
            alert.window.appearance = NSAppearance(named: appearance)
            alert.layout()
            let keys = alert.buttons.map(\.keyEquivalent)
            if appearance == .aqua { print("delete: \(keys == ["", "\u{1b}"] ? "ok" : "FAIL") Return presses nothing in the confirmation, Escape presses Cancel") }
            try? await Task.sleep(for: .milliseconds(300))
            if let view = alert.window.contentView {
                write(view, to: folder.appendingPathComponent("delete-confirm-\(suffix).png"), over: .windowBackgroundColor, appearance: alert.window.appearance)
            }
        }

        await model.open(doomed.id)
        await model.deleteTask(doomed.id)
        // What arrives for it a moment later is refused, and a late click on it goes nowhere.
        let _: VTask? = try? await model.core?.call("tasks.addEvent", [
            "id": .string(doomed.id), "kind": "Update", "source": "gitlab", "who": "Elif", "text": "Too late.",
        ])
        await model.refresh()
        await model.open(doomed.id)
        let gone = model.route == .home && model.current == nil && model.problem == nil
            && !model.tasks.contains { $0.id == doomed.id } && !model.stream.contains { $0.taskId == doomed.id }
        print("delete: \(gone ? "ok" : "FAIL") \(doomed.id) left the screen it was on, the tasks and the stream")

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let suffix = appearance == .aqua ? "light" : "dark"
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1200, height: 1100), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: appearance)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            let host = NSHostingView(rootView: RootView().environment(model))
            window.contentView = host
            window.setContentSize(CGSize(width: 1200, height: 1100))
            try? await Task.sleep(for: .milliseconds(700))
            write(host.superview ?? host, to: folder.appendingPathComponent("delete-done-\(suffix).png"))
        }
    }

    /// The "+" popover on its own, since a popover is a window of its own and the screen pictures cannot hold it; then
    /// what Return makes of each kind of text, against the throwaway core. The resolved link is a made-up answer.
    private static func newTask(to folder: URL, model: AppModel) async {
        let connectedBefore = model.toolsConnected
        defer { model.toolsConnected = connectedBefore }
        let sample = NewTaskDraft.Found(kind: .jira, ref: "PAY-1312", label: "In Review", title: "Refund 500 on partial capture")
        let answered: NewTaskDraft.Resolve = { _, _ in sample }
        let states: [(name: String, text: String, connected: Set<String>)] = [
            ("empty", "", []),
            ("typed", "Write the on-call notes", []),
            ("link", "https://yourteam.atlassian.net/browse/PAY-1312", ["jira"]),
            ("plain", "PAY-1312", []),
        ]
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let suffix = appearance == .aqua ? "light" : "dark"
            for state in states {
                model.toolsConnected = state.connected
                let draft = NewTaskDraft(resolve: answered)
                draft.text = state.text
                let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 340, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: appearance)
                let popover = NSHostingView(rootView: NewTaskPopover(draft: draft) {})
                window.contentView = popover
                try? await Task.sleep(for: .milliseconds(600))
                window.setContentSize(popover.fittingSize)
                try? await Task.sleep(for: .milliseconds(100))
                write(popover, to: folder.appendingPathComponent("new-task-\(state.name)-\(suffix).png"))
            }
        }

        func check(_ ok: Bool, _ what: String) { print("new task: \(ok ? "ok" : "FAIL") \(what)") }

        let kinds: [(String, BindingKind?)] = [
            ("PAY-1312", .jira), ("https://yourteam.atlassian.net/browse/PAY-1312", .jira),
            ("https://yourteam.atlassian.net/jira/boards/2?selectedIssue=PAY-1312", .jira),
            ("https://gitlab.example.com/pay/api/-/merge_requests/482#note_1", .gitlab), ("pay/api!482", .gitlab),
            ("https://team.slack.com/archives/C0123456/p1700000000000100", .slack),
            ("Fix PAY-1312 rounding", nil), ("Ship it!", nil), ("#payments-eng", nil), ("https://example.com/notes", nil),
        ]
        check(kinds.allSatisfy { NewTaskDraft.kind(of: $0.0) == $0.1 }, "only a lone link or key is looked up, by the right tool")

        model.toolsConnected = []
        let empty = NewTaskDraft(resolve: answered)
        empty.text = "  \n "
        let nothing = await empty.plan()
        check(nothing == nil, "an empty title makes nothing")

        let off = NewTaskDraft(resolve: answered)
        off.text = "PAY-1312"
        let unconnected = await off.plan()
        check(unconnected == .init(title: "PAY-1312") && off.lookup == .plain("Jira is not connected, so this will be a plain task."), "a key without its tool makes a plain task and says why")

        // The app believes Jira is connected and the core knows it is not, so the real resolver fails without a network.
        model.toolsConnected = ["jira"]
        let failing = NewTaskDraft()
        failing.text = "PAY-1312"
        let failed = await failing.plan()
        var why = ""
        if case .plain(let sentence) = failing.lookup { why = sentence }
        check(failed == .init(title: "PAY-1312") && why.hasPrefix("Jira is not connected."), "a failed lookup makes a plain task and passes on the reason")

        let closed = NewTaskDraft(resolve: answered)
        closed.text = "PAY-1312"
        async let waiting = closed.plan()
        await Task.yield()
        closed.abandon()
        let dropped = await waiting
        check(dropped == nil, "closing during a lookup makes nothing")

        let pasted = NewTaskDraft(resolve: answered)
        pasted.text = "PAY-1312\n"
        let bound = await pasted.plan()
        check(bound == .init(title: sample.title, binding: sample), "Return during a lookup waits for it")

        let count = model.tasks.count
        if let bound {
            await model.createTask(bound.title, binding: bound.binding)
            let made = model.current
            check(model.tasks.count == count + 1 && made?.title == sample.title && made?.state == .later && model.route == .task(made?.id ?? "")
                && made?.bindings.map(\.ref) == ["PAY-1312"], "the task is created with its binding, in Later, and opened")
        }
    }

    /// `Vision --icon <folder>` draws the app icon at every size macOS asks for, as an .iconset folder for `iconutil`.
    static var iconFolder: URL? {
        let arguments = CommandLine.arguments
        guard let flag = arguments.firstIndex(of: "--icon"), arguments.indices.contains(flag + 1) else { return nil }
        return URL(fileURLWithPath: arguments[flag + 1])
    }

    static func writeIcon(to folder: URL) { writeIconset(AppIconArt(), to: folder) }

    /// A drawing on the app icon's canvas, at every size `iconutil` takes.
    static func writeIconset(_ art: some View, to folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
            let pixels = CGFloat(points * scale)
            let renderer = ImageRenderer(content: art)
            renderer.scale = pixels / AppIconArt.canvas
            guard let image = renderer.cgImage else { continue }
            let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
            try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name))
        }
    }

    static func write(_ view: NSView, to file: URL, over backing: NSColor? = nil, appearance: NSAppearance? = nil) {
        view.layoutSubtreeIfNeeded()
        guard var bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        if let backing, let flat = view.bitmapImageRepForCachingDisplay(in: view.bounds), let context = NSGraphicsContext(bitmapImageRep: flat) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            let whole = CGRect(origin: .zero, size: flat.size)
            (appearance ?? view.effectiveAppearance).performAsCurrentDrawingAppearance {
                backing.setFill()
                whole.fill()
            }
            bitmap.draw(in: whole, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
            bitmap = flat
        }
        try? bitmap.representation(using: .png, properties: [:])?.write(to: file)
    }
}

/// The app icon: Vision's mark, a dot inside two rings, on a pale water tile. Fixed colours, since an icon does not
/// follow the appearance.
struct AppIconArt: View {
    static let canvas: CGFloat = 1024
    private let ink = Color(red: 0x03 / 255, green: 0x69 / 255, blue: 0xA1 / 255)

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 185, style: .continuous)
                .fill(LinearGradient(
                    colors: [Color(red: 0xF6 / 255, green: 0xFB / 255, blue: 0xFE / 255), Color(red: 0xD0 / 255, green: 0xE4 / 255, blue: 0xF0 / 255)],
                    startPoint: .top, endPoint: .bottom
                ))
                .frame(width: 824, height: 824)
                .shadow(color: .black.opacity(0.2), radius: 14, y: 10)
            Circle().strokeBorder(ink.opacity(0.22), lineWidth: 28).frame(width: 520, height: 520)
            Circle().strokeBorder(ink.opacity(0.55), lineWidth: 28).frame(width: 336, height: 336)
            Circle().fill(ink).frame(width: 136, height: 136)
        }
        .frame(width: Self.canvas, height: Self.canvas)
    }
}
