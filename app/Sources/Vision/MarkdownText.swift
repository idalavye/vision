import AppKit
import SwiftUI

// Markdown on screen, in Vision's type and colours. Words are laid out by AppKit's text view, for what SwiftUI's Text
// has not got: indents that hold when a line wraps, tables and quote bars, an address on hover over a link, and one
// selection running through all of it. Code and disclosures are views of their own between those stretches.

/// A text that people or models wrote. Nothing in it is loaded or run; a link opens only when clicked.
struct MarkdownText: View {
    let source: String
    var size: CGFloat = 14
    var lineSpacing: CGFloat = 4
    var secondary = false
    /// As narrow as the words are, for a bubble; otherwise as wide as it is given.
    var hugs = false

    var body: some View {
        MarkdownSegments(segments: MarkdownRender.segments(source, MarkdownStyle(size: size, lineSpacing: lineSpacing, secondary: secondary)), size: size, hugs: hugs)
    }
}

extension EnvironmentValues {
    /// Disclosures start open: for the pictures of what is inside them.
    @Entry var markdownDetailsOpen = false
}

struct MarkdownStyle: Hashable {
    var size: CGFloat = 14
    var lineSpacing: CGFloat = 4
    var secondary = false
}

/// A stretch of a message that is drawn by one view.
struct MarkdownSegment {
    enum Kind {
        case words(NSAttributedString)
        case code(language: String, text: String, set: NSAttributedString)
        case details(summary: String, segments: [MarkdownSegment])
    }
    var kind: Kind
    /// How far in it sits, and inside how many quotes, for code and disclosures within a list or a quote.
    var indent: CGFloat = 0
    var quotes = 0
}

/// Blocks into attributed text. Each text is read and set once, however often the screen redraws it.
@MainActor
enum MarkdownRender {
    private final class Box {
        let segments: [MarkdownSegment]
        init(_ segments: [MarkdownSegment]) { self.segments = segments }
    }

    private static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 300
        return cache
    }()

    static func segments(_ source: String, _ style: MarkdownStyle) -> [MarkdownSegment] {
        let key = "\(style.size) \(style.lineSpacing) \(style.secondary)\n\(source)" as NSString
        if let cached = cache.object(forKey: key) { return cached.segments }
        var builder = Builder(style: style)
        builder.add(Markdown.parse(source), Place(secondary: style.secondary))
        builder.flush()
        cache.setObject(Box(builder.segments), forKey: key)
        return builder.segments
    }

    /// Where a block lands.
    private struct Place {
        /// Indent inside the innermost quote, and from the message's own edge.
        var indent: CGFloat = 0
        var offset: CGFloat = 0
        var quotes: [NSTextBlock] = []
        var secondary = false
        /// Inside a list item, where blocks sit closer together.
        var tight = false
    }

    private struct Builder {
        let style: MarkdownStyle
        var segments: [MarkdownSegment] = []
        private var buffer = NSMutableAttributedString()
        private var endsInTable = false

        init(style: MarkdownStyle) { self.style = style }

        private var gap: CGFloat { (style.size * 0.65).rounded() }

        mutating func flush() {
            guard buffer.length > 0 else { return }
            // The last line break would leave an empty line below. A table's last cell needs its own.
            if !endsInTable, buffer.string.hasSuffix("\n") { buffer.deleteCharacters(in: NSRange(location: buffer.length - 1, length: 1)) }
            closeGap(from: 0)
            segments.append(MarkdownSegment(kind: .words(NSAttributedString(attributedString: buffer))))
            buffer = NSMutableAttributedString()
            endsInTable = false
        }

        /// Takes the space from under the last paragraph written since `start`.
        private func closeGap(from start: Int) {
            guard buffer.length > start else { return }
            let range = (buffer.string as NSString).paragraphRange(for: NSRange(location: buffer.length - 1, length: 0))
            guard let current = buffer.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle,
                  let changed = current.mutableCopy() as? NSMutableParagraphStyle else { return }
            changed.paragraphSpacing = 0
            buffer.addAttribute(.paragraphStyle, value: changed, range: range)
        }

        mutating func add(_ blocks: [MDBlock], _ place: Place) {
            let after = place.tight ? 3 : gap
            let color = NSColor(place.secondary ? P.textSecondary : P.text)
            for block in blocks {
                switch block {
                case .paragraph(let source):
                    paragraph(inline(source, color: color), place, spacing: after)
                case .plain(let words):
                    paragraph(NSMutableAttributedString(string: words, attributes: [.font: NSFont.systemFont(ofSize: style.size), .foregroundColor: color]), place, spacing: after)
                case .heading(let level, let source):
                    // Modest: these are comments, not documents.
                    let size = style.size + CGFloat(max(0, 4 - level))
                    let words = inline(source, size: size, weight: .semibold, color: level > 4 ? NSColor(P.textSecondary) : color)
                    paragraph(words, place, spacing: min(after, 5), before: buffer.length > 0 ? (gap / 2).rounded() : 0)
                case .rule:
                    let line = NSTextBlock()
                    line.setContentWidth(100, type: .percentageValueType)
                    line.setWidth(1, type: .absoluteValueType, for: .border, edge: .minY)
                    line.setBorderColor(NSColor(P.border))
                    line.setWidth(place.indent, type: .absoluteValueType, for: .margin, edge: .minX)
                    line.setWidth(gap, type: .absoluteValueType, for: .margin, edge: .maxY)
                    var inside = place
                    inside.indent = 0
                    inside.quotes.append(line)
                    paragraph(NSMutableAttributedString(string: "\u{00A0}", attributes: [.font: NSFont.systemFont(ofSize: 1)]), inside, spacing: 0, lineSpacing: 0)
                case .quote(let inner):
                    let bar = NSTextBlock()
                    bar.setContentWidth(100, type: .percentageValueType)
                    bar.setWidth(3, type: .absoluteValueType, for: .border, edge: .minX)
                    bar.setBorderColor(NSColor(P.border), for: .minX)
                    bar.setWidth(10, type: .absoluteValueType, for: .padding, edge: .minX)
                    bar.setWidth(place.indent, type: .absoluteValueType, for: .margin, edge: .minX)
                    bar.setWidth(after, type: .absoluteValueType, for: .margin, edge: .maxY)
                    var inside = place
                    inside.indent = 0
                    inside.offset += 13
                    inside.quotes.append(bar)
                    inside.secondary = true
                    let start = buffer.length
                    add(inner, inside)
                    closeGap(from: start)
                case .list(let items):
                    list(items, place)
                    // The space under a list is that of what holds it: a message's, or a list item's.
                    openGap(after)
                case .table(let table):
                    set(table, place, color: color)
                case .code(let language, let text):
                    flush()
                    let set = NSAttributedString(string: text, attributes: [
                        .font: NSFont.monospacedSystemFont(ofSize: style.size - 2, weight: .regular), .foregroundColor: NSColor(P.text),
                    ])
                    segments.append(MarkdownSegment(kind: .code(language: language, text: text, set: set), indent: place.offset, quotes: place.quotes.count))
                case .details(let summary, let inner):
                    flush()
                    var within = Builder(style: style)
                    within.add(inner, Place(secondary: place.secondary))
                    within.flush()
                    segments.append(MarkdownSegment(kind: .details(summary: Markdown.preview(summary), segments: within.segments), indent: place.offset, quotes: place.quotes.count))
                }
            }
        }

        private func openGap(_ space: CGFloat) {
            guard buffer.length > 0 else { return }
            let range = (buffer.string as NSString).paragraphRange(for: NSRange(location: buffer.length - 1, length: 0))
            guard let current = buffer.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle,
                  let changed = current.mutableCopy() as? NSMutableParagraphStyle else { return }
            changed.paragraphSpacing = space
            buffer.addAttribute(.paragraphStyle, value: changed, range: range)
        }

        private mutating func list(_ items: [MDItem], _ place: Place) {
            let bullets = ["•", "◦", "▪"]
            let font = NSFont.monospacedDigitSystemFont(ofSize: style.size, weight: .regular)
            let widest = items.compactMap(\.number).max().map { ("\($0)." as NSString).size(withAttributes: [.font: font]).width }
            let width = max(18, ((widest ?? 0) + 7).rounded(.up))
            // A list that starts at 3 counts on from 3, however its items are numbered after that.
            let first = items.first?.number
            let depth = Int(place.offset / 18)
            for (index, item) in items.enumerated() {
                let mark = item.checked.map { $0 ? "☑" : "☐" } ?? first.map { "\($0 + index)." } ?? bullets[depth % bullets.count]
                let marker = NSAttributedString(string: mark, attributes: [.font: font, .foregroundColor: NSColor(P.textSecondary)])
                var inside = place
                inside.tight = true
                inside.indent += width
                inside.offset += width
                var rest = item.blocks[...]
                if case .paragraph(let source) = rest.first {
                    paragraph(inline(source, color: NSColor(place.secondary ? P.textSecondary : P.text)), place, spacing: 3, marker: marker, hang: width)
                    rest = rest.dropFirst()
                } else {
                    paragraph(NSMutableAttributedString(), place, spacing: 3, marker: marker, hang: width)
                }
                add(Array(rest), inside)
            }
        }

        private mutating func paragraph(_ words: NSMutableAttributedString, _ place: Place, spacing: CGFloat, before: CGFloat = 0,
                                        marker: NSAttributedString? = nil, hang: CGFloat = 0, lineSpacing: CGFloat? = nil) {
            let whole = NSMutableAttributedString()
            if let marker {
                whole.append(marker)
                whole.append(NSAttributedString(string: "\t", attributes: marker.attributes(at: 0, effectiveRange: nil)))
            }
            whole.append(words)
            let ending = whole.length > 0 ? whole.attributes(at: whole.length - 1, effectiveRange: nil) : [.font: NSFont.systemFont(ofSize: style.size)]
            whole.append(NSAttributedString(string: "\n", attributes: ending.filter { $0.key == .font }))

            let text = whole.string as NSString
            var location = 0
            while location < text.length {
                let range = text.paragraphRange(for: NSRange(location: location, length: 0))
                let set = NSMutableParagraphStyle()
                set.lineSpacing = lineSpacing ?? style.lineSpacing
                set.textBlocks = place.quotes
                set.headIndent = place.indent + hang
                set.firstLineHeadIndent = location == 0 ? place.indent : place.indent + hang
                set.tabStops = hang > 0 ? [NSTextTab(textAlignment: .left, location: place.indent + hang)] : []
                set.paragraphSpacingBefore = location == 0 ? before : 0
                set.paragraphSpacing = NSMaxRange(range) == text.length ? spacing : 0
                whole.addAttribute(.paragraphStyle, value: set, range: range)
                location = NSMaxRange(range)
            }
            buffer.append(whole)
            endsInTable = false
        }

        private mutating func set(_ table: MDTable, _ place: Place, color: NSColor) {
            let layout = NSTextTable()
            layout.numberOfColumns = table.align.count
            layout.collapsesBorders = true
            layout.hidesEmptyCells = false
            layout.setWidth(gap, type: .absoluteValueType, for: .margin, edge: .maxY)
            layout.setWidth(place.indent, type: .absoluteValueType, for: .margin, edge: .minX)
            let rows = (table.header.isEmpty ? [] : [table.header]) + table.rows
            for (row, cells) in rows.enumerated() {
                let head = row == 0 && !table.header.isEmpty
                for (column, source) in cells.prefix(table.align.count).enumerated() {
                    let cell = NSTextTableBlock(table: layout, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
                    cell.setWidth(1, type: .absoluteValueType, for: .border)
                    cell.setBorderColor(NSColor(P.border))
                    for edge in [NSRectEdge.minX, .maxX] { cell.setWidth(8, type: .absoluteValueType, for: .padding, edge: edge) }
                    for edge in [NSRectEdge.minY, .maxY] { cell.setWidth(4, type: .absoluteValueType, for: .padding, edge: edge) }
                    if head { cell.backgroundColor = NSColor(P.bgSecondary) }
                    let words = inline(source, size: style.size - 1, weight: head ? .semibold : .regular, color: color)
                    words.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: style.size - 1)]))
                    let set = NSMutableParagraphStyle()
                    set.lineSpacing = 2
                    set.textBlocks = place.quotes + [cell]
                    set.alignment = switch table.align[column] {
                    case .left: .left
                    case .center: .center
                    case .right: .right
                    }
                    words.addAttribute(.paragraphStyle, value: set, range: NSRange(location: 0, length: words.length))
                    buffer.append(words)
                }
            }
            endsInTable = true
        }

        private func inline(_ source: String, size: CGFloat? = nil, weight: NSFont.Weight = .regular, color: NSColor) -> NSMutableAttributedString {
            let size = size ?? style.size
            let out = NSMutableAttributedString()
            for run in Markdown.inline(source) {
                var font = run.code
                    ? NSFont.monospacedSystemFont(ofSize: size - 1.5, weight: run.bold ? .semibold : .regular)
                    : NSFont.systemFont(ofSize: size, weight: run.bold ? .semibold : weight)
                if run.italic { font = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.italic)), size: font.pointSize) ?? font }
                var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
                if run.code { attributes[.backgroundColor] = NSColor(P.bgSecondary) }
                if run.strike { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                if let link = run.link {
                    attributes[.link] = link
                    // The address on hover: the words of a link can say anything.
                    attributes[.toolTip] = link.absoluteString
                }
                let piece = NSMutableAttributedString(string: run.text, attributes: attributes)
                if !run.code {
                    for range in Rich.references(in: run.text) {
                        piece.addAttributes([.font: NSFont.monospacedSystemFont(ofSize: size - 2, weight: .semibold), .backgroundColor: NSColor(P.primaryLight)],
                                            range: NSRange(range, in: run.text))
                    }
                }
                out.append(piece)
            }
            return out
        }
    }
}

// MARK: - Views

struct MarkdownSegments: View {
    let segments: [MarkdownSegment]
    let size: CGFloat
    var hugs = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // By position, so that what has been shown stays as it is while a text grows.
            ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                switch segment.kind {
                case .words(let words):
                    MarkdownWords(text: words, hugs: hugs)
                case .code(let language, let text, let set):
                    inset(segment) { CodeBlock(language: language, text: text, set: set) }
                case .details(let summary, let inner):
                    inset(segment) { Disclosure(summary: summary, segments: inner, size: size) }
                }
            }
        }
    }

    private func inset(_ segment: MarkdownSegment, @ViewBuilder content: () -> some View) -> some View {
        content()
            .padding(.leading, segment.indent)
            .overlay(alignment: .leading) {
                HStack(spacing: 10) {
                    ForEach(0..<segment.quotes, id: \.self) { _ in Rectangle().fill(P.border).frame(width: 3) }
                }
            }
    }
}

/// A fenced block: mono, scrolling sideways rather than wrapping, with a button that copies it.
private struct CodeBlock: View {
    let language: String
    let text: String
    let set: NSAttributedString
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language).font(.system(size: 11, design: .monospaced)).foregroundStyle(P.textSecondary).lineLimit(1)
                Spacer(minLength: 12)
                Button(copied ? "Copied" : "Copy") {
                    MarkdownClipboard.copy(text)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(2))
                        copied = false
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(P.primary)
                .accessibilityLabel("Copy code")
            }
            .padding(.horizontal, 10)
            .padding(.top, 7)
            ScrollView(.horizontal) {
                MarkdownWords(text: set, wraps: false)
                    .padding(.horizontal, 10)
                    .padding(.top, 5)
                    .padding(.bottom, 10)
            }
        }
        .background(P.bgSecondary, in: RoundedRectangle(cornerRadius: P.Radius.md))
        .overlay(RoundedRectangle(cornerRadius: P.Radius.md).strokeBorder(P.border))
    }
}

@MainActor
enum MarkdownClipboard {
    static var board = NSPasteboard.general

    static func copy(_ text: String) {
        board.clearContents()
        board.setString(text, forType: .string)
    }
}

/// `<details>`: closed until you open it.
private struct Disclosure: View {
    let summary: String
    let segments: [MarkdownSegment]
    let size: CGFloat
    @Environment(\.markdownDetailsOpen) private var startsOpen
    @State private var toggled: Bool?

    private var open: Bool { toggled ?? startsOpen }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { toggled = !open } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .bold)).frame(width: 10)
                    Text(Rich.text(summary, size: size)).font(.system(size: size, weight: .medium)).multilineTextAlignment(.leading)
                }
                .foregroundStyle(P.text)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(open ? "Open" : "Closed")
            if open {
                MarkdownSegments(segments: segments, size: size).padding(.leading, 16)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - The text view

struct MarkdownWords: NSViewRepresentable {
    let text: NSAttributedString
    var wraps = true
    var hugs = false

    func makeNSView(context: Context) -> MarkdownTextView { MarkdownTextView.make() }

    func updateNSView(_ view: MarkdownTextView, context: Context) { view.show(text, wraps: wraps) }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: MarkdownTextView, context: Context) -> CGSize? {
        let offered = proposal.width.flatMap { $0.isFinite ? max($0, 60) : nil }
        let used = view.fit(text, width: wraps ? offered ?? 2_000 : 100_000)
        return CGSize(width: !wraps || hugs || offered == nil ? used.width : offered ?? used.width, height: used.height)
    }
}

/// Read-only, selectable, and inert: it fetches nothing, takes no drops, and opens a link only when you click it.
final class MarkdownTextView: NSTextView, NSTextViewDelegate {
    /// How a clicked link is opened. A check puts its own here.
    static var open: (URL) -> Void = { NSWorkspace.shared.open($0) }

    private var shown: NSAttributedString?
    private var measured: (text: NSAttributedString, width: CGFloat, size: CGSize)?

    static func make() -> MarkdownTextView {
        // TextKit 1, which is the one that lays out tables and text blocks.
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        let view = MarkdownTextView(frame: .zero, textContainer: container)
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.linkTextAttributes = [.foregroundColor: NSColor(P.primary), .underlineStyle: NSUnderlineStyle.single.rawValue, .cursor: NSCursor.pointingHand]
        view.delegate = view
        return view
    }

    // Copied as words alone: the screen's colours would follow into whatever you paste them in.
    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] {
        super.writablePasteboardTypes.filter { !$0.rawValue.localizedCaseInsensitiveContains("rich text") && !$0.rawValue.localizedCaseInsensitiveContains("rtf") }
    }

    // A file dragged over a message is for whatever is under it.
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [] }

    // A force click on a link would preview its page, which is loading it without a click.
    override func quickLook(with event: NSEvent) {
        let at = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        let onLink = [at - 1, at].contains { $0 >= 0 && $0 < (textStorage?.length ?? 0) && textStorage?.attribute(.link, at: $0, effectiveRange: nil) != nil }
        if !onLink { super.quickLook(with: event) }
    }

    func show(_ text: NSAttributedString, wraps: Bool) {
        textContainer?.widthTracksTextView = wraps
        if !wraps { textContainer?.size = NSSize(width: 100_000, height: CGFloat.greatestFiniteMagnitude) }
        guard shown !== text else { return }
        shown = text
        // A text that only grew keeps what you had selected in it.
        let selected = selectedRange()
        textStorage?.setAttributedString(text)
        if selected.length > 0, NSMaxRange(selected) <= text.length { setSelectedRange(selected) }
    }

    /// The room `text` takes at `width`, worked out apart from the view so that asking does not disturb it.
    func fit(_ text: NSAttributedString, width: CGFloat) -> CGSize {
        if let measured, measured.text === text, measured.width == width { return measured.size }
        let size = Self.size(of: text, width: width)
        measured = (text, width, size)
        return size
    }

    static func size(of text: NSAttributedString, width: CGFloat) -> CGSize {
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: width, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container)
        return CGSize(width: ceil(used.maxX), height: ceil(used.maxY))
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        if let url = Markdown.safe((link as? URL) ?? (link as? String).flatMap(URL.init(string:))) { Self.open(url) }
        // Handled either way: AppKit must not open it itself.
        return true
    }
}
