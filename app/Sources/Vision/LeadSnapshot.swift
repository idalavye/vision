import AppKit
import SwiftUI
import VisionLead

extension Snapshotter {
    /// `Vision --snapshot-lead <folder>`: only the lead's screens, light and dark, and the checks on them. Quicker than
    /// the whole `--snapshot` run, for working on the three columns.
    static var leadFolder: URL? {
        let arguments = CommandLine.arguments
        guard let flag = arguments.firstIndex(of: "--snapshot-lead"), arguments.indices.contains(flag + 1) else { return nil }
        return URL(fileURLWithPath: arguments[flag + 1])
    }
}

/// Renders the three columns over sample sessions, clearly sample: nothing here reads your pi sessions or your tasks.
@MainActor
enum LeadSnapshot {
    private static func check(_ passed: Bool, _ what: String) {
        print("lead: \(passed ? "ok" : "FAIL") \(what)")
    }

    private static let clock: ISO8601DateFormatter = {
        let clock = ISO8601DateFormatter()
        clock.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return clock
    }()

    private static func session(_ id: String, _ name: String?, _ state: String, _ line: String?, minutes: Double, task: String? = nil, cwd: String = "/Users/you/work/payments") -> AgentSession {
        AgentSession(
            tool: "pi", id: id, name: name, cwd: cwd, lastActivityAt: clock.string(from: .now.addingTimeInterval(-minutes * 60)),
            state: state, role: nil, issue: nil, taskId: task, space: nil, lastLine: line
        )
    }

    /// Where the sample sessions stood a little while ago, and where they stand now.
    private static var before: [AgentSession] {
        [
            session("s1", "PAY-1287", "working", "Running the capture retry tests", minutes: 12, task: "T-1"),
            session("s2", "review PAY-1312", "working", "Reading the diff of !482", minutes: 11, task: "T-5"),
            session("s3", "qa PAY-1298", "working", "Writing the acceptance tests", minutes: 10, task: "T-4"),
            session("s5", "review PAY-1320", "working", "Reading the threads", minutes: 9),
        ]
    }

    private static var after: [AgentSession] {
        [
            session("s1", "PAY-1287", "working", "Capture retry tests pass. Updating the changelog.", minutes: 1, task: "T-1"),
            session("s2", "review PAY-1312", "waiting", "Two threads are answered. Shall I draft a reply to Elif on the TTL?", minutes: 3, task: "T-5"),
            session("s3", "qa PAY-1298", "idle", "All six acceptance tests pass.", minutes: 6, task: "T-4"),
            session("s5", "review PAY-1320", "working", "Reading the threads", minutes: 2),
            session("s6", "oncall checkout errors", "working", "Checkout 500s: reading the payment service logs", minutes: 0.5, cwd: "/Users/you/work/checkout"),
            session("s7", "search refund flows", "waiting", "Found three places that compute refunds. Which one should I follow?", minutes: 4, cwd: "/Users/you/work/payments"),
        ]
    }

    /// The run shown on a session's screen: what pi's file would hold for an on-call session that got stuck.
    private static let run = SessionRun(
        steps: [
            .init(id: 1, kind: .you, text: "Checkout is returning 500s since 14:00. Find out why; don't deploy anything."),
            .init(id: 2, kind: .agent, text: "I'll start with the payment service's logs and the last deploys."),
            .init(id: 3, kind: .subagent, text: "Read the last three merge requests to the payment service and list what changed in the refund path.", tool: "subagent"),
            .init(id: 4, kind: .tool, text: "Read src/refunds/capture.ts", tool: "read"),
            .init(id: 5, kind: .tool, text: "Edited src/refunds/capture.ts (+4 −1)", tool: "edit"),
            .init(id: 6, kind: .tool, text: "Ran kubectl logs deploy/payments --since=1h", tool: "bash"),
            .init(id: 7, kind: .error, text: "bash failed: error: You must be logged in to the server (Unauthorized)", tool: "bash"),
            .init(id: 8, kind: .tool, text: "Ran kubectl config use-context staging", tool: "bash"),
            .init(id: 9, kind: .error, text: "bash failed: error: no context exists with the name: \"staging\"", tool: "bash"),
            .init(id: 10, kind: .agent, text: "The 500s start with !491, which rounds partial captures before the currency check. I have a fix on a local branch, but I cannot reach the cluster to confirm it.\nShall I run the refund tests before you look?"),
        ],
        changes: [.init(path: "src/refunds/capture.ts", added: 4, removed: 1), .init(path: "src/refunds/capture.test.ts", added: 18, removed: 0)],
        terminal: [
            .init(id: 3, command: "kubectl logs deploy/payments --since=1h", output: "error: You must be logged in to the server (Unauthorized)", failed: true),
            .init(id: 5, command: "kubectl config use-context staging", output: "error: no context exists with the name: \"staging\"", failed: true),
            .init(id: 11, command: "npm test -- refunds", output: "PASS src/refunds/capture.test.ts\n  ✓ rounds after the currency check (4 ms)\n\nTests: 12 passed, 12 total", failed: false),
        ]
    )

    static func run(to folder: URL) async {
        let model = AppModel.shared
        let lead = LeadModel.shared
        await model.start()
        if model.tasks.isEmpty { await model.loadSample() }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        model.onboarded = true
        model.route = .home

        // The lead takes in where things stood, then where they stand, and acts on a few.
        model.sessions = before
        model.piLink = PiLink(available: true, installed: true, outdated: false, path: "/Users/you/.pi/agent/extensions/vision.js", connected: ["s1", "s2", "s3", "s5", "s6", "s7"], messages: [])
        lead.observe(model, now: .now.addingTimeInterval(-600))
        model.sessions = after
        lead.observe(model, now: .now.addingTimeInterval(-240))
        check(lead.orchestrator.decisions.count >= 4, "changes since the last report become decisions")
        check(lead.waiting(model).contains { $0.target == .session("s2") } && lead.waiting(model).contains { $0.target == .session("s7") }, "the sessions waiting on you are listed first")
        check(lead.orchestrator.session("s6")?.space == "oncall" && lead.orchestrator.session("s7")?.space == nil, "sessions land in their space; one in a space you have not added goes to Other")
        lead.stagePerform(.stop("s5"), by: .assistant, now: .now.addingTimeInterval(-150))
        check(lead.orchestrator.session("s5")?.state == .working && lead.orchestrator.decisions.first?.kind == .held, "until you allow it, the assistant only says what it would do")
        lead.setPolicy { $0.smallDecisions = true }
        lead.stagePerform(.stop("s5"), by: .assistant, now: .now.addingTimeInterval(-120))
        check(lead.orchestrator.session("s5")?.state == .stopped, "the assistant stops a session on this Mac on its own")
        lead.stagePerform(.start(space: "qa", ref: "PAY-1330", brief: "Write the acceptance tests"), by: .assistant, now: .now.addingTimeInterval(-60))
        check(lead.orchestrator.decisions.first?.kind == .held, "it does not start a session on its own unless you allowed it")
        lead.stageNote("Drafted a reply to Elif on PAY-1312. It waits for your Send.", session: "s2", now: .now.addingTimeInterval(-30))
        lead.setRun(run, for: "s6")
        check(run.stuck && run.question != nil, "a run with two failed steps reads as stuck, and its last line as a question")

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let suffix = appearance == .aqua ? "light" : "dark"
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1320, height: 860), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: appearance)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            let host = NSHostingView(rootView: RootView().environment(model))
            window.contentView = host
            func shoot(_ name: String) async {
                try? await Task.sleep(for: .milliseconds(900))
                Snapshotter.write(host.superview ?? host, to: folder.appendingPathComponent("lead-\(name)-\(suffix).png"))
            }

            lead.sidebarShown = true
            lead.panelShown = true
            lead.focus = .assistant
            lead.panelTab = .live
            await shoot("assistant")

            lead.focus = .session("s6")
            lead.panelTab = .terminal
            lead.mode = .comment
            await shoot("session")

            lead.mode = .steer
            lead.panelTab = .settings
            await shoot("session-steer")

            lead.focus = .session("s2")
            lead.panelTab = .sources
            await shoot("review")

            lead.focus = .assistant
            lead.sidebarShown = false
            lead.panelShown = false
            await shoot("assistant-alone")
            check(model.route == .home, "hiding both side columns leaves the assistant's screen (\(suffix))")
            lead.sidebarShown = true
            lead.panelShown = true
            window.contentView = nil
        }
        // Sample state must not outlive the run, but the run's settings are in memory only anyway.
        NSApp.terminate(nil)
    }
}

/// The message box where the old Home put it: in the middle of the page, with the task rail's room on the right. The
/// snapshot run's clicks on the message box were measured there; it is the same message box the assistant's screen uses.
struct ComposerStage: View {
    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: TitleBarChrome.barHeight + 1)
            HStack(spacing: 0) {
                HomeView().frame(maxWidth: .infinity, maxHeight: .infinity)
                Color.clear.frame(width: TaskRail.width)
            }
        }
        .modifier(HomeFlightLayer())
        .background(P.bg)
        .foregroundStyle(P.text)
        .ignoresSafeArea(.container, edges: .top)
    }
}
