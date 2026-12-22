import SwiftUI
import VisionLead

// The small parts the lead's screens share: ref chips, state words, the two kinds of button, cards.

/// A Jira key, a merge request's `!id` or a channel, in a quiet monospaced chip.
struct RefChip: View {
    var text: String

    var body: some View {
        Text(text)
            .font(.vChip)
            .foregroundStyle(P.textSecondary)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(P.bgHover, in: RoundedRectangle(cornerRadius: 5))
    }
}

/// One word of state. Only "Waiting on you" stands out: in the accent, a little heavier.
struct StateWord: View {
    var state: LeadState
    var short = false

    var body: some View {
        Text(short ? state.short : state.word)
            .font(.system(size: 11, weight: state == .waiting ? .semibold : .regular))
            .foregroundStyle(state == .waiting ? P.primary : P.textSecondary)
            .lineLimit(1)
    }
}

/// A pill. The primary one is filled in charcoal; the rest sit on the card colour with a hairline.
struct PillButtonStyle: ButtonStyle {
    var primary = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(primary ? P.onCharcoal : P.text)
            .padding(.horizontal, 16)
            .frame(height: 30)
            .background(primary ? P.charcoal : P.card, in: Capsule())
            .overlay(Capsule().strokeBorder(primary ? Color.clear : P.border))
            .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.45)
            .contentShape(Capsule())
    }
}

/// A text button with no chrome until hovered, for actions that should not compete with the content.
struct QuietButtonStyle: ButtonStyle {
    var current = false

    func makeBody(configuration: Configuration) -> some View {
        QuietLabel(configuration: configuration, current: current)
    }

    private struct QuietLabel: View {
        let configuration: ButtonStyleConfiguration
        let current: Bool
        @State private var hovered = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            configuration.label
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(current || hovered ? P.text : P.textSecondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(hovered || configuration.isPressed || current ? P.bgHover : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
                .opacity(enabled ? 1 : 0.45)
                .onHover { hovered = $0 }
        }
    }
}

/// A row in a source list: a soft fill when selected or hovered, never the accent.
struct SourceRowStyle: ButtonStyle {
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration, selected: selected)
    }

    private struct Row: View {
        let configuration: ButtonStyleConfiguration
        let selected: Bool
        @State private var hovered = false

        var body: some View {
            configuration.label
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .background(selected || hovered || configuration.isPressed ? P.bgHover : .clear, in: RoundedRectangle(cornerRadius: 6))
                .onHover { hovered = $0 }
        }
    }
}

extension View {
    /// A white card with a hairline and a soft shadow.
    func leadCard(padding: CGFloat = 18) -> some View {
        self
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(P.card, in: RoundedRectangle(cornerRadius: P.Radius.card))
            .overlay(RoundedRectangle(cornerRadius: P.Radius.card).strokeBorder(P.border))
            .shadow(color: P.shadow, radius: 1, y: 1)
    }
}

/// The assistant's mark: a ring with a dot, in the accent.
struct AssistantMark: View {
    var size: CGFloat = 16

    var body: some View {
        ZStack {
            Circle().strokeBorder(P.primary, lineWidth: 1.5)
            Circle().fill(P.primary).frame(width: size * 0.32, height: size * 0.32)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// A small square in a platform's colour.
struct PlatformSquare: View {
    var kind: String

    var body: some View {
        RoundedRectangle(cornerRadius: 2).fill(PlatformColor(kind: kind).ink).frame(width: 8, height: 8).accessibilityHidden(true)
    }
}

/// The header of a group in the sidebar or the side panel.
struct SectionHeader: View {
    var title: String

    var body: some View {
        Text(title)
            .font(.vSection)
            .foregroundStyle(P.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .frame(height: 22)
    }
}

enum LeadTime {
    /// "14:05", for a log line.
    static func clock(_ date: Date) -> String {
        date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    }

    /// "now", "9m", "2h" against the app's clock.
    @MainActor static func ago(_ date: Date) -> String {
        let seconds = max(0, Int(max(Clock.shared.now, .now).timeIntervalSince(date)))
        switch seconds {
        case ..<60: return "now"
        case ..<3600: return "\(seconds / 60)m"
        case ..<86400: return "\(seconds / 3600)h"
        default: return "\(seconds / 86400)d"
        }
    }
}
