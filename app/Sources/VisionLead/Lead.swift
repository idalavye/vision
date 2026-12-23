import Foundation

/// One word for where a session stands. Only `waiting` stands out on screen.
public enum LeadState: String, Codable, CaseIterable, Sendable {
    case working, waiting, queued, stopped, done

    public var word: String {
        switch self {
        case .working: "Working"
        case .waiting: "Waiting on you"
        case .queued: "Queued"
        case .stopped: "Stopped"
        case .done: "Done"
        }
    }

    /// The sidebar's short form.
    public var short: String { self == .waiting ? "Your move" : word }

    /// The order the Live panel groups by: what needs you, then what runs, then the rest.
    public var rank: Int {
        switch self {
        case .waiting: 0
        case .working: 1
        case .queued: 2
        case .stopped: 3
        case .done: 4
        }
    }

    /// The core's guess from the session file: "working", "waiting" (your move) or "idle".
    public init(core: String) {
        switch core {
        case "working": self = .working
        case "waiting": self = .waiting
        default: self = .done
        }
    }
}

/// What the core says about one coding-agent session, reduced to what the lead needs.
public struct SessionReport: Hashable, Sendable {
    public var id: String
    public var tool: String
    public var name: String?
    public var cwd: String
    public var lastActivity: Date
    /// "working", "waiting" or "idle".
    public var coreState: String
    public var taskId: String?
    /// The last thing it said or did, one line.
    public var lastLine: String?
    /// It can be sent a message (its pi has Vision's extension and is connected).
    public var connected: Bool

    public init(id: String, tool: String = "pi", name: String?, cwd: String = "", lastActivity: Date, coreState: String, taskId: String? = nil, lastLine: String? = nil, connected: Bool = false) {
        self.id = id
        self.tool = tool
        self.name = name
        self.cwd = cwd
        self.lastActivity = lastActivity
        self.coreState = coreState
        self.taskId = taskId
        self.lastLine = lastLine
        self.connected = connected
    }
}

/// A session as the lead shows it: in its space, with one word of state.
public struct LeadSession: Identifiable, Hashable, Sendable {
    public var id: String
    public var tool: String
    /// What the sidebar calls it: the ref when there is one, else the session's own name or its folder.
    public var title: String
    public var name: String?
    public var ref: String?
    /// Nil when its name names no space the engineer has.
    public var space: String?
    public var state: LeadState
    public var lastLine: String
    public var lastActivity: Date
    public var taskId: String?
    public var cwd: String
    public var connected: Bool
}

/// A task waiting on the engineer, as the lead lists it beside the sessions.
public struct TaskReport: Hashable, Sendable {
    public var id: String
    public var key: String
    public var title: String
    /// What it waits on you for, when the task says.
    public var need: String?

    public init(id: String, key: String, title: String, need: String? = nil) {
        self.id = id
        self.key = key
        self.title = title
        self.need = need
    }
}

/// One line of "Waiting on you".
public struct WaitingItem: Identifiable, Hashable, Sendable {
    public enum Target: Hashable, Sendable {
        case session(String)
        case task(String)
    }

    public var target: Target
    public var ref: String?
    public var title: String
    public var need: String
    public var context: String

    public var id: String {
        switch target {
        case .session(let id): "session:\(id)"
        case .task(let id): "task:\(id)"
        }
    }
}

/// A line of the assistant's log. Newest first on screen.
public struct Decision: Identifiable, Hashable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// A session appeared, or the assistant started one.
        case started
        case stopped
        case resumed
        /// The assistant, or you through it, sent a session a message.
        case messaged
        case queued
        /// A session waits on you. The only kind that stands out.
        case needsYou
        case finished
        /// Something the assistant would have done but may not: it says why.
        case held
        case noted
    }

    public var id: Int
    public var at: Date
    public var kind: Kind
    public var sessionId: String?
    public var text: String

    public var standsOut: Bool { kind == .needsYou || kind == .held }

    public var symbol: String {
        switch kind {
        case .started: "play.circle"
        case .stopped: "stop.circle"
        case .resumed: "arrow.clockwise.circle"
        case .messaged: "text.bubble"
        case .queued: "clock"
        case .needsYou: "hand.raised"
        case .finished: "checkmark.circle"
        case .held: "exclamationmark.circle"
        case .noted: "circle"
        }
    }
}

/// How a message goes into a running session.
public enum MessageMode: String, Codable, Sendable {
    /// The agent keeps going and reads it when its current step ends.
    case comment
    /// The agent stops what it is doing and goes on in the new direction.
    case steer
}

/// Where the assistant's freedom ends. Every switch is off until the engineer turns it on, except small decisions.
public struct LeadPolicy: Codable, Hashable, Sendable {
    /// pi runs commands without asking, so the assistant starts sessions on its own only with this on.
    public var startsSessionsOnItsOwn = false
    /// It stops, resumes, queues and messages sessions without asking first. Off until the engineer turns it on: a
    /// message to a session can set pi running commands.
    public var smallDecisions = false
    /// macOS notifications only for what needs a decision.
    public var notifyOnlyDecisions = true
    /// Step summaries stay out of the log; decisions still show.
    public var quietSteps = false

    public init() {}
}

/// Who asked for an action.
public enum Actor: Sendable {
    case you, assistant
}

/// Everything the lead can do. Each one stays on this Mac. Anything that would leave it (a comment, an approval, a
/// merge, a Slack or Jira message) is not here: the assistant only drafts those, and the engineer sends them.
public enum LeadAction: Hashable, Sendable {
    case stop(String)
    case resume(String)
    case queue(String)
    case message(String, text: String, mode: MessageMode)
    /// A new session in a space, working on a ref, with a brief.
    case start(space: String, ref: String, brief: String)
}

/// What the app has to do through the core for an action that was allowed.
public enum LeadEffect: Hashable, Sendable {
    case send(sessionId: String, text: String, mode: MessageMode)
    case stop(sessionId: String)
    case start(name: String, brief: String)
}

public struct Outcome: Hashable, Sendable {
    public var allowed: Bool
    public var decision: Decision?
    public var effect: LeadEffect?
}

/// The ready requests under the assistant's message box.
public enum QuickRequest: String, CaseIterable, Sendable {
    case summarise, startQA, pauseReviews

    public var label: String {
        switch self {
        case .summarise: "Summarise everything"
        case .startQA: "Start the QA runs"
        case .pauseReviews: "Pause the reviews"
        }
    }
}
