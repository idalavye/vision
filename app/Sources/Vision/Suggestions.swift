import SwiftUI

/// Something an extension proposes the task could bind, as the core reports it. Named for what it proposes, since
/// SwiftUI has suggestions of its own.
struct BindingSuggestion: Codable, Identifiable, Hashable, Sendable {
    var id: Int
    var kind: BindingKind
    var ref: String
    var label: String
    var title: String?
    var reason: String

    /// A merge request as its project's name and number; the group path is on hover.
    var name: String {
        let parts = ref.split(separator: "!")
        guard kind == .gitlab, parts.count == 2, let project = parts[0].split(separator: "/").last else { return ref }
        return "\(project) !\(parts[1])"
    }

    var hover: String { [title, ref].compactMap { $0 }.joined(separator: "\n") }
}

/// Under a task's bound chips: what it could bind too. Nothing is bound until "Bind" or "Bind all" is pressed.
struct SuggestionList: View {
    @Environment(AppModel.self) private var model
    let task: VTask

    private var suggestions: [BindingSuggestion] { task.suggestions ?? [] }

    var body: some View {
        if !suggestions.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("Suggested").font(.system(size: 12, weight: .semibold)).foregroundStyle(P.textSecondary)
                    if suggestions.count > 1 {
                        Button("Bind all") {
                            let all = suggestions.map(\.id)
                            Task { await model.acceptSuggestions(task.id, all) }
                        }
                        .buttonStyle(QuietButtonStyle())
                    }
                }
                .frame(height: 24)
                WrapLayout(spacing: 8) {
                    ForEach(suggestions) { SuggestionChip(task: task.id, suggestion: $0) }
                }
            }
            .padding(.top, 14)
        }
    }
}

/// Dashed and unfilled, so it does not read as something already bound.
private struct SuggestionChip: View {
    @Environment(AppModel.self) private var model
    let task: String
    let suggestion: BindingSuggestion

    var body: some View {
        HStack(spacing: 7) {
            HStack(spacing: 7) {
                Glyph(kind: suggestion.kind.rawValue, size: 14).foregroundStyle(P.textSecondary)
                Text(suggestion.name).font(.vMono).lineLimit(1).fixedSize()
                if let title = suggestion.title {
                    Text(title).font(.vMeta).lineLimit(1).frame(maxWidth: 240, alignment: .leading)
                }
                Text(suggestion.reason).font(.vMeta).foregroundStyle(P.textSecondary).lineLimit(1).fixedSize()
            }
            .help(suggestion.hover)
            .accessibilityElement(children: .combine)
            Button("Bind") {
                Task { await model.acceptSuggestions(task, [suggestion.id]) }
            }
            .buttonStyle(QuietButtonStyle())
            .accessibilityLabel("Bind \(suggestion.name)")
            Button {
                Task { await model.dismissSuggestion(task, suggestion.id) }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(P.textSecondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Dismiss. It is not suggested for this task again.")
            .accessibilityLabel("Dismiss \(suggestion.name)")
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .frame(minHeight: 30)
        .overlay(Capsule().strokeBorder(P.border, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
    }
}
