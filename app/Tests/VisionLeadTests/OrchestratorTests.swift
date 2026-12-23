import XCTest
@testable import VisionLead

final class OrchestratorTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func report(_ id: String, _ name: String?, _ state: String, minutes: Double = 0, line: String? = nil, task: String? = nil) -> SessionReport {
        SessionReport(id: id, name: name, cwd: "/work/pay", lastActivity: t0.addingTimeInterval(minutes * 60), coreState: state, taskId: task, lastLine: line, connected: true)
    }

    private func primed(_ reports: [SessionReport], small: Bool = true) -> Orchestrator {
        var policy = LeadPolicy()
        policy.smallDecisions = small
        var lead = Orchestrator(policy: policy)
        lead.observe(reports, now: t0)
        return lead
    }

    func testFirstReportIsNotNews() {
        let lead = primed([report("a", "PAY-1", "working"), report("b", "review PAY-2", "waiting")])
        XCTAssertTrue(lead.decisions.isEmpty)
        XCTAssertEqual(lead.sessions.count, 2)
        XCTAssertEqual(lead.session("b")?.space, "review")
        XCTAssertEqual(lead.session("b")?.state, .waiting)
        XCTAssertEqual(lead.stateLine, "watching 2 sessions")
    }

    func testChangesBecomeDecisionsNewestFirst() {
        var lead = primed([report("a", "PAY-1", "working")])
        lead.observe([report("a", "PAY-1", "waiting", minutes: 1, line: "Shall I commit?"), report("c", "qa PAY-3", "working", minutes: 2)], now: t0.addingTimeInterval(120))
        XCTAssertEqual(lead.decisions.map(\.kind), [.started, .needsYou])
        XCTAssertEqual(lead.decisions.last?.text, "PAY-1 waits on you: Shall I commit?")
        XCTAssertEqual(lead.decisions.first?.text, "Watching qa PAY-3 in QA.")
        XCTAssertTrue(lead.decisions.last!.standsOut)
        lead.observe([report("a", "PAY-1", "working", minutes: 3), report("c", "qa PAY-3", "idle", minutes: 4)], now: t0.addingTimeInterval(240))
        XCTAssertEqual(lead.decisions.prefix(2).map(\.kind).sorted { $0.rawValue < $1.rawValue }, [.finished, .resumed])
    }

    func testWaitingListsSessionsThenTasks() {
        let lead = primed([report("a", "PAY-1", "waiting", line: "Which branch?"), report("b", "PAY-2", "working")])
        let items = lead.waiting(tasks: [TaskReport(id: "T-9", key: "PAY-9", title: "Refunds", need: "Answer Elif")])
        XCTAssertEqual(items.map(\.id), ["session:a", "task:T-9"])
        XCTAssertEqual(items[0].need, "Which branch?")
        XCTAssertEqual(items[0].context, "Task · PAY-1")
        XCTAssertEqual(lead.headline(tasks: []), "One thing waits on you.")
    }

    func testStopHoldsUntilTheSessionMovesAgainByItself() {
        var lead = primed([report("a", "PAY-1", "working")])
        let outcome = lead.perform(.stop("a"), by: .you, now: t0)
        XCTAssertTrue(outcome.allowed)
        XCTAssertEqual(outcome.effect, .stop(sessionId: "a"))
        XCTAssertEqual(lead.session("a")?.state, .stopped)
        // Still writing for a moment: the hold stays.
        lead.observe([report("a", "PAY-1", "working", minutes: 1)], now: t0.addingTimeInterval(60))
        XCTAssertEqual(lead.session("a")?.state, .stopped)
        // At rest, then working again: the engineer typed into it.
        lead.observe([report("a", "PAY-1", "waiting", minutes: 2)], now: t0.addingTimeInterval(120))
        XCTAssertEqual(lead.session("a")?.state, .stopped)
        lead.observe([report("a", "PAY-1", "working", minutes: 3)], now: t0.addingTimeInterval(180))
        XCTAssertEqual(lead.session("a")?.state, .working)
    }

    func testResumeSendsACarryOn() {
        var lead = primed([report("a", "PAY-1", "waiting")])
        _ = lead.perform(.queue("a"), by: .assistant, now: t0)
        XCTAssertEqual(lead.session("a")?.state, .queued)
        let outcome = lead.perform(.resume("a"), by: .assistant, now: t0)
        XCTAssertEqual(outcome.effect, .send(sessionId: "a", text: "Carry on from where you stopped.", mode: .comment))
        XCTAssertEqual(lead.session("a")?.state, .working)
        XCTAssertFalse(lead.perform(.resume("a"), by: .you, now: t0).allowed)
    }

    func testMessagesKeepTheMode() {
        var lead = primed([report("a", "PAY-1", "working")])
        XCTAssertFalse(lead.perform(.message("a", text: "  ", mode: .comment), by: .you, now: t0).allowed)
        let outcome = lead.perform(.message("a", text: "Use the v2 client", mode: .steer), by: .you, now: t0)
        XCTAssertEqual(outcome.effect, .send(sessionId: "a", text: "Use the v2 client", mode: .steer))
        XCTAssertEqual(lead.decisions.first?.text, "Turned PAY-1 (you): Use the v2 client")
        XCTAssertFalse(lead.perform(.message("gone", text: "hi", mode: .comment), by: .you, now: t0).allowed)
    }

    func testTheAssistantStartsSessionsOnlyWhenAllowed() {
        var lead = primed([])
        let held = lead.perform(.start(space: "qa", ref: "PAY-3", brief: "Write the acceptance tests"), by: .assistant, now: t0)
        XCTAssertFalse(held.allowed)
        XCTAssertNil(held.effect)
        XCTAssertEqual(lead.decisions.first?.kind, .held)
        // You can, always.
        let yours = lead.perform(.start(space: "qa", ref: "PAY-3", brief: "Write them"), by: .you, now: t0)
        XCTAssertEqual(yours.effect, .start(name: "qa PAY-3", brief: "Write them"))
        lead.policy.startsSessionsOnItsOwn = true
        XCTAssertTrue(lead.perform(.start(space: "qa", ref: "PAY-4", brief: "x"), by: .assistant, now: t0).allowed)
        XCTAssertFalse(lead.perform(.start(space: "nowhere", ref: "PAY-4", brief: "x"), by: .you, now: t0).allowed)
    }

    func testSmallDecisionsAreLeftToYouUntilAllowed() {
        XCTAssertFalse(LeadPolicy().smallDecisions)
        XCTAssertFalse(LeadPolicy().startsSessionsOnItsOwn)
        var lead = primed([report("a", "review PAY-1", "working")], small: false)
        let outcome = lead.perform(.stop("a"), by: .assistant, now: t0)
        XCTAssertFalse(outcome.allowed)
        XCTAssertEqual(lead.decisions.first?.text, "Would stop review PAY-1, but small decisions are left to you.")
        XCTAssertTrue(lead.perform(.stop("a"), by: .you, now: t0).allowed)
    }

    func testQuickRequests() {
        var lead = primed([
            report("r1", "review PAY-1", "working"), report("r2", "review PAY-2", "waiting"),
            report("q1", "qa PAY-3", "waiting"),
        ])
        _ = lead.perform(.queue("q1"), by: .you, now: t0)
        let paused = lead.handle(.pauseReviews, tasks: [], now: t0)
        XCTAssertEqual(paused.answer, "Stopped 1 review session.")
        XCTAssertEqual(lead.session("r1")?.state, .stopped)
        let qa = lead.handle(.startQA, tasks: [], now: t0)
        XCTAssertEqual(qa.answer, "Resumed 1 QA session.")
        let summary = lead.handle(.summarise, tasks: [TaskReport(id: "T-1", key: "PAY-9", title: "x")], now: t0).answer
        XCTAssertTrue(summary.contains("Review: 1 waiting on you, 1 stopped"), summary)
        XCTAssertTrue(summary.contains("QA: 1 working"), summary)
        XCTAssertTrue(summary.hasSuffix("2 wait on you."), summary)
    }

    func testUnspacedAndQuietSteps() {
        var lead = primed([report("x", nil, "idle"), report("a", "PAY-1", "working")])
        XCTAssertEqual(lead.unspaced.map(\.id), ["x"])
        XCTAssertEqual(lead.session("x")?.title, "pay")
        lead.note("Saved feedback for PAY-1.", session: "a", now: t0)
        _ = lead.perform(.stop("a"), by: .you, now: t0)
        lead.policy.quietSteps = true
        XCTAssertEqual(lead.shownDecisions.map(\.kind), [.stopped])
    }

    func testRecordKeepsTheKind() {
        var lead = primed([])
        let decision = lead.record(.stopped, session: "x", text: "Stop review PAY-1.", now: t0)
        XCTAssertEqual(lead.decisions.first, decision)
        XCTAssertEqual(decision.kind, .stopped)
    }

    func testTheLogIsCapped() {
        var lead = primed([])
        for n in 0..<(Orchestrator.keep + 20) { lead.note("n\(n)", now: t0) }
        XCTAssertEqual(lead.decisions.count, Orchestrator.keep)
        XCTAssertEqual(lead.decisions.first?.text, "n\(Orchestrator.keep + 19)")
        let restored = Orchestrator(decisions: lead.decisions)
        var next = restored
        XCTAssertEqual(next.note("later", now: t0).id, lead.decisions.first!.id + 1)
    }

    func testSessionRunDecodesLeniently() throws {
        let json = #"""
        {"steps":[{"id":1,"kind":"you","text":"Fix the rounding"},{"id":2,"kind":"tool","tool":"bash","text":"npm test"},
        {"id":3,"kind":"error","tool":"bash","text":"1 failing"},{"id":4,"kind":"error","tool":"edit","text":"no match"},
        {"id":5,"kind":"weird","text":"?"},{"id":6,"kind":"agent","text":"Shall I commit?"}],
        "changes":[{"path":"a.ts","added":3,"removed":1},{"path":"b.ts","added":2,"removed":0}],
        "terminal":[{"id":2,"command":"npm test","output":"1 failing","failed":true}]}
        """#
        let run = try JSONDecoder().decode(SessionRun.self, from: Data(json.utf8))
        XCTAssertEqual(run.steps.map(\.shape), [.you, .tool, .error, .error, .other, .agent])
        XCTAssertTrue(run.stuck)
        XCTAssertEqual(run.question, "Shall I commit?")
        XCTAssertEqual(run.totals.added, 5)
        XCTAssertEqual(run.totals.removed, 1)
        XCTAssertFalse(run.truncated)
        let empty = try JSONDecoder().decode(SessionRun.self, from: Data("{}".utf8))
        XCTAssertTrue(empty.steps.isEmpty)
        XCTAssertFalse(empty.stuck)
    }
}
