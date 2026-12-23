import Foundation

/// A space is where one kind of work lives: Task, Review, QA, On-call, and any the engineer adds. A session is opened in
/// a space and stays in it; its name says which (`review PAY-1312`).
public struct Space: Codable, Hashable, Identifiable, Sendable {
    /// The word a session's name starts with: lower case letters and digits only (`oncall`).
    public var id: String
    /// What the sidebar calls it.
    public var name: String
    /// An SF Symbol.
    public var symbol: String

    public init(id: String, name: String, symbol: String) {
        self.id = id
        self.name = name
        self.symbol = symbol
    }

    public static let task = Space(id: "task", name: "Task", symbol: "checklist")
    public static let review = Space(id: "review", name: "Review", symbol: "eye")
    public static let qa = Space(id: "qa", name: "QA", symbol: "checkmark.seal")
    public static let oncall = Space(id: "oncall", name: "On-call", symbol: "bell")

    /// The spaces a new Vision starts with.
    public static let defaults: [Space] = [task, review, qa, oncall]

    /// Offered, in this order, by "Add a space".
    public static let suggestions: [Space] = [
        Space(id: "search", name: "Search", symbol: "magnifyingglass"),
        Space(id: "analyze", name: "Analyze", symbol: "chart.bar"),
        Space(id: "docs", name: "Docs", symbol: "doc.text"),
    ]
}

public enum SpaceError: Error, Equatable, LocalizedError {
    case emptyName
    case taken(String)
    case lastOne
    case unknown(String)

    public var errorDescription: String? {
        switch self {
        case .emptyName: "Give the space a name with at least one letter or digit."
        case .taken(let name): "There is already a space called \(name)."
        case .lastOne: "Keep at least one space."
        case .unknown(let id): "There is no space \(id)."
        }
    }
}

/// The engineer's spaces, in the order the sidebar shows them.
public struct SpaceList: Codable, Hashable, Sendable {
    public private(set) var spaces: [Space]

    public init(_ spaces: [Space] = Space.defaults) {
        self.spaces = spaces.isEmpty ? Space.defaults : spaces
    }

    public var ids: [String] { spaces.map(\.id) }

    public func space(_ id: String?) -> Space? {
        guard let id else { return nil }
        return spaces.first { $0.id == id }
    }

    /// "On-call" → "oncall"; "Search 2" → "search2".
    public static func slug(_ name: String) -> String {
        String(name.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) && $0.isASCII })
    }

    /// The first suggestion not added yet.
    public var nextSuggestion: Space? {
        Space.suggestions.first { suggestion in !spaces.contains { $0.id == suggestion.id } }
    }

    @discardableResult
    public mutating func add(name: String, symbol: String? = nil) throws -> Space {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = Self.slug(trimmed)
        guard !id.isEmpty else { throw SpaceError.emptyName }
        guard !spaces.contains(where: { $0.id == id }) else { throw SpaceError.taken(trimmed) }
        let known = Space.suggestions.first { $0.id == id }
        let space = Space(id: id, name: trimmed, symbol: symbol ?? known?.symbol ?? "folder")
        spaces.append(space)
        return space
    }

    /// The name changes; the id stays, so the sessions already opened in it stay in it.
    public mutating func rename(_ id: String, to name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !Self.slug(trimmed).isEmpty else { throw SpaceError.emptyName }
        guard let index = spaces.firstIndex(where: { $0.id == id }) else { throw SpaceError.unknown(id) }
        spaces[index].name = trimmed
    }

    /// Moves a space up (-1) or down (+1) the list.
    public mutating func move(_ id: String, by offset: Int) {
        guard let from = spaces.firstIndex(where: { $0.id == id }) else { return }
        let to = min(max(from + offset, 0), spaces.count - 1)
        guard to != from else { return }
        let space = spaces.remove(at: from)
        spaces.insert(space, at: to)
    }

    /// Its sessions are not touched; they show under "Other" until a space with that id comes back.
    public mutating func remove(_ id: String) throws {
        guard spaces.contains(where: { $0.id == id }) else { throw SpaceError.unknown(id) }
        guard spaces.count > 1 else { throw SpaceError.lastOne }
        spaces.removeAll { $0.id == id }
    }
}

/// How a session's name says its space and what it works on: `<space> <ref>`. A bare issue key is a Task session, as
/// Vision has always named them.
public enum SessionName {
    public struct Parsed: Equatable, Sendable {
        public var space: String?
        public var ref: String?
    }

    /// A Jira-style key: `PAY-1312`.
    public static func isKey(_ text: Substring) -> Bool {
        text.wholeMatch(of: /[A-Za-z][A-Za-z0-9]*-\d+/) != nil
    }

    public static func parse(_ name: String?, spaces: [String]) -> Parsed {
        guard let name else { return Parsed() }
        let words = name.split(whereSeparator: \.isWhitespace)
        if words.count == 1, let only = words.first, isKey(only) {
            return Parsed(space: Space.task.id, ref: only.uppercased())
        }
        if words.count >= 2, let first = words.first {
            let space = first.lowercased()
            if spaces.contains(space) {
                let rest = words.dropFirst().joined(separator: " ")
                let ref = words.count == 2 && isKey(words[1]) ? rest.uppercased() : rest
                return Parsed(space: space, ref: ref)
            }
        }
        return Parsed(space: nil, ref: nil)
    }

    /// `review PAY-1312`. Task sessions too carry their space, so every name reads the same way.
    public static func make(space: String, ref: String) -> String {
        "\(space) \(ref.trimmingCharacters(in: .whitespacesAndNewlines))"
    }
}
