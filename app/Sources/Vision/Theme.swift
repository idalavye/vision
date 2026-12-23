import AppKit
import SwiftUI

/// Vision's own tokens, light and dark: warm neutrals, calm like a desktop chat app, with one quiet accent kept for what
/// waits on you, the assistant's mark and focus. Charcoal (the text colour) fills the primary buttons.
enum P {
    static let bg = dynamic(0xFAF9F5, 0x262624)
    /// Cards: decisions, the message box.
    static let card = dynamic(0xFFFFFF, 0x2F2E2B)
    /// The sidebar.
    static let bgSecondary = dynamic(0xF2F0EA, 0x1E1D1B)
    static let bgHover = dynamic(0xE9E6DE, 0x34332F)
    static let text = dynamic(0x1F1E1B, 0xECEBE6)
    static let textSecondary = dynamic(0x6B6860, 0xA6A39B)
    static let border = dynamic(0xE4E0D6, 0x3A3935)
    static let primary = dynamic(0x3F6690, 0x8FB3DA)
    static let primaryLight = dynamic(0x3F6690, 0x8FB3DA, lightAlpha: 0.08, darkAlpha: 0.12)
    static let onPrimary = dynamic(0xFFFFFF, 0x1A1A18)
    /// The fill of a primary button, and the words on it.
    static let charcoal = dynamic(0x1F1E1B, 0xECEBE6)
    static let onCharcoal = dynamic(0xFFFFFF, 0x1A1A18)
    static let caution = dynamic(0xA2601B, 0xE0A85A)
    static let cautionLight = dynamic(0xF6ECDD, 0x3A3225)
    static let success = dynamic(0x3F8A5C, 0x7CC495)
    /// What was glass is now the plain page: no blur, no tint.
    static let glass = dynamic(0xFAF9F5, 0x262624)
    static let glassBorder = dynamic(0xE4E0D6, 0x3A3935)
    /// The soft shadow under cards.
    static let shadow = dynamic(0x000000, 0x000000, lightAlpha: 0.06, darkAlpha: 0.3)

    enum Radius {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 6
        static let md: CGFloat = 8
        static let base: CGFloat = 10
        static let xl: CGFloat = 16
        static let card: CGFloat = 14
        static let composer: CGFloat = 20
    }

    fileprivate static func dynamic(_ light: UInt32, _ dark: UInt32, lightAlpha: Double = 1, darkAlpha: Double = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let hex = isDark ? dark : light
            return NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: isDark ? darkAlpha : lightAlpha
            )
        })
    }
}

/// The colour of the platform a bound thing belongs to, by binding kind. Anything without one of its own, a session or a
/// kind an extension brought, is neutral. Words on these fills stay in the text colour; the hue is for the eye.
enum PlatformColor: CaseIterable {
    case jira, gitlab, slack, neutral

    init(kind: String) {
        self = switch kind {
        case "jira": .jira
        case "gitlab": .gitlab
        case "slack": .slack
        default: .neutral
        }
    }

    /// Jira blue, GitLab orange, Slack aubergine and a slate. Dark mode takes lighter ones, to show on the dark page.
    private var hex: (light: UInt32, dark: UInt32) {
        switch self {
        case .jira: (0x4F79B5, 0x7EA6DD)
        case .gitlab: (0xC27341, 0xE3A271)
        case .slack: (0x8A5A8D, 0xC9A0CC)
        case .neutral: (0x6B6860, 0xA6A39B)
        }
    }

    private func tint(_ light: Double, _ dark: Double) -> Color { P.dynamic(hex.light, hex.dark, lightAlpha: light, darkAlpha: dark) }

    /// For the glyph.
    var ink: Color { tint(1, 1) }
    var fill: Color { tint(0.11, 0.17) }
    var hoverFill: Color { tint(0.19, 0.27) }
    var faintFill: Color { tint(0.05, 0.08) }
    var border: Color { tint(0.42, 0.5) }
    var faintBorder: Color { tint(0.24, 0.28) }
}

/// Which of the two palettes Vision draws in. `system` follows macOS.
enum Appearance: String, CaseIterable {
    case system, light, dark

    var title: String { rawValue.capitalized }

    @MainActor static var saved: Appearance { Settings.string("appearance").flatMap(Appearance.init) ?? .system }

    /// Set on the app rather than on a window, so every window, panel and menu inherits it, including ones opened
    /// later. Nil hands the choice back to macOS, and keeps following it as it changes.
    @MainActor func apply() {
        NSApp.appearance = switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

extension Font {
    static let vMono = Font.system(size: 11, weight: .semibold, design: .monospaced)
    static let vMeta = Font.system(size: 12)
    static let vBody = Font.system(size: 13)
    static let vRowTitle = Font.system(size: 13, weight: .semibold)
    static let vHeading = Font.system(size: 22, weight: .semibold)
    static let vDisplay = Font.system(size: 28, weight: .bold)
    /// The calm headlines: the assistant's screen and a session's title.
    static let vHeadline = Font.system(size: 32, weight: .regular, design: .serif)
    static let vTitle = Font.system(size: 26, weight: .regular, design: .serif)
    static let vChip = Font.system(size: 11, weight: .medium, design: .monospaced)
    static let vSection = Font.system(size: 11, weight: .semibold)
}

/// A task id, issue key or merge request reference, set in mono on the primary tint.
struct IDChip: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.vMono)
            .foregroundStyle(P.text)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(P.primaryLight, in: RoundedRectangle(cornerRadius: P.Radius.xs))
            .fixedSize()
    }
}

/// The Vision mark: a ring around a dot.
struct Mark: View {
    var size: CGFloat = 16
    var body: some View {
        ZStack {
            Circle().strokeBorder(P.primary, lineWidth: size * 0.094)
            Circle().fill(P.primary).frame(width: size * 0.3, height: size * 0.3)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct ActionButtonStyle: ButtonStyle {
    var primary = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(primary ? P.onPrimary : P.text)
            .padding(.horizontal, 14)
            .frame(height: 30)
            .background(primary ? P.primary : P.bgSecondary, in: RoundedRectangle(cornerRadius: P.Radius.sm))
            .overlay(RoundedRectangle(cornerRadius: P.Radius.sm).strokeBorder(primary ? .clear : P.border))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(P.primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(configuration.isPressed ? P.primaryLight : .clear, in: RoundedRectangle(cornerRadius: P.Radius.sm))
            .contentShape(Rectangle())
    }
}

/// Lays children out left to right and wraps to a new line when the row is full.
struct WrapLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: proposal.width ?? rows.width, height: rows.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, point) in arrange(subviews, width: bounds.width).points.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (points: [CGPoint], width: CGFloat, height: CGFloat) {
        var points: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (points, widest, y + rowHeight)
    }
}

/// The source glyphs from the mockups: 16-unit line icons with a 1.5 stroke and round caps.
struct GlyphShape: Shape {
    let kind: String

    func path(in rect: CGRect) -> Path {
        var path = Path()
        func circle(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) {
            path.addEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
        }
        func line(_ points: [(CGFloat, CGFloat)]) {
            guard let first = points.first else { return }
            path.move(to: CGPoint(x: first.0, y: first.1))
            for point in points.dropFirst() { path.addLine(to: CGPoint(x: point.0, y: point.1)) }
        }
        switch kind {
        case "jira":
            path.addRoundedRect(in: CGRect(x: 2.75, y: 2.75, width: 10.5, height: 10.5), cornerSize: CGSize(width: 2, height: 2))
            line([(5.5, 8.2), (7.3, 10), (10.5, 6.4)])
        case "gitlab":
            circle(4.5, 4, 1.75)
            circle(4.5, 12, 1.75)
            circle(11.5, 12, 1.75)
            line([(4.5, 5.75), (4.5, 10.25)])
            path.move(to: CGPoint(x: 4.5, y: 5.75))
            path.addCurve(to: CGPoint(x: 9.75, y: 10.25), control1: CGPoint(x: 4.5, y: 8.95), control2: CGPoint(x: 6.8, y: 10.25))
        case "slack":
            line([(6.25, 2.75), (5.25, 13.25)])
            line([(10.75, 2.75), (9.75, 13.25)])
            line([(2.75, 6), (13.25, 6)])
            line([(2.75, 10), (13.25, 10)])
        case "session":
            line([(3, 4.75), (6, 8), (3, 11.25)])
            line([(8.25, 11.5), (13, 11.5)])
        case "you":
            circle(8, 5.5, 2.5)
            path.move(to: CGPoint(x: 3, y: 13))
            path.addCurve(to: CGPoint(x: 8, y: 9.5), control1: CGPoint(x: 3.6, y: 10.6), control2: CGPoint(x: 5.6, y: 9.5))
            path.addCurve(to: CGPoint(x: 13, y: 13), control1: CGPoint(x: 10.4, y: 9.5), control2: CGPoint(x: 12.4, y: 10.6))
        default: // A source an extension brought: two joined nodes.
            circle(4.5, 11.5, 1.75)
            circle(11.5, 4.5, 1.75)
            line([(5.75, 10.25), (10.25, 5.75)])
        }
        return path.applying(CGAffineTransform(scaleX: rect.width / 16, y: rect.height / 16))
    }
}

struct Glyph: View {
    let kind: String
    var size: CGFloat = 16

    private var label: String {
        switch kind {
        case "jira": "Jira"
        case "gitlab": "GitLab"
        case "slack": "Slack"
        case "session": "Session"
        case "vision": "Vision"
        case "you": "You"
        default: kind.capitalized
        }
    }

    var body: some View {
        Group {
            if kind == "vision" {
                Mark(size: size)
            } else {
                GlyphShape(kind: kind)
                    .stroke(style: StrokeStyle(lineWidth: 1.5 * size / 16, lineCap: .round, lineJoin: .round))
                    .frame(width: size, height: size)
            }
        }
        .accessibilityLabel(label)
    }
}

enum Rich {
    /// Sets task ids, issue keys and merge request references in mono on the primary tint, as the mockups do.
    static func text(_ string: String, size: CGFloat = 14) -> AttributedString {
        var output = AttributedString(string)
        for found in references(in: string) {
            guard let range = Range(found, in: output) else { continue }
            output[range].font = .system(size: size - 2, weight: .semibold, design: .monospaced)
            output[range].backgroundColor = P.primaryLight
        }
        return output
    }

    /// Where the task ids, issue keys and merge request references are.
    static func references(in string: String) -> [Range<String.Index>] {
        string.matches(of: /[A-Z][A-Z0-9]*-\d+|!\d+/).map(\.range)
    }

    static func count(_ number: Int) -> String {
        let words = ["No", "One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine", "Ten"]
        return number < words.count ? words[number] : String(number)
    }
}

/// Slow rings spreading like water from a point. Driven by the clock, so two copies drawn in different places
/// (one crisp under the page, one blurred under the title bar) stay in step.
struct WaterRings: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var lineWidth: CGFloat = 1
    static let reach: CGFloat = 260

    var body: some View {
        if !reduceMotion {
            TimelineView(.animation) { timeline in
                let time = timeline.date.timeIntervalSinceReferenceDate
                ZStack {
                    ForEach(0..<4, id: \.self) { index in
                        let progress = (time / 8 + Double(index) / 4).truncatingRemainder(dividingBy: 1)
                        let diameter = 40 + (Self.reach - 40) * progress
                        Circle()
                            .strokeBorder(P.primary, lineWidth: lineWidth)
                            .frame(width: diameter, height: diameter)
                            .opacity(0.25 * (1 - progress))
                    }
                }
                .frame(width: Self.reach, height: Self.reach)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// The home mark: a dot inside two rings, with water rings spreading from it.
struct Orb: View {
    var body: some View {
        ZStack {
            Circle().strokeBorder(P.primary.opacity(0.2), lineWidth: 1.5).frame(width: 40, height: 40)
            Circle().strokeBorder(P.primary.opacity(0.5), lineWidth: 1.5).frame(width: 26, height: 26)
            Circle().fill(P.primary).frame(width: 10, height: 10)
        }
        .frame(width: 40, height: 40)
        .overlay { WaterRings().fixedSize() }
        .accessibilityHidden(true)
    }
}

/// Stacks rows with a hairline between them.
struct Rows<Item: Identifiable, Row: View>: View {
    let items: [Item]
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if index > 0 { Rectangle().fill(P.border).frame(height: 1) }
                row(item)
            }
        }
    }
}
