import AppKit
import Network
import SwiftUI

/// The pictures and checks for the message box's commands, part of `--snapshot`. The providers and keys are made up and
/// kept in memory, and the only services asked are on this computer.
extension Snapshotter {
    static func slashCommands(to folder: URL, model: AppModel) async {
        func check(_ ok: Bool, _ label: String) { print("models: \(ok ? "ok" : "FAIL") \(label)") }
        guard let service = try? ModelListStandIn(models: ["team-large", "team-fast"]), let address = await service.start() else {
            return check(false, "the stand-in for a model list could not start")
        }
        defer { service.stop() }

        model.route = .home
        model.chat = []
        // Anthropic's list is given here, so that nothing is asked of it. The local server's port is closed.
        let claude = ["claude-fable-5-2", "claude-opus-5-5", "claude-haiku-5-5"]
        let first = await model.useConnection(provider: "anthropic", address: "", model: "claude-opus-5-5", typedKey: "sk-ant-sample")
        let second = await model.useConnection(provider: "custom", address: address, model: "team-large", typedKey: "sample-key")
        Settings.set("http://127.0.0.1:9", for: "ai.providers.local.address")
        Settings.set("llama3.2", for: "ai.providers.local.model")
        model.modelLists = ["anthropic": .loaded(claude)]
        check(first == nil && second == nil, "two providers are set up")

        model.loadModelLists()
        check(model.modelLists["custom"] == .loading && SlashMenu.models("", model).rows.contains { $0.id == "custom/team-large" },
              "the model in use shows while its list is on the way")
        for _ in 0..<100 where model.modelLists.values.contains(.loading) { try? await Task.sleep(for: .milliseconds(100)) }
        check(model.modelLists["custom"] == .loaded(["team-large", "team-fast"]), "a provider's list is fetched with its saved key (\(service.authorization ?? "no key"))")
        check(model.modelLists["local"] == .failed, "a list that cannot be fetched is marked so")

        let all = SlashMenu.models("", model)
        check(all.sections.compactMap(\.title) == ["Anthropic", "Custom endpoint", "Local server"] && all.rows.filter(\.current).map(\.id) == ["custom/team-large"]
              && all.preferred == "custom/team-large", "models are grouped by provider, with the one in use marked")
        let local = all.sections.first { $0.id == "local" }
        check(local?.rows.map(\.id) == ["local/llama3.2"] && local?.note == "Its model list could not be loaded.", "a failed provider keeps its model and says so")
        let haiku = SlashMenu.models("haiku", model)
        check(haiku.rows.map(\.id) == ["anthropic/claude-haiku-5-5", "typed"] && haiku.preferred == "anthropic/claude-haiku-5-5", "typing narrows the list")
        check(SlashMenu.models("custom/team-fast", model).preferred == "custom/team-fast", "an id as shown under the box is found")
        check(SlashCommand.menu(for: "/", model)?.rows.map(\.title) == ["/model", "/prompt"] && SlashCommand.menu(for: "/mo", model)?.id == "commands"
              && SlashCommand.menu(for: "/model", model)?.id == "model", "a slash lists the commands, and a full name opens its own list")
        check(["hello", "/var", "/var/log is full", "/modelx", "/model\nmore", " /model"].allSatisfy { SlashCommand.menu(for: $0, model) == nil },
              "other text is only a message")

        // The pictures, on Home and in a chat.
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let suffix = appearance == .aqua ? "light" : "dark"
            for (name, text, route) in [
                ("commands", "/", AppModel.Route.home), ("grouped", "/model ", .home), ("filtered", "/model haiku", .home), ("failed", "/model llama", .chat),
            ] {
                model.route = route
                model.chat = route == .chat ? [ChatMessage(role: .user, text: "What needs me?"), ChatMessage(role: .assistant, text: "Three tasks are waiting.")] : []
                draft = text
                let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1200, height: 760), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: appearance)
                window.titlebarAppearsTransparent = true
                window.titleVisibility = .hidden
                let host = NSHostingView(rootView: RootView().environment(model))
                window.contentView = host
                window.setContentSize(CGSize(width: 1200, height: 760))
                try? await Task.sleep(for: .milliseconds(800))
                write(host.superview ?? host, to: folder.appendingPathComponent("slash-\(name)-\(suffix).png"))
                draft = ""
            }
        }

        // The smallest window, where the list has the least room above the box.
        model.route = .home
        model.chat = []
        draft = "/model "
        let small = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 760, height: 560), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        small.titlebarAppearsTransparent = true
        small.titleVisibility = .hidden
        let squeezed = NSHostingView(rootView: RootView().environment(model))
        small.contentView = squeezed
        small.setContentSize(CGSize(width: 760, height: 560))
        try? await Task.sleep(for: .milliseconds(800))
        write(squeezed.superview ?? squeezed, to: folder.appendingPathComponent("slash-small.png"))
        draft = ""

        // The keys, sent as the keyboard sends them, to a window far outside every screen.
        model.route = .home
        model.chat = []
        let window = OffscreenWindow(size: CGSize(width: 1200, height: 760))
        // Its clicks were measured with the message box in the middle of the page, where the old Home put it.
        let host = NSHostingView(rootView: ComposerStage().environment(model))
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        func settle() async { try? await Task.sleep(for: .milliseconds(400)) }
        await settle()
        func find(_ view: NSView) -> NSTextField? {
            (view as? NSTextField).flatMap { $0.isEditable ? $0 : nil } ?? view.subviews.lazy.compactMap(find).first
        }
        guard let field = find(host), window.makeFirstResponder(field), let editor = window.firstResponder as? NSTextView else {
            return check(false, "the message box could not be focused")
        }
        func type(_ words: String) async {
            editor.selectAll(nil)
            editor.insertText(words, replacementRange: editor.selectedRange())
            await settle()
        }
        func press(_ code: UInt16, _ characters: String) async {
            if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) {
                NSApp.sendEvent(event)
            }
            await settle()
        }
        func enter() async { await press(36, "\r") }
        func escape() async { await press(53, "\u{1b}") }
        func down() async { await press(125, "\u{F701}") }
        func up() async { await press(126, "\u{F700}") }
        var box: String { field.stringValue }
        var using: String { model.modelName ?? "none" }

        await type("/mo")
        await enter()
        check(box == "/model " && model.chat.isEmpty, "Return on a command writes it out (“\(box)”)")
        await escape()
        await down()
        check(box == "/model " && using == "custom/team-large", "Escape closes the list and leaves the text")
        await enter()
        check(box == "/model " && using == "custom/team-large" && model.chat.isEmpty, "Return after Escape brings the list back, and sends nothing")
        await down()
        await down()
        await up()
        await enter()
        check(using == "custom/team-fast" && box.isEmpty && model.chat.isEmpty, "Down, Up and Return choose a model, clear the box and send nothing (\(using))")
        await type("/model haiku")
        await enter()
        check(using == "anthropic/claude-haiku-5-5" && box.isEmpty && model.activeProvider == "anthropic" && Settings.secret("ai_key:anthropic") == "sk-ant-sample",
              "choosing another provider's model switches with its saved key (\(using))")
        await type("/model team-large")
        await enter()
        check(using == "custom/team-large" && Settings.string("ai.providers.custom.model") == "team-large", "an exact id and Return switch straight away (\(using))")
        await type("/model my-own-model")
        await enter()
        check(using == "custom/my-own-model" && box.isEmpty && model.chat.isEmpty, "an id typed in full is taken for the provider in use (\(using))")

        /// A click, in points from the top left corner of the window.
        func click(_ x: CGFloat, _ y: CGFloat) async {
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: kind, location: CGPoint(x: x, y: 760 - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
            try? await Task.sleep(for: .milliseconds(900))
        }
        // The model's name, where the pictures show it: at the right of the line under the box.
        let name = CGPoint(x: 690, y: 368)
        await type("")
        // A window's first click is not always passed on, so one lands on nothing first.
        await click(40, 700)
        await click(name.x, name.y)
        write(host, to: folder.appendingPathComponent("slash-clicked.png"))
        check(box == "/model ", "a click on the model's name opens the list (“\(box)”)")
        (window.firstResponder as? NSTextView)?.insertText("fast", replacementRange: (window.firstResponder as? NSTextView)?.selectedRange() ?? NSRange())
        await settle()
        check(box == "/model fast", "and typing then narrows it (“\(box)”)")
        await type("")
        await click(name.x, name.y)
        await escape()
        check(box.isEmpty, "Escape after a click leaves the box as it was")
        await type("Why is it red?")
        await click(name.x, name.y)
        write(host, to: folder.appendingPathComponent("slash-over-draft.png"))
        await up()
        await enter()
        check(box == "Why is it red?" && using != "custom/my-own-model" && model.chat.isEmpty, "opened over a message, choosing a model keeps the message (\(using))")
        // A row of the list, which stands outside the box's own bounds.
        _ = await model.switchModel(provider: "custom", model: "team-large")
        await type("/model fast")
        write(host, to: folder.appendingPathComponent("slash-row.png"))
        await click(400, 262)
        check(using == "custom/team-fast" && box.isEmpty, "a click on a row chooses it (\(using))")

        for provider in ["anthropic", "custom", "local"] { await model.removeProvider(provider) }
        model.modelLists = [:]
        model.chat = []
    }
}

/// Answers every request with one model list, on this computer.
private final class ModelListStandIn: @unchecked Sendable {
    private let listener: NWListener
    private let body: String
    private let queue = DispatchQueue(label: "models.stand-in")
    private var seen: String?

    var authorization: String? { queue.sync { seen } }

    init(models: [String]) throws {
        body = "{\"data\":[\(models.map { "{\"id\":\"\($0)\"}" }.joined(separator: ","))]}"
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    /// The address to give Vision, once listening.
    func start() async -> String? {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: self.queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                let request = String(decoding: data ?? Data(), as: UTF8.self)
                self.seen = request.split(separator: "\r\n").first { $0.lowercased().hasPrefix("authorization:") }.map { String($0.dropFirst(15)) }
                let answer = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(self.body.utf8.count)\r\nConnection: close\r\n\r\n\(self.body)"
                connection.send(content: Data(answer.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue: queue)
        for _ in 0..<100 {
            if let port = listener.port?.rawValue, port != 0 { return "http://127.0.0.1:\(port)/v1" }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return nil
    }

    func stop() { listener.cancel() }
}
