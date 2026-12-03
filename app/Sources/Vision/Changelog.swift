import Foundation

// CHANGELOG.md, bundled with the app so "What's new" works offline. scripts/changelog.mjs reads the same shape.

struct ChangelogSection: Equatable, Sendable, Identifiable {
    /// "0.1.2", or "Unreleased".
    var version: String
    var date: String?
    var lines: [String]
    var id: String { version }
}

enum Changelog {
    static func parse(_ text: String) -> [ChangelogSection] {
        var sections: [ChangelogSection] = []
        var open = false
        for line in text.split(whereSeparator: \.isNewline) {
            if let heading = line.wholeMatch(of: /## (Unreleased|\d+\.\d+\.\d+)(?: - (\d{4}-\d{2}-\d{2}))?\s*/) {
                sections.append(ChangelogSection(version: String(heading.1), date: heading.2.map(String.init), lines: []))
                open = true
            } else if line.hasPrefix("## ") {
                open = false
            } else if open, line.hasPrefix("- ") {
                let words = line.dropFirst(2).trimmingCharacters(in: .whitespaces)
                if !words.isEmpty { sections[sections.count - 1].lines.append(words) }
            }
        }
        return sections
    }

    /// The versions that arrived with `running`: everything after `seen` up to it, newest first. With nothing seen,
    /// only `running`'s own.
    static func between(_ sections: [ChangelogSection], after seen: SemVer?, through running: SemVer) -> [ChangelogSection] {
        sections.filter { section in
            guard let version = SemVer(section.version), !section.lines.isEmpty, version <= running else { return false }
            guard let seen else { return version == running }
            return version > seen
        }
    }

    /// The bundle's copy; a build that is not a bundle reads the repository's.
    static func bundled(sourceFile: String = #filePath) -> [ChangelogSection] {
        // app/Sources/Vision/Changelog.swift → repository root
        let repository = URL(fileURLWithPath: sourceFile).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let file = Bundle.main.url(forResource: "CHANGELOG", withExtension: "md") ?? repository.appendingPathComponent("CHANGELOG.md")
        return (try? String(contentsOf: file, encoding: .utf8)).map(parse) ?? []
    }
}
