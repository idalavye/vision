import AppKit
import SwiftUI

// MARK: - Commands

/// A command typed into the message box. A new one is one more entry in `all`.
struct SlashCommand {
    let name: String
    let hint: String
    /// The list for what follows the name.
    let menu: @MainActor (_ argument: String, AppModel) -> SlashMenu

    static let all: [SlashCommand] = [
        SlashCommand(name: "model", hint: "Switch the assistant's model", menu: SlashMenu.models),
        SlashCommand(name: "prompt", hint: "Use a prompt from an MCP server", menu: SlashMenu.prompts),
    ]

    private static func parts(_ text: String) -> (name: String, rest: String?)? {
        guard text.hasPrefix("/"), !text.contains(where: \.isNewline) else { return nil }
        let body = text.dropFirst()
        let name = body.prefix { !$0.isWhitespace }
        let rest = body.dropFirst(name.count)
        return (name.lowercased(), rest.isEmpty ? nil : rest.trimmingCharacters(in: .whitespaces))
    }

    /// Whether the text is a command by its full name, which is never sent as a message.
    static func isCommand(_ text: String) -> Bool {
        guard let parts = parts(text) else { return false }
        return all.contains { $0.name == parts.name }
    }

    /// What the box shows above itself for this text: a command's own list, the commands that match, or nothing.
    @MainActor static func menu(for text: String, _ app: AppModel) -> SlashMenu? {
        guard let (name, rest) = parts(text) else { return nil }
        if let command = all.first(where: { $0.name == name }) { return command.menu(rest ?? "", app) }
        // Anything else with a space in it is a message that happens to start with a slash.
        guard rest == nil else { return nil }
        let rows = all.filter { $0.name.hasPrefix(name) }.map {
            SlashRow(id: $0.name, title: "/\($0.name)", detail: $0.hint, choice: .write("/\($0.name) "))
        }
        return rows.isEmpty ? nil : SlashMenu(id: "commands", sections: [.init(id: "commands", rows: rows)])
    }
}

struct SlashRow: Identifiable {
    enum Choice {
        /// Puts this text in the box, to go on typing.
        case write(String)
        /// Does the thing, and says why when it could not.
        case run(@MainActor (AppModel) async -> String?)
        /// Fetches text for the box, or says why not. Nothing is sent.
        case fill(@MainActor (AppModel) async -> (text: String?, problem: String?))
    }

    let id: String
    var title: String
    var detail: String?
    /// Marked as the one in use.
    var current = false
    let choice: Choice
}

struct SlashMenu {
    struct Section: Identifiable {
        let id: String
        var title: String?
        var rows: [SlashRow]
        /// One quiet line under the rows.
        var note: String?
    }

    /// The command's name, or "commands" for the list of them.
    let id: String
    var sections: [Section]
    /// The row Return takes before the arrows have moved; the first one when nil.
    var preferred: String?
    /// Run when the list first comes up.
    var opened: @MainActor (AppModel) -> Void = { _ in }

    var rows: [SlashRow] { sections.flatMap(\.rows) }

    func highlighted(_ picked: String?) -> SlashRow? {
        let rows = rows
        return rows.first { $0.id == picked } ?? rows.first { $0.id == preferred } ?? rows.first
    }
}

// MARK: - /model

/// A connected service's model list, as far as this run has it.
enum ModelList: Equatable {
    case loading
    case loaded([String])
    case failed
}

extension SlashMenu {
    /// The models of every connected provider, narrowed by what was typed.
    @MainActor static func models(_ argument: String, _ app: AppModel) -> SlashMenu {
        var menu = SlashMenu(id: "model", sections: [])
        menu.opened = { app in app.loadModelLists() }
        let providers = app.connectedProviders
        guard !providers.isEmpty else {
            let settings = SlashRow(id: "settings", title: "Open Settings", choice: .run { app in
                app.route = .setup
                return nil
            })
            menu.sections = [.init(id: "none", title: "No AI connection yet", rows: [settings])]
            return menu
        }

        let words = argument.lowercased().split(whereSeparator: \.isWhitespace)
        var exact: String?, first: String?, typed: String?
        for provider in providers {
            let active = provider.id == app.activeProvider
            let list = app.modelLists[provider.id]
            var ids: [String] = []
            if case .loaded(let listed) = list { ids = listed }
            // The model it was last used with is offered whatever the list says.
            if !ids.contains(provider.model) { ids.insert(provider.model, at: 0) }

            var rows = ids.filter { id in
                let known = "\(provider.id)/\(id) \(provider.name)".lowercased()
                return words.allSatisfy { known.contains($0) }
            }.map { id in
                row(provider, id, title: id, current: active && id == provider.model)
            }
            let match = ids.first { $0 == argument || "\(provider.id)/\($0)" == argument }
            if let match, exact == nil || active { exact = "\(provider.id)/\(match)" }
            first = first ?? rows.first?.id
            // Custom endpoints often leave models out of their list, so an id typed in full is taken as it is.
            if active, words.count == 1, match == nil {
                let own = argument.hasPrefix("\(provider.id)/") ? String(argument.dropFirst(provider.id.count + 1)) : argument
                rows.append(SlashRow(id: "typed", title: "Use “\(own)”", detail: "as typed", choice: row(provider, own, title: own).choice))
                typed = "typed"
            }

            guard !rows.isEmpty else { continue }
            let note: String? = switch list {
            case .loading: "Loading its models…"
            case .failed: "Its model list could not be loaded."
            default: nil
            }
            menu.sections.append(.init(id: provider.id, title: provider.name, rows: rows, note: note))
        }
        if words.isEmpty {
            menu.preferred = menu.rows.first(where: \.current)?.id
        } else {
            menu.preferred = exact ?? first ?? typed
        }
        if menu.sections.isEmpty { menu.sections = [.init(id: "nothing", rows: [], note: "No model matches.")] }
        return menu
    }

    private static func row(_ provider: AIProvider, _ model: String, title: String, current: Bool = false) -> SlashRow {
        let id = provider.id
        return SlashRow(id: "\(id)/\(model)", title: title, current: current, choice: .run { app in
            await app.switchModel(provider: id, model: model)
        })
    }
}

extension AppModel {
    /// The providers set up on this Mac: used before, and with their key where they need one.
    var connectedProviders: [AIProvider] {
        AIProvider.all.filter { $0.available && !$0.model.isEmpty && (!$0.needsKey || keyed.contains($0.id)) }
    }

    /// Asks each connected service for its models, once a run. One that failed is asked again next time.
    func loadModelLists() {
        for provider in connectedProviders {
            let id = provider.id
            guard modelLists[id] == nil || modelLists[id] == .failed else { continue }
            modelLists[id] = .loading
            let address = provider.address
            Task {
                // Off the main thread, because macOS may stop on a Keychain prompt.
                let key = keyed.contains(id) ? await Settings.secretInBackground("ai_key:\(id)") : nil
                let result = await testConnection(provider: id, address: address, typedKey: key ?? "")
                // Settings may have changed this provider meanwhile, which drops the entry.
                guard modelLists[id] == .loading else { return }
                modelLists[id] = result.result == "works" || result.result == "no-models" ? .loaded(result.models) : .failed
            }
        }
    }

    /// Takes another model into use, with the address and key already saved for its provider.
    func switchModel(provider id: String, model: String) async -> String? {
        guard let provider = AIProvider.named(id), modelName != "\(id)/\(model)" else { return nil }
        return await useConnection(provider: id, address: provider.address, model: model, typedKey: "")
            .map { "Couldn't switch the model. \($0)" }
    }
}

// MARK: - The list

/// The list above the message box.
struct SlashMenuView: View {
    let menu: SlashMenu
    let highlighted: String?
    /// The room above the box; a longer list scrolls.
    var room: CGFloat
    var choose: (SlashRow) -> Void
    var hover: (SlashRow) -> Void

    private static let rowHeight: CGFloat = 26
    private static let titleHeight: CGFloat = 22
    private static let noteHeight: CGFloat = 20
    private static let tallest: CGFloat = 300

    /// Worked out rather than measured: a scroll view takes all the height it is offered.
    private var height: CGFloat {
        let content = menu.sections.reduce(CGFloat(12)) { sum, section in
            sum + (section.title == nil ? 0 : Self.titleHeight) + CGFloat(section.rows.count) * Self.rowHeight + (section.note == nil ? 0 : Self.noteHeight)
        }
        return min(content, Self.tallest, max(room, 2 * Self.rowHeight))
    }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(menu.sections) { section in
                        if let title = section.title {
                            Text(title)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(P.textSecondary)
                                .padding(.horizontal, 10)
                                .frame(height: Self.titleHeight, alignment: .bottomLeading)
                                .accessibilityAddTraits(.isHeader)
                        }
                        ForEach(section.rows) { row in line(row).id(row.id) }
                        if let note = section.note {
                            Text(note)
                                .font(.system(size: 11))
                                .foregroundStyle(P.textSecondary)
                                .padding(.horizontal, 10)
                                .frame(height: Self.noteHeight)
                        }
                    }
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onAppear { if let highlighted { scroll.scrollTo(highlighted) } }
            .onChange(of: highlighted) { _, id in if let id { scroll.scrollTo(id) } }
        }
        .frame(height: height)
        .frame(maxWidth: 440)
        .background(P.bg, in: RoundedRectangle(cornerRadius: P.Radius.base))
        .clipShape(RoundedRectangle(cornerRadius: P.Radius.base))
        .overlay(RoundedRectangle(cornerRadius: P.Radius.base).strokeBorder(P.border))
        .shadow(color: .black.opacity(0.16), radius: 12, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(menu.id == "model" ? "Models" : menu.id == "prompt" ? "Prompts" : "Commands")
    }

    private func line(_ row: SlashRow) -> some View {
        Button { choose(row) } label: {
            HStack(spacing: 8) {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(P.primary)
                    .opacity(row.current ? 1 : 0)
                    .frame(width: 12)
                Text(row.title)
                    .font(.system(size: 12, weight: row.current ? .semibold : .regular, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let detail = row.detail {
                    Text(detail).font(.system(size: 11)).foregroundStyle(P.textSecondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: Self.rowHeight)
            .background(row.id == highlighted ? P.primaryLight : .clear, in: RoundedRectangle(cornerRadius: P.Radius.sm))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { if $0 { hover(row) } }
        .accessibilityLabel([row.title, row.detail].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(row.current || row.id == highlighted ? .isSelected : [])
    }
}

// MARK: - Keys

/// The keys the list takes from the box while it is up. AppKit, because the text field's editor gets the arrows,
/// Return and Escape before SwiftUI hears of them.
struct SlashKeys: NSViewRepresentable {
    enum Key { case up, down, enter, escape }

    /// Goes up when the box's text was written for you, to show it and put the caret after it.
    var caret: Int
    var text: String
    /// Returns whether the key was used.
    var take: (Key) -> Bool

    func makeNSView(context: Context) -> SlashKeysView { SlashKeysView() }

    func updateNSView(_ view: SlashKeysView, context: Context) {
        view.take = take
        view.text = text
        view.showWritten(caret)
    }
}

final class SlashKeysView: NSView {
    var take: (SlashKeys.Key) -> Bool = { _ in false }
    private var monitor: Any?
    private var caret = 0
    var text = ""

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let keys: [UInt16: SlashKeys.Key] = [126: .up, 125: .down, 36: .enter, 76: .enter, 53: .escape]
            guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty, let key = keys[event.keyCode] else { return event }
            let number = event.windowNumber
            let taken = MainActor.assumeIsolated {
                guard let self, let editor = self.editor, self.window?.windowNumber == number, !editor.hasMarkedText() else { return false }
                return self.take(key)
            }
            return taken ? nil : event
        }
    }

    /// The editor of this box's own text field, when it is the one being typed into.
    private var editor: NSTextView? {
        guard let window, let editor = window.firstResponder as? NSTextView,
              convert(bounds, to: nil).intersects(editor.convert(editor.visibleRect, to: nil)) else { return nil }
        return editor
    }

    func showWritten(_ count: Int) {
        guard count != caret else { return }
        caret = count
        // After the field has the focus, which would otherwise leave all of its text selected.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, let editor = self.editor else { return }
            // A focused field does not always take up text set from outside; typing would then replace what was written.
            if editor.string != self.text { editor.string = self.text }
            editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        }
    }
}
