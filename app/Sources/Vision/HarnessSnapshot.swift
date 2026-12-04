import AppKit
import SwiftUI

/// The pictures of the assistant as a harness: the lines for what it read and ran, and the card that asks. The values
/// are made up.
extension Snapshotter {
    static func harness(to folder: URL, model: AppModel) async {
        let chatBefore = model.chat
        defer { model.chat = chatBefore }
        await mcpChecks(model: model)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let suffix = appearance == .aqua ? "light" : "dark"
            await toolRows(to: folder, model: model, appearance: appearance, suffix: suffix)
            await mcpServers(to: folder, model: model, appearance: appearance, suffix: suffix)
            await skills(to: folder, model: model, appearance: appearance, suffix: suffix)
            await section(CodeModeRow(), "setup-code-mode", to: folder, model: model, appearance: appearance, suffix: suffix)
        }
    }

    /// A part of Settings on its own, as wide as the screen draws it.
    private static func section(_ view: some View, _ name: String, to folder: URL, model: AppModel, appearance: NSAppearance.Name, suffix: String) async {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 648, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        let host = NSHostingView(rootView: view.padding(24).frame(width: 648, alignment: .top).background(P.bg).foregroundStyle(P.text).environment(model))
        window.contentView = host
        try? await Task.sleep(for: .milliseconds(500))
        window.setContentSize(host.fittingSize)
        try? await Task.sleep(for: .milliseconds(200))
        write(host, to: folder.appendingPathComponent("\(name)-\(suffix).png"))
    }

    private static func mcpServers(to folder: URL, model: AppModel, appearance: NSAppearance.Name, suffix: String) async {
        let before = model.mcp
        let opened = openServer
        defer {
            model.mcp = before
            openServer = opened
        }
        model.mcp = McpStatus(file: "/Users/you/.vision/mcp.json", problem: nil, servers: sampleServers)
        // Each state with its row open: what can be done there differs.
        for (name, open) in [("setup-mcp", "tracker"), ("setup-mcp-secret", "search"), ("setup-mcp-signin", "docs"), ("setup-mcp-signed-in", "wiki"), ("setup-mcp-failed", "notes"), ("setup-mcp-off", "old")] {
            openServer = open
            await section(McpServersList(), name, to: folder, model: model, appearance: appearance, suffix: suffix)
        }
        openServer = ""
        await section(McpServersList(form: McpForm(name: "tracker", command: "npx", args: "-y\nexample-tracker-server", env: "API_KEY=${TRACKER_KEY}")), "setup-mcp-add-program", to: folder, model: model, appearance: appearance, suffix: suffix)
        await section(McpServersList(form: McpForm(previous: "docs", name: "docs", kind: "address", url: "https://docs.example.com/mcp")), "setup-mcp-edit-address", to: folder, model: model, appearance: appearance, suffix: suffix)
        model.mcp = McpStatus(file: "/Users/you/.vision/mcp.json", problem: "mcp.json could not be read: It needs an “mcpServers” object.", servers: [])
        await section(McpServersList(), "setup-mcp-unreadable", to: folder, model: model, appearance: appearance, suffix: suffix)
    }

    private static var sampleServers: [McpStatus.Server] {
        [
            McpStatus.Server(name: "tracker", runs: "npx -y example-tracker-server", target: "a", state: "connected", tools: [
                McpStatus.Tool(name: "search_issues", description: "Search issues by words.", access: "reads"),
                McpStatus.Tool(name: "add_comment", description: "Add a comment to an issue.", access: "asks"),
                McpStatus.Tool(name: "set_label", description: "Put a label on an issue.", access: "always"),
                McpStatus.Tool(name: "delete_issue", description: "Delete an issue.", access: "asks", enabled: false),
            ], resources: 2, prompts: [
                McpStatus.Prompt(name: "triage", description: "Sort a new issue", arguments: [McpStatus.Argument(name: "issue", required: true)]),
            ]),
            McpStatus.Server(name: "search", runs: "search-server --stdio", target: "b", state: "needs-token", secrets: [McpStatus.Secret(slot: "SEARCH_KEY", set: false)]),
            McpStatus.Server(name: "docs", kind: "address", runs: "https://docs.example.com/mcp", target: "c", state: "needs-sign-in", signsIn: true),
            McpStatus.Server(name: "wiki", kind: "address", runs: "https://wiki.example.com/mcp", target: "d", state: "connected", signsIn: true, signedIn: true, resources: 12),
            McpStatus.Server(name: "notes", runs: "notes-server --stdio", target: "e", state: "failed", error: "There is no program called “notes-server”, or its folder is missing.", retrying: true),
            McpStatus.Server(name: "old", runs: "old-server", target: "f", state: "disabled", enabled: false),
        ]
    }

    /// What the Settings rows and `/prompt` work from, without a core or the Keychain.
    static func mcpChecks(model: AppModel) async {
        func check(_ ok: Bool, _ label: String) { print("mcp: \(ok ? "ok" : "FAIL") \(label)") }
        let before = model.mcp
        defer { model.mcp = before }
        model.mcp = McpStatus(file: "/Users/you/.vision/mcp.json", problem: nil, servers: sampleServers)
        let status = #"{"file":"/x/mcp.json","problem":null,"servers":[{"name":"a","kind":"address","runs":"https://example.com","target":"t","state":"needs-sign-in","error":null,"retrying":false,"enabled":true,"secrets":[{"slot":"token","set":false}],"signsIn":true,"signedIn":false,"signingIn":false,"tools":[{"name":"x","description":"","access":"asks","enabled":true}],"resources":1,"prompts":[{"name":"p","description":"","arguments":[{"name":"q","required":true}]}]}]}"#
        let decoded = try? JSONDecoder().decode(McpStatus.self, from: Data(status.utf8))
        check(decoded?.servers.first?.counts == "1 tool · 1 resource · 1 prompt" && decoded?.servers.first?.tag == "Needs sign-in", "the core's status is read, with its counts and state")
        check(sampleServers.map(\.tag) == ["Connected", "Needs a secret", "Needs sign-in", "Connected", "Retrying", "Off"], "each state has its tag")

        var server = McpStatus.Server(name: "sample", runs: "sample", target: "one", state: "needs-token", secrets: [McpStatus.Secret(slot: "token", set: false), McpStatus.Secret(slot: "KEY", set: false)], signsIn: true)
        _ = McpKeys.keep("sample-token-1234", slot: "token", server: "sample", target: "one")
        _ = McpKeys.keep("sample-key-5678", slot: "KEY", server: "sample", target: "one")
        _ = McpKeys.keepSignIn("{}", server: "sample", target: "one")
        let handed = await McpKeys.saved(server)
        let signIn = await McpKeys.savedSignIn(server)
        check(handed == ["token": "sample-token-1234", "KEY": "sample-key-5678"] && signIn == "{}" && McpKeys.tail(server, "KEY") == "5678", "saved secrets and a sign-in are handed over again")
        server.target = "another"
        let changed = await McpKeys.saved(server)
        let changedSignIn = await McpKeys.savedSignIn(server)
        check(changed.isEmpty && changedSignIn == nil && McpKeys.tail(server, "token") == nil, "but not to a changed command or address")
        server.target = "one"
        await McpKeys.move(server, to: "renamed")
        var renamed = server
        renamed.name = "renamed"
        let moved = await McpKeys.saved(renamed)
        let left = await McpKeys.saved(server)
        check(moved.count == 2 && left.isEmpty, "a renamed server keeps them")
        McpKeys.forget(renamed)
        let gone = await McpKeys.saved(renamed)
        check(gone.isEmpty && Settings.secret(McpKeys.account("renamed", "KEY")) == nil, "and a removed one loses them")

        check(McpKeys.page("https://example.com/authorize?x=1") != nil && McpKeys.page("http://127.0.0.1:9/authorize") != nil
              && ["http://example.com/authorize", "file:///etc/hosts", "vision://x", "javascript:alert(1)"].allSatisfy { McpKeys.page($0) == nil },
              "only a web page is opened for a sign-in")

        let program = try? McpForm(name: "t", command: "npx", args: "-y\n\n server ", env: "A=${A}\nB=c=d").params()
        let bad = McpForm(name: "t", command: "npx", env: "nothing")
        check(program.map { "\($0)".contains("c=d") } == true && (try? bad.params()) == nil && !McpForm(name: "t").ready && bad.ready, "the form reads lines into arguments and variables")
        let entry = McpEntry(name: "d", kind: "address", command: "", args: [], env: [:], cwd: "", url: "https://example.com", headers: ["X-A": "${A}"], token: true, tokenEnv: "")
        check(entry.form.previous == "d" && entry.form.headers == "X-A: ${A}" && entry.form.token, "an entry is shown in the form as it would be typed")

        let two = [McpStatus.Argument(name: "file", required: true), McpStatus.Argument(name: "tone", required: false)]
        check(McpPromptArguments.parse("a b c", Array(two.prefix(1))) == ["file": "a b c"]
              && McpPromptArguments.parse("store.go very briefly", two) == ["file": "store.go", "tone": "very briefly"]
              && McpPromptArguments.parse("tone=very briefly file=a=b", two) == ["file": "a=b", "tone": "very briefly"], "a prompt's arguments are read from what follows its name")
        let listed = SlashCommand.menu(for: "/prompt ", model)
        check(listed?.id == "prompt" && listed?.rows.map(\.title) == ["tracker:triage"], "/prompt lists the prompts of connected servers")
        func written(_ menu: SlashMenu?) -> String? {
            if case .write(let text) = menu?.rows.first?.choice { return text }
            return nil
        }
        func fills(_ menu: SlashMenu?) -> Bool {
            if case .fill = menu?.rows.first?.choice { return true }
            return false
        }
        check(written(SlashCommand.menu(for: "/prompt tri", model)) == "/prompt tracker:triage " && written(SlashCommand.menu(for: "/prompt tracker:triage", model)) != nil
              && fills(SlashCommand.menu(for: "/prompt tracker:triage PAY-1", model)), "one that needs something waits for it, then is fetched into the box")
        let missing = await model.mcpPrompt(server: "tracker", sampleServers[0].prompts[0], "")
        check(missing.text == nil && missing.problem == "It needs: issue.", "without it, nothing is fetched")
        model.mcp = McpStatus(file: "", problem: nil, servers: [])
        let none = SlashCommand.menu(for: "/prompt", model)
        check(none?.rows.isEmpty == true && SlashCommand.isCommand("/prompt anything"), "with no prompt it says so, and the command is still never sent")
    }

    private static func skills(to folder: URL, model: AppModel, appearance: NSAppearance.Name, suffix: String) async {
        let before = model.skills
        defer { model.skills = before }
        model.skills = SkillList(folder: "/Users/you/.vision/skills", skills: [
            SkillList.Skill(name: "release-notes", description: "How to write release notes for this team.", error: nil),
            SkillList.Skill(name: "unfinished", description: "", error: "There is no SKILL.md in this folder."),
        ])
        await section(SkillsList(), "setup-skills", to: folder, model: model, appearance: appearance, suffix: suffix)
    }

    private static func call(_ id: String, _ title: String, _ status: String, detail: String? = nil, args: String? = nil, always: Bool = false) -> ToolCall {
        ToolCall(id: id, name: id, title: title, status: status, detail: detail, args: args, canAlways: always)
    }

    private static func toolRows(to folder: URL, model: AppModel, appearance: NSAppearance.Name, suffix: String) async {
        model.chat = [
            ChatMessage(role: .user, text: "What is PAY-1312 about, and is its merge request green?"),
            ChatMessage(role: .assistant, text: "PAY-1312 is a refund that answers 500 on a partial capture. Its merge request's pipeline failed.", tools: [
                call("1", "Read Jira issue PAY-1312", "done"),
                call("2", "Read merge request pay/api!482", "done"),
                call("3", "Read a Slack thread", "failed", detail: "Slack is not connected, so the thread cannot be read. The engineer adds a token in Settings."),
            ]),
            ChatMessage(role: .user, text: "Add that to the tracker."),
            ChatMessage(role: .assistant, text: "Thinking", pending: true, tools: [
                call("4", "tracker: search_issues", "done"),
                call("5", "tracker: delete_issue", "denied", detail: "The engineer did not allow this. Nothing ran."),
                call("6", "tracker: add_comment", "waiting", args: "{\n  \"issue\": \"PAY-1312\",\n  \"body\": \"The pipeline of !482 failed.\"\n}", always: true),
            ]),
        ]
        model.route = .chat
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1200, height: 860), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        let host = NSHostingView(rootView: RootView().environment(model))
        window.contentView = host
        window.setContentSize(CGSize(width: 1200, height: 860))
        try? await Task.sleep(for: .milliseconds(900))
        write(host.superview ?? host, to: folder.appendingPathComponent("chat-tools-\(suffix).png"))
    }
}
