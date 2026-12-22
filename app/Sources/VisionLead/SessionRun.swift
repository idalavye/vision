import Foundation

/// A session's run as the core reads it from the session file: what it said, read, ran and changed. Shown only in the
/// app; none of it goes to the AI service.
public struct SessionRun: Decodable, Hashable, Sendable {
    public struct Step: Decodable, Hashable, Identifiable, Sendable {
        public enum Kind: String, Sendable {
            /// The engineer's message, or one Vision passed on.
            case you
            /// The agent's own words.
            case agent
            /// A tool it called: read, edit, bash.
            case tool
            /// A subagent it handed work to.
            case subagent
            /// A tool that failed.
            case error
            case other
        }

        public var id: Int
        public var kind: String
        public var text: String
        /// The tool's name, for tool and subagent steps.
        public var tool: String?
        public var at: String?

        public var shape: Kind { Kind(rawValue: kind) ?? .other }

        public init(id: Int, kind: Kind, text: String, tool: String? = nil, at: String? = nil) {
            self.id = id
            self.kind = kind.rawValue
            self.text = text
            self.tool = tool
            self.at = at
        }
    }

    public struct FileChange: Decodable, Hashable, Identifiable, Sendable {
        public var path: String
        public var added: Int
        public var removed: Int
        public var id: String { path }

        public init(path: String, added: Int, removed: Int) {
            self.path = path
            self.added = added
            self.removed = removed
        }
    }

    public struct Command: Decodable, Hashable, Identifiable, Sendable {
        public var id: Int
        public var command: String
        public var output: String
        public var failed: Bool

        public init(id: Int, command: String, output: String, failed: Bool) {
            self.id = id
            self.command = command
            self.output = output
            self.failed = failed
        }
    }

    public var steps: [Step]
    public var changes: [FileChange]
    public var terminal: [Command]
    /// Older steps were left out.
    public var truncated: Bool

    public init(steps: [Step] = [], changes: [FileChange] = [], terminal: [Command] = [], truncated: Bool = false) {
        self.steps = steps
        self.changes = changes
        self.terminal = terminal
        self.truncated = truncated
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        steps = (try? values.decode([Step].self, forKey: .steps)) ?? []
        changes = (try? values.decode([FileChange].self, forKey: .changes)) ?? []
        terminal = (try? values.decode([Command].self, forKey: .terminal)) ?? []
        truncated = (try? values.decode(Bool.self, forKey: .truncated)) ?? false
    }

    private enum CodingKeys: String, CodingKey { case steps, changes, terminal, truncated }

    /// Lines added and removed over every file.
    public var totals: (added: Int, removed: Int) {
        changes.reduce((0, 0)) { ($0.0 + $1.added, $0.1 + $1.removed) }
    }

    /// The agent seems stuck: two of its last four tool steps failed.
    public var stuck: Bool {
        let recent = steps.filter { $0.shape == .tool || $0.shape == .error }.suffix(4)
        return recent.filter { $0.shape == .error }.count >= 2
    }

    /// The question the agent ended its turn on, when its last step is its own words ending in a question mark.
    public var question: String? {
        guard let last = steps.last, last.shape == .agent else { return nil }
        let text = last.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.hasSuffix("?") ? text : nil
    }
}
