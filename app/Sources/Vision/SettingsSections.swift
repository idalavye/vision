import SwiftUI

// The list on the left of Settings: every section, the one at the top of the page marked, and a click to go to one.

/// The sections of Settings, in page order. The page and the list are both built from these cases, and the page's
/// switch over them is exhaustive, so a new section cannot appear in one and not the other.
enum SettingsSection: CaseIterable, Identifiable {
    case ai, tools, mcp, skills, codeMode, interruptions, permissions, updates, general

    var id: Self { self }

    var title: String {
        switch self {
        case .ai: "AI connection"
        case .tools: "Tools"
        case .mcp: "MCP servers"
        case .skills: "Skills"
        case .codeMode: "Code mode"
        case .interruptions: "Interruptions"
        case .permissions: "Permissions"
        case .updates: "Updates"
        case .general: "General"
        }
    }

    var hint: String {
        switch self {
        case .ai: "Each provider keeps its own key on this Mac. Switching never loses one."
        case .tools: "What Vision reads to keep your tasks current. Each one is an extension of the core."
        case .mcp: "Tools from servers you add yourself. The assistant asks before one that may change something."
        case .skills: "Your own instructions for kinds of request. The assistant reads one only when a request calls for it."
        case .interruptions: "How Vision tells you that something needs you."
        case .permissions: "What macOS has to allow. Every one is optional."
        case .codeMode, .updates, .general: ""
        }
    }
}

/// The measures of the page, which the list and the scrolling rule are worked out from.
enum SettingsLayout {
    static let column: CGFloat = 600
    static let side: CGFloat = 24
    /// Above the first section, and between one section and the next.
    static let gap: CGFloat = 28
    static let list: CGFloat = 160
    /// A window narrower than this has no room for the list beside a full-width column, so the list hides.
    static let listFrom = list + column + 2 * side
}

/// Where the page is scrolled to.
struct SettingsPlace: Equatable {
    var offset: CGFloat = 0
    /// How much of the page is visible.
    var height: CGFloat = 0
    /// How long the whole page is.
    var length: CGFloat = 0

    var end: CGFloat { max(0, length - height) }
}

/// Which section to mark. `tops` is where each section starts, measured from the top of the page.
struct SettingsSpy {
    /// A section counts as the current one once its title is this close to the top of the visible area.
    static let line = SettingsLayout.gap + 12

    /// The section last clicked, marked until you scroll. Without this a short section near the end could never be
    /// marked: the page ends before it reaches the top.
    private(set) var held: SettingsSection?
    /// Where the page came to rest after that click. Nil while it is still on its way.
    private var rest: CGFloat?

    /// Where to scroll to for a section: with the same room above it as the first one has, or as near as the page allows.
    static func landing(_ top: CGFloat, in place: SettingsPlace) -> CGFloat {
        min(max(0, top - SettingsLayout.gap), place.end)
    }

    /// The rule for a page scrolled by hand.
    static func section(_ tops: [SettingsSection: CGFloat], in place: SettingsPlace) -> SettingsSection {
        let all = SettingsSection.allCases
        // The top comes first, so that a page too short to scroll marks its first section.
        if place.offset <= 1 { return all[0] }
        // The last sections may never reach the top, so the end of the page is theirs.
        if place.offset >= place.end - 1 { return all[all.count - 1] }
        return all.last { tops[$0].map { $0 - place.offset <= line } ?? false } ?? all[0]
    }

    func current(_ tops: [SettingsSection: CGFloat], in place: SettingsPlace) -> SettingsSection {
        held ?? Self.section(tops, in: place)
    }

    /// A click in the list. Returns where to scroll to.
    mutating func choose(_ section: SettingsSection, tops: [SettingsSection: CGFloat], in place: SettingsPlace) -> CGFloat {
        let target = Self.landing(tops[section] ?? 0, in: place)
        held = section
        // Already there: nothing will move to say that it has arrived.
        rest = abs(place.offset - target) <= 1 ? place.offset : nil
        return target
    }

    mutating func moved(_ tops: [SettingsSection: CGFloat], in place: SettingsPlace) {
        guard let held else { return }
        // Checked first: SwiftUI can say that scrolling has stopped a frame before the page reaches its target.
        if abs(place.offset - Self.landing(tops[held] ?? 0, in: place)) <= 1 {
            rest = place.offset
        } else if let rest, abs(place.offset - rest) > 1 {
            takenOver()
        }
    }

    /// Scrolling ended, perhaps short of the target: wherever the page is now is where it rests.
    mutating func stopped(in place: SettingsPlace) {
        if held != nil, rest == nil { rest = place.offset }
    }

    /// Your own hand on the page.
    mutating func takenOver() {
        held = nil
        rest = nil
    }
}

/// What the list and the page share while Settings is on screen.
@MainActor @Observable
final class SettingsScroll {
    private(set) var current = SettingsSection.allCases[0]
    /// Where the page has been asked to go, until it sets off.
    var destination: CGFloat?
    // These change with every frame of scrolling, and nothing is drawn from them directly.
    @ObservationIgnored private(set) var tops: [SettingsSection: CGFloat] = [:]
    @ObservationIgnored private(set) var place = SettingsPlace()
    @ObservationIgnored private var spy = SettingsSpy()

    func choose(_ section: SettingsSection) {
        destination = spy.choose(section, tops: tops, in: place)
        mark()
    }

    func measured(_ section: SettingsSection, top: CGFloat) {
        tops[section] = top
        mark()
    }

    func moved(to new: SettingsPlace) {
        place = new
        spy.moved(tops, in: new)
        mark()
    }

    func phase(_ phase: ScrollPhase) {
        switch phase {
        case .tracking, .interacting: spy.takenOver()
        case .idle: spy.stopped(in: place)
        default: break
        }
        mark()
    }

    private func mark() {
        let now = spy.current(tops, in: place)
        if now != current { current = now }
    }
}

extension EnvironmentValues {
    /// Set only by snapshots, to drive and read the page; Settings otherwise keeps its own.
    @Entry var settingsScroll: SettingsScroll?
}

struct SettingsSectionList: View {
    let scroll: SettingsScroll

    var body: some View {
        // Scrolls only in a window too short for every name.
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(SettingsSection.allCases) { section in
                    let current = scroll.current == section
                    Button { scroll.choose(section) } label: {
                        Text(section.title)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(current ? P.primary : P.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(current ? P.primaryLight : .clear, in: RoundedRectangle(cornerRadius: P.Radius.sm))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(current ? .isSelected : [])
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, SettingsLayout.gap)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: SettingsLayout.list)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sections")
    }
}
