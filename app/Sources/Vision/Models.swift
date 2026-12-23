import AppKit
import Foundation
import Observation

enum TaskState: String, Codable, Sendable, CaseIterable {
    case waiting, later, done

    var label: String {
        switch self {
        case .waiting: "Waiting on you"
        case .later: "Can wait"
        case .done: "Done"
        }
    }
}

/// What kind of thing is bound. Open-ended: an extension can bring its own ("github").
struct BindingKind: RawRepresentable, Codable, Hashable, Sendable {
    var rawValue: String
    init(rawValue: String) { self.rawValue = rawValue }

    static let jira = BindingKind(rawValue: "jira")
    static let gitlab = BindingKind(rawValue: "gitlab")
    static let slack = BindingKind(rawValue: "slack")
    static let session = BindingKind(rawValue: "session")
}

struct Binding: Codable, Hashable, Sendable {
    var kind: BindingKind
    var ref: String
    var label: String
    /// The thing's own page on the web, when the extension that owns the kind knows it.
    var url: String?

    /// A Slack thread's ref is a channel id and a timestamp. Its label names it; the ref means nothing to a reader.
    var isOpaque: Bool { kind == .slack && ref.wholeMatch(of: /[A-Z0-9]{6,}:\d{10}\.\d{6}/) != nil }
    /// What to show for the thing bound.
    var name: String { isOpaque && !label.isEmpty ? label : ref }
}

/// What an extension says about an event beyond its words. GitLab puts the merge request's project here, and a comment's thread. Anything the app does
/// not understand is left out, so one extension's detail never stops a task from loading.
struct EventDetail: Codable, Hashable, Sendable {
    /// The note a reply follows.
    struct Quote: Codable, Hashable, Sendable {
        var who: String
        var excerpt: String
    }

    /// The binding the event came from, its project's full path ("group/project"), and a comment's discussion id.
    var ref: String?
    var project: String?
    var discussion: String?
    /// "session/store.go:83", or "General".
    var place: String?
    var answers: Quote?
    /// Where it can be read on the web. Jira puts the issue's page, or a comment on it, here.
    var url: String?

    init(from decoder: any Decoder) throws {
        let values = try? decoder.container(keyedBy: CodingKeys.self)
        ref = try? values?.decodeIfPresent(String.self, forKey: .ref)
        project = try? values?.decodeIfPresent(String.self, forKey: .project)
        discussion = try? values?.decodeIfPresent(String.self, forKey: .discussion)
        place = try? values?.decodeIfPresent(String.self, forKey: .place)
        answers = try? values?.decodeIfPresent(Quote.self, forKey: .answers)
        url = try? values?.decodeIfPresent(String.self, forKey: .url)
    }
}

struct FlowEvent: Codable, Identifiable, Hashable, Sendable {
    var id: Int
    var kind: String
    var source: String
    var who: String
    var text: String
    var note: String?
    var detail: EventDetail?
    var at: String
    /// Present on the cross-task stream only.
    var taskId: String?
    /// On the stream: it arrived from outside and has not been seen.
    var unread: Bool?
    /// On unread events: it was written as one that needs the engineer.
    var wakes: Bool?
}

/// A Vision task: the core item everything else binds to. Named `VTask` because `Task` is Swift's.
struct VTask: Codable, Identifiable, Hashable, Sendable {
    var id: String
    /// What it is called on screen: its Jira issue's key, or `id`. The core decides; `id` is what calls take.
    var key: String
    var title: String
    var state: TaskState
    var last: String
    var createdAt: String
    var updatedAt: String
    var bindings: [Binding]
    var flow: [FlowEvent]?
    /// What the task is waiting on you for, the oldest first.
    var asks: [Ask]?
    /// "you" or "asks": who put it in waiting, when that is known.
    var waitingBy: String?
    /// Events from outside that arrived since the flow was last seen.
    var unread: Int?
    var unreadCount: Int { unread ?? 0 }
    /// What it could bind too, newest first.
    var suggestions: [BindingSuggestion]?
}

struct AgentSession: Codable, Identifiable, Hashable, Sendable {
    var tool: String
    var id: String
    var name: String?
    var cwd: String
    var lastActivityAt: String
    /// "working", "waiting" (your move) or "idle": the core's guess from the session file.
    var state: String
    var role: String?
    var issue: String?
    var taskId: String?
    /// The space its name puts it in, and the last thing it said or did.
    var space: String?
    var lastLine: String?

    var title: String { name ?? URL(fileURLWithPath: cwd).lastPathComponent }
    var stateLabel: String { state == "waiting" ? "needs input" : state }
}

/// One line on the Watching screen, as an extension reports it.
struct WatchSource: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var label: String
    var on: Bool
    var detail: String
}

struct ChatMessage: Identifiable, Hashable {
    enum Role { case user, assistant, problem }
    let id = UUID()
    var role: Role
    var text: String
    var pending = false
    var images: [Attachment] = []
    /// What the assistant read or ran for this answer, and the request its news is matched by.
    var tools: [ToolCall] = []
    var request: String?
}

/// The time relative labels are written against. A view that reads it while drawing is drawn again when it moves, so a
/// "now" does not stay "now" for as long as nothing else changes on the screen.
@MainActor
@Observable
final class Clock {
    static let shared = Clock()
    private(set) var now = Date.now
    @ObservationIgnored private var timer: Timer?

    /// Often enough that a label is never more than a quarter of a minute behind. Not started in a snapshot run, whose
    /// pictures must not depend on when they were taken.
    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { _ in
            Task { @MainActor in Clock.shared.move() }
        }
        // A timer does not fire while the Mac sleeps; coming back, the labels are right at once.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in Clock.shared.move() }
        }
    }

    func move(to date: Date = .now) { now = date }
}

enum Rel {
    /// Against the app's clock, so the view that asks is drawn again as time passes.
    @MainActor static func ago(_ iso: String) -> String { ago(iso, now: max(Clock.shared.now, .now)) }

    /// "now", "9m", "2h", "3d" from an ISO 8601 timestamp.
    static func ago(_ iso: String, now: Date) -> String {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let date = parser.date(from: iso) else { return "" }
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        switch seconds {
        case ..<60: return "now"
        case ..<3600: return "\(seconds / 60)m"
        case ..<86400: return "\(seconds / 3600)h"
        default: return "\(seconds / 86400)d"
        }
    }
}
