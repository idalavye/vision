import Foundation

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

    /// A Slack thread's ref is a channel id and a timestamp. Its label names it; the ref means nothing to a reader.
    var isOpaque: Bool { kind == .slack && ref.wholeMatch(of: /[A-Z0-9]{6,}:\d{10}\.\d{6}/) != nil }
    /// What to show for the thing bound.
    var name: String { isOpaque && !label.isEmpty ? label : ref }
}

struct FlowEvent: Codable, Identifiable, Hashable, Sendable {
    var id: Int
    var kind: String
    var source: String
    var who: String
    var text: String
    var note: String?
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
    var title: String
    var state: TaskState
    var last: String
    var createdAt: String
    var updatedAt: String
    var bindings: [Binding]
    var flow: [FlowEvent]?
    /// Events from outside that arrived since the flow was last seen.
    var unread: Int?
    var unreadCount: Int { unread ?? 0 }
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
}

enum Rel {
    /// "now", "9m", "2h", "3d" from an ISO 8601 timestamp.
    static func ago(_ iso: String, now: Date = .now) -> String {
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
