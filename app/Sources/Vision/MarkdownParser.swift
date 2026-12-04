import Foundation

// Markdown as people, models and GitLab bots write it, read into blocks and runs of text. Nothing here loads or runs
// anything: HTML is text (apart from comments, disclosures and plain tables), and a picture is a link to it.
//
// Inline syntax is Foundation's. Blocks are ours: Foundation has none that keep their shape, and a package would still
// leave the HTML, the previews and unfinished input to us.

indirect enum MDBlock: Equatable, Sendable {
    case paragraph(String)
    case heading(Int, String)
    /// Shown exactly as written, with no inline syntax read.
    case plain(String)
    case list([MDItem])
    case quote([MDBlock])
    case code(language: String, text: String)
    case rule
    case table(MDTable)
    case details(summary: String, blocks: [MDBlock])
}

struct MDItem: Equatable, Sendable {
    /// The number of an ordered item; nil for a bullet.
    var number: Int?
    /// Set on a task list item.
    var checked: Bool?
    var blocks: [MDBlock]
}

struct MDTable: Equatable, Sendable {
    enum Align: Equatable, Sendable { case left, center, right }
    var header: [String]
    var align: [Align]
    var rows: [[String]]
}

/// A stretch of inline text that looks one way.
struct MDRun: Equatable, Sendable {
    var text: String
    var bold = false
    var italic = false
    var strike = false
    var code = false
    /// Only ever an http or https address.
    var link: URL?
}

enum Markdown {
    /// Beyond this a text is shown as written: nobody reads that far, and it must not stall the window.
    static let longest = 200_000
    /// Quotes, lists and disclosures nested deeper than this are shown as written.
    static let deepest = 8
    /// A table wider or larger than this would be unreadable as one, so its source is shown, which scrolls sideways.
    static let mostColumns = 8
    static let mostCells = 600

    static func parse(_ source: String) -> [MDBlock] {
        let text = source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        guard text.utf8.count <= longest else { return [.plain(text)] }
        let lines = withoutComments(text.replacingOccurrences(of: "\t", with: "    ")).components(separatedBy: "\n")
        return blocks(lines, depth: 0)
    }

    /// The address, if it is one that may be opened.
    static func safe(_ url: URL?) -> URL? {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host() != nil else { return nil }
        return url
    }

    // MARK: - HTML comments

    /// Drops `<!-- … -->`, except in code. One that is never closed stays as written, so that it hides nothing.
    private static func withoutComments(_ text: String) -> String {
        guard text.contains("<!--") else { return text }
        let lines = text.components(separatedBy: "\n")
        // The last line that closes one, so that an opening after it is known to be unfinished without looking ahead.
        let lastClose = lines.lastIndex { $0.contains("-->") } ?? -1
        var out: [String] = []
        var inside = false
        var fence: Fence?
        for (index, line) in lines.enumerated() {
            if !inside {
                if let open = fence {
                    if open.closes(line) { fence = nil }
                    out.append(line)
                    continue
                }
                if let open = Fence(line) {
                    fence = open
                    out.append(line)
                    continue
                }
            }
            var kept = ""
            var rest = Substring(line)
            var dropped = inside
            // Where this line's last "-->" is, found once.
            let closing = line.range(of: "-->", options: .backwards)?.lowerBound
            while !rest.isEmpty {
                if inside {
                    guard let end = rest.range(of: "-->") else { rest = ""; break }
                    rest = rest[end.upperBound...]
                    inside = false
                    continue
                }
                guard let at = rest.firstIndex(where: { $0 == "`" || $0 == "<" }) else { break }
                kept += rest[..<at]
                rest = rest[at...]
                if rest.first == "`" {
                    let ticks = rest.prefix { $0 == "`" }
                    let after = rest[ticks.endIndex...]
                    // A code span runs to the next run of as many backticks.
                    if let close = after.range(of: String(ticks)) {
                        kept += rest[..<close.upperBound]
                        rest = rest[close.upperBound...]
                    } else {
                        kept += ticks
                        rest = after
                    }
                } else if rest.hasPrefix("<!--"), index < lastClose || closing.map({ $0 >= rest.index(rest.startIndex, offsetBy: 4) }) == true {
                    rest = rest.dropFirst(4)
                    inside = true
                    dropped = true
                } else {
                    kept.append("<")
                    rest = rest.dropFirst()
                }
            }
            kept += rest
            // A line that was only a comment leaves no empty line behind to break what surrounds it.
            if !(dropped && kept.allSatisfy(\.isWhitespace)) { out.append(kept) }
        }
        return out.joined(separator: "\n")
    }

    // MARK: - Blocks

    private struct Fence {
        let mark: Character
        let count: Int
        let indent: Int
        let language: String

        init?(_ line: String) {
            let indent = line.prefix { $0 == " " }.count
            let body = line.dropFirst(indent)
            guard let mark = body.first, mark == "`" || mark == "~" else { return nil }
            let count = body.prefix { $0 == mark }.count
            let info = body.dropFirst(count).trimmingCharacters(in: .whitespaces)
            // "```a```" on one line is a code span, not a fence.
            guard count >= 3, mark != "`" || !info.contains("`") else { return nil }
            (self.mark, self.count, self.indent) = (mark, count, indent)
            language = String(info.prefix { !$0.isWhitespace && $0 != "{" })
        }

        func closes(_ line: String) -> Bool {
            let body = line.trimmingCharacters(in: .whitespaces)
            return body.count >= count && body.allSatisfy { $0 == mark }
        }
    }

    private struct Marker {
        var indent: Int
        var number: Int?
        /// Where the item's words start, and so where the lines that belong to it are indented to.
        var content: Int
        var rest: String

        init?(_ line: String) {
            // Looked at first: most lines are not items, and the match costs more than this.
            guard let start = line.first(where: { $0 != " " }), "-*+".contains(start) || start.isNumber,
                  let match = line.prefixMatch(of: #/( *)([-*+]|\d{1,9}[.)])( +|$)/#) else { return nil }
            indent = match.1.count
            number = Int(match.2.dropLast())
            // Five or more spaces after the marker are the content's own indent.
            let gap = match.3.count > 4 || match.3.isEmpty ? 1 : match.3.count
            content = indent + match.2.count + gap
            rest = String(line.dropFirst(min(content, line.count)))
        }
    }

    private static func isBlank(_ line: String) -> Bool { line.allSatisfy(\.isWhitespace) }
    private static func indent(_ line: String) -> Int { line.prefix { $0 == " " }.count }
    private static func isRule(_ line: String) -> Bool {
        guard indent(line) < 4 else { return false }
        let marks = line.filter { $0 != " " }
        guard marks.count >= 3, let first = marks.first, "-*_".contains(first) else { return false }
        return marks.allSatisfy { $0 == first }
    }

    private static func heading(_ line: String) -> (Int, String)? {
        guard line.first(where: { $0 != " " }) == "#", let match = line.wholeMatch(of: #/ {0,3}(#{1,6})(?: +(.*?))?(?: +#+)? */#) else { return nil }
        return (match.1.count, match.2.map(String.init) ?? "")
    }

    private static func quoted(_ line: String) -> String? {
        guard indent(line) < 4 else { return nil }
        var body = line.drop { $0 == " " }
        guard body.first == ">" else { return nil }
        body = body.dropFirst()
        if body.first == " " { body = body.dropFirst() }
        return String(body)
    }

    private static func opensTag(_ line: String, _ tag: String) -> Bool {
        let body = line.drop { $0 == " " }.prefix(tag.count + 2).lowercased()
        return body == "<\(tag)>" || body == "<\(tag) "
    }

    /// For each line that opens `tag`, the line that closes it. Found in one pass, so that many unclosed ones cost no
    /// more than one.
    private static func pairs(_ lines: [String], _ tag: String) -> [Int: Int] {
        guard lines.contains(where: { opensTag($0, tag) }) else { return [:] }
        var open: [Int] = []
        var found: [Int: Int] = [:]
        var fence: Fence?
        for (index, line) in lines.enumerated() {
            if let inside = fence {
                if inside.closes(line) { fence = nil }
                continue
            }
            if let start = Fence(line) {
                fence = start
                continue
            }
            let lower = line.lowercased()
            guard lower.contains(tag) else { continue }
            // Only an opening at the start of a line makes a block; one inside a sentence still has to be matched.
            var rest = Substring(lower)
            var first = true
            while let at = rest.range(of: "<") {
                let before = rest[..<at.lowerBound]
                rest = rest[at.upperBound...]
                if rest.hasPrefix("\(tag)>") || rest.hasPrefix("\(tag) ") {
                    open.append(first && before.allSatisfy { $0 == " " } ? index : -1)
                } else if rest.hasPrefix("/\(tag)>"), let start = open.popLast(), start >= 0 {
                    found[start] = index
                }
                first = false
            }
        }
        return found
    }

    /// Whether this line ends a paragraph by starting something else.
    private static func starts(_ line: String, next: String?) -> Bool {
        if Fence(line) != nil || heading(line) != nil || isRule(line) || quoted(line) != nil { return true }
        if let marker = Marker(line), indent(line) < 4, !marker.rest.isEmpty, marker.number == nil || marker.number == 1 { return true }
        if let next, line.contains("|"), alignment(next)?.count == cells(line).count { return true }
        return false
    }

    private static func blocks(_ lines: [String], depth: Int) -> [MDBlock] {
        guard depth < deepest else {
            let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? [] : [.plain(text)]
        }
        var lines = lines
        var out: [MDBlock] = []
        var paragraph: [String] = []
        let details = pairs(lines, "details")
        let tables = pairs(lines, "table")
        var index = 0

        func flush() {
            let text = paragraph.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { out.append(.paragraph(text)) }
            paragraph = []
        }

        /// The lines from an opening tag to its closing one. What follows the closing tag is left to be read next.
        func take(through end: Int, closing tag: String) -> String {
            var part = Array(lines[index...end])
            if let close = part[part.count - 1].range(of: "</\(tag)>", options: [.backwards, .caseInsensitive]) {
                let after = String(part[part.count - 1][close.upperBound...])
                part[part.count - 1] = String(part[part.count - 1][..<close.upperBound])
                // `end` is put back in the list to be read as the next line.
                if !isBlank(after) {
                    lines[end] = after
                    index = end
                    return part.joined(separator: "\n")
                }
            }
            index = end + 1
            return part.joined(separator: "\n")
        }

        while index < lines.count {
            let line = lines[index]
            let next = index + 1 < lines.count ? lines[index + 1] : nil

            if isBlank(line) {
                flush()
                index += 1
            } else if let fence = Fence(line) {
                flush()
                index += 1
                var code: [String] = []
                // A fence that is not closed yet holds everything after it.
                while index < lines.count, !fence.closes(lines[index]) {
                    code.append(String(lines[index].dropFirst(min(fence.indent, indent(lines[index])))))
                    index += 1
                }
                if index < lines.count { index += 1 } else {
                    while code.last.map(isBlank) == true { code.removeLast() }
                }
                out.append(.code(language: fence.language, text: code.joined(separator: "\n")))
            } else if opensTag(line, "details"), let end = details[index], end >= index {
                flush()
                out.append(disclosure(take(through: end, closing: "details"), depth: depth))
            } else if opensTag(line, "table"), let end = tables[index], end >= index {
                flush()
                out.append(htmlTable(take(through: end, closing: "table")))
            } else if indent(line) >= 4, paragraph.isEmpty {
                var code: [String] = []
                while index < lines.count, isBlank(lines[index]) || indent(lines[index]) >= 4 {
                    code.append(String(lines[index].dropFirst(4)))
                    index += 1
                }
                while code.last.map(isBlank) == true { code.removeLast() }
                out.append(.code(language: "", text: code.joined(separator: "\n")))
            } else if let (level, text) = heading(line) {
                flush()
                out.append(.heading(level, text))
                index += 1
            } else if !paragraph.isEmpty, line.contains("---") || line.contains("==="), line.wholeMatch(of: #/ {0,3}(={3,}|-{3,}) */#) != nil {
                // Three or more: a single "-" under a line is more often a list being typed.
                let text = paragraph.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                paragraph = []
                out.append(.heading(line.contains("=") ? 1 : 2, text))
                index += 1
            } else if isRule(line) {
                flush()
                out.append(.rule)
                index += 1
            } else if quoted(line) != nil {
                flush()
                var inner: [String] = []
                while index < lines.count {
                    if let text = quoted(lines[index]) {
                        inner.append(text)
                    } else if let last = inner.last, !isBlank(last), !isBlank(lines[index]), Fence(last) == nil,
                              !starts(lines[index], next: nil) {
                        // A wrapped line without its ">" still belongs to the quote.
                        inner.append(lines[index])
                    } else {
                        break
                    }
                    index += 1
                }
                out.append(.quote(blocks(inner, depth: depth + 1)))
            } else if let marker = Marker(line), indent(line) < 4, paragraph.isEmpty || (!marker.rest.isEmpty && (marker.number == nil || marker.number == 1)) {
                flush()
                out.append(list(lines, from: &index, first: marker, depth: depth))
            } else if let next, line.contains("|"), let align = alignment(next), align.count == cells(line).count {
                flush()
                let header = cells(line)
                var rows: [[String]] = []
                let start = index
                index += 2
                while index < lines.count, lines[index].contains("|"), !isBlank(lines[index]), quoted(lines[index]) == nil, Fence(lines[index]) == nil {
                    var row = cells(lines[index])
                    row = Array(row.prefix(header.count)) + Array(repeating: "", count: max(0, header.count - row.count))
                    rows.append(row)
                    index += 1
                }
                if header.count > mostColumns || header.count * (rows.count + 1) > mostCells {
                    out.append(.code(language: "table", text: lines[start..<index].joined(separator: "\n")))
                } else {
                    out.append(.table(MDTable(header: header, align: align, rows: rows)))
                }
            } else {
                paragraph.append(String(line.drop { $0 == " " }))
                index += 1
            }
        }
        flush()
        return out
    }

    /// The items of one list, starting at `first`. Each item's lines are read as blocks of their own.
    private static func list(_ lines: [String], from index: inout Int, first: Marker, depth: Int) -> MDBlock {
        var items: [MDItem] = []
        var marker = first
        while true {
            var inner = [marker.rest]
            index += 1
            while index < lines.count {
                let line = lines[index]
                if isBlank(line) {
                    // A blank line stays in the item only when more of it follows.
                    var ahead = index + 1
                    while ahead < lines.count, isBlank(lines[ahead]) { ahead += 1 }
                    guard ahead < lines.count, indent(lines[ahead]) >= marker.content else { break }
                    inner.append("")
                } else if indent(line) >= marker.content {
                    inner.append(String(line.dropFirst(marker.content)))
                } else if let other = Marker(line), other.indent > marker.indent {
                    // Nested by less than the words' column, which many writers do.
                    inner.append(String(line.dropFirst(min(indent(line), marker.content))))
                } else if Marker(line) == nil, let last = inner.last, !isBlank(last), !starts(line, next: nil) {
                    inner.append(String(line.drop { $0 == " " }))
                } else {
                    break
                }
                index += 1
            }
            var checked: Bool?
            if let box = inner[0].prefixMatch(of: /\[([ xX])\](?: +|$)/) {
                checked = box.1 != " "
                inner[0] = String(inner[0][box.range.upperBound...])
            }
            items.append(MDItem(number: marker.number, checked: checked, blocks: blocks(inner, depth: depth + 1)))

            var ahead = index
            while ahead < lines.count, isBlank(lines[ahead]) { ahead += 1 }
            guard ahead < lines.count, !isRule(lines[ahead]), let following = Marker(lines[ahead]),
                  following.indent < marker.content, following.indent <= first.indent + 3,
                  (following.number == nil) == (first.number == nil) else { break }
            index = ahead
            marker = following
        }
        return .list(items)
    }

    // MARK: - Tables

    private static func cells(_ line: String) -> [String] {
        var body = Substring(line.trimmingCharacters(in: .whitespaces))
        if body.first == "|" { body = body.dropFirst() }
        if body.last == "|", !body.hasSuffix("\\|") { body = body.dropLast() }
        var cells: [String] = []
        var cell = ""
        var escaped = false
        for character in body {
            if escaped {
                // "\|" is a bar in a cell; every other escape is left for the inline reader.
                cell += character == "|" ? "|" : "\\\(character)"
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "|" {
                cells.append(cell.trimmingCharacters(in: .whitespaces))
                cell = ""
            } else {
                cell.append(character)
            }
        }
        if escaped { cell += "\\" }
        cells.append(cell.trimmingCharacters(in: .whitespaces))
        return cells
    }

    private static func alignment(_ line: String) -> [MDTable.Align]? {
        guard line.contains("-"), line.contains("|"), line.allSatisfy({ " |:-".contains($0) }) else { return nil }
        let parts = cells(line)
        guard parts.allSatisfy({ $0.wholeMatch(of: /:?-+:?/) != nil }) else { return nil }
        return parts.map { $0.hasPrefix(":") && $0.hasSuffix(":") ? .center : $0.hasSuffix(":") ? .right : .left }
    }

    // MARK: - The HTML GitLab bots send

    private static func disclosure(_ html: String, depth: Int) -> MDBlock {
        var body = Substring(html)
        if let open = body.firstIndex(of: ">") { body = body[body.index(after: open)...] }
        if let close = body.range(of: "</details>", options: [.backwards, .caseInsensitive]) { body = body[..<close.lowerBound] }
        var summary = "Details"
        let trimmed = body.drop { $0.isWhitespace }
        if opensTag(String(trimmed.prefix(10)), "summary"), let open = trimmed.firstIndex(of: ">"),
           let close = trimmed.range(of: "</summary>", options: .caseInsensitive), open < close.lowerBound {
            let words = unmarked(String(trimmed[trimmed.index(after: open)..<close.lowerBound]))
                .replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
            if !words.isEmpty { summary = words }
            body = trimmed[close.upperBound...]
        }
        var lines = String(body).components(separatedBy: "\n")
        // Bots indent what is inside their tags; that indent is not a code block.
        let shared = lines.filter { !isBlank($0) }.map(indent).min() ?? 0
        lines = lines.map { String($0.dropFirst(min(shared, indent($0)))) }
        return .details(summary: summary, blocks: blocks(lines, depth: depth + 1))
    }

    /// The HTML that only says how words look, turned into the same in Markdown. Any other tag stays as written.
    private static func unmarked(_ html: String) -> String {
        var text = html
        func swap(_ pattern: String, _ replacement: String) {
            text = text.replacingOccurrences(of: "(?i)" + pattern, with: replacement, options: .regularExpression)
        }
        swap(#"<br\s*/?>"#, "\n")
        swap(#"<code\b[^<>]*>([^<`]*)</code>"#, "`$1`")
        swap(#"</?(b|strong)(\s[^<>]*)?>"#, "**")
        swap(#"</?(i|em)(\s[^<>]*)?>"#, "*")
        swap(#"<a\s[^<>]*?href="([^"<>\s]*)"[^<>]*>([^<]*)</a>"#, "[$2]($1)")
        swap(#"<img\s[^<>]*?src="([^"<>\s]*)"[^<>]*?alt="([^"<>]*)"[^<>]*>"#, "![$2]($1)")
        swap(#"<img\s[^<>]*?alt="([^"<>]*)"[^<>]*?src="([^"<>\s]*)"[^<>]*>"#, "![$1]($2)")
        swap(#"<img\s[^<>]*?src="([^"<>\s]*)"[^<>]*>"#, "![]($1)")
        swap(#"</?(p|div|span|sub|sup|ul|ol|h[1-6])(\s[^<>]*)?/?>"#, "")
        swap(#"<li(\s[^<>]*)?>"#, "• ")
        swap(#"</li>"#, "\n")
        return text
    }

    /// A table of plain rows and cells. One with spans or tables inside it is shown as its words.
    private static func htmlTable(_ html: String) -> MDBlock {
        let rows = html.matches(of: /(?s)<(?:tr|TR)\b[^>]*>(.*?)<\/(?:tr|TR)\s*>/).map { row in
            row.1.matches(of: /(?s)<(?:t|T)([hdHD])\b[^>]*>(.*?)<\/(?:t|T)[hdHD]\s*>/).map { cell in
                (head: cell.1.lowercased() == "h", text: unmarked(String(cell.2)).trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }.filter { !$0.isEmpty }
        let columns = rows.map(\.count).max() ?? 0
        let simple = columns > 0 && columns <= mostColumns && columns * rows.count <= mostCells
            && html.lowercased().components(separatedBy: "<table").count == 2
            && html.range(of: #"(?i)\s(row|col)span\s*="#, options: .regularExpression) == nil
        guard simple else {
            let words = unmarked(html.replacingOccurrences(of: #"(?i)</t[dh]\s*>"#, with: "  ", options: .regularExpression))
                .replacingOccurrences(of: #"(?i)</?(table|thead|tbody|tfoot|tr|td|th|caption|colgroup|col)(\s[^<>]*)?/?>"#, with: "", options: .regularExpression)
            return .plain(words.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "\n"))
        }
        func padded(_ row: [(head: Bool, text: String)]) -> [String] {
            row.map(\.text) + Array(repeating: "", count: columns - row.count)
        }
        let headed = rows[0].allSatisfy(\.head)
        return .table(MDTable(header: headed ? padded(rows[0]) : [], align: Array(repeating: .left, count: columns),
                              rows: rows.dropFirst(headed ? 1 : 0).map(padded)))
    }

    // MARK: - Inline

    private static let emoji = [
        "+1": "👍", "-1": "👎", "thumbsup": "👍", "thumbsdown": "👎", "tada": "🎉", "rocket": "🚀", "eyes": "👀",
        "warning": "⚠️", "white_check_mark": "✅", "heavy_check_mark": "✔️", "x": "❌", "heart": "❤️", "smile": "😄",
        "bug": "🐛", "fire": "🔥", "sparkles": "✨", "raised_hands": "🙌", "memo": "📝", "bulb": "💡", "lock": "🔒",
        "construction": "🚧", "information_source": "ℹ️", "robot": "🤖", "wave": "👋", "pray": "🙏", "100": "💯",
        "rotating_light": "🚨", "question": "❓", "exclamation": "❗", "green_circle": "🟢", "red_circle": "🔴", "yellow_circle": "🟡",
    ]

    private static func withEmoji(_ text: String) -> String {
        guard text.contains(":") else { return text }
        var out = ""
        var rest = Substring(text)
        while let match = rest.firstMatch(of: /:([a-z0-9_+\-]+):/) {
            if let symbol = emoji[String(match.1)] {
                out += rest[..<match.range.lowerBound] + symbol
                rest = rest[match.range.upperBound...]
            } else {
                // Left as it is. Its closing colon may open the next one.
                let end = rest.index(before: match.range.upperBound)
                out += rest[..<end]
                rest = rest[end...]
            }
        }
        return out + rest
    }

    /// Bold, italic, struck, code and links. Unfinished syntax comes out as it was written.
    static func inline(_ source: String) -> [MDRun] {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        guard let parsed = try? AttributedString(markdown: source, options: options), !parsed.characters.isEmpty else {
            return source.isEmpty ? [] : [MDRun(text: source)]
        }
        var runs: [MDRun] = []
        for piece in parsed.runs {
            let intent = piece.inlinePresentationIntent ?? []
            var run = MDRun(text: String(parsed[piece.range].characters))
            run.bold = intent.contains(.stronglyEmphasized)
            run.italic = intent.contains(.emphasized)
            run.strike = intent.contains(.strikethrough)
            run.code = intent.contains(.code)
            if let image = piece.imageURL {
                // Never fetched: its words, leading to it.
                if run.text == "\u{FFFC}" || run.text.isEmpty { run.text = "image" }
                run.link = safe(piece.link ?? image)
            } else {
                run.link = safe(piece.link)
            }
            if !run.code { run.text = withEmoji(run.text) }
            runs.append(run)
        }
        return runs
    }

    // MARK: - One line

    /// The words of a text without its marks, on one line: for rows, quotes and notifications.
    static func preview(_ source: String) -> String {
        if let cached = previews.object(forKey: source as NSString) { return cached as String }
        // The core puts quotation marks around a comment it quotes; the comment starts inside them.
        let quoted = source.hasPrefix("“")
        var body = Substring(source.prefix(4_000))
        if quoted { body = body.dropFirst() }
        var words: [String] = []
        func line(_ text: String) {
            // A quote cut short, or put on one line, keeps its tags and half of its pairs of marks.
            let untagged = text.replacingOccurrences(of: #"(?i)</?(details|summary|table|thead|tbody|tr|td|th|br)(\s[^<>]*)?/?>"#, with: " ", options: .regularExpression)
            words.append(inline(untagged).map { $0.code ? $0.text : $0.text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "```", with: "").replacingOccurrences(of: "~~", with: "") }.joined())
        }
        func walk(_ blocks: [MDBlock]) {
            for block in blocks {
                switch block {
                case .paragraph(let text), .heading(_, let text): line(text)
                case .plain(let text): words.append(text)
                case .code(_, let text): words.append(text)
                case .quote(let inner): walk(inner)
                case .rule: break
                case .list(let items):
                    for item in items {
                        if let number = item.number { words.append("\(number).") }
                        walk(item.blocks)
                    }
                case .table(let table): ([table.header] + table.rows).forEach { $0.forEach(line) }
                case .details(let summary, let inner):
                    line(summary)
                    walk(inner)
                }
            }
        }
        walk(parse(String(body)))
        let result = (quoted ? "“" : "") + words.joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        previews.setObject(result as NSString, forKey: source as NSString)
        return result
    }

    nonisolated(unsafe) private static let previews: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 500
        return cache
    }()
}
