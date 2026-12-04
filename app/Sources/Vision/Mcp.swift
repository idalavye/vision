import AppKit
import SwiftUI

/// The core's `mcp.status`: the servers in `mcp.json`, and what each offers the assistant.
struct McpStatus: Decodable, Sendable {
    struct Tool: Decodable, Sendable, Identifiable, Hashable {
        var name: String
        var description: String
        /// "reads" (runs without asking), "asks" or "always".
        var access: String
        var enabled = true
        var id: String { name }
    }

    /// A value `mcp.json` stands in for with `${NAME}`, or a token, and whether the core has it.
    struct Secret: Decodable, Sendable, Identifiable, Hashable {
        var slot: String
        var set: Bool
        var id: String { slot }
    }

    struct Argument: Decodable, Sendable, Hashable {
        var name: String
        var required: Bool
    }

    struct Prompt: Decodable, Sendable, Identifiable, Hashable {
        var name: String
        var description: String
        var arguments: [Argument] = []
        var id: String { name }
    }

    struct Server: Decodable, Sendable, Identifiable, Hashable {
        var name: String
        /// "program" or "address".
        var kind = "program"
        /// The command that is run, or the address that is reached.
        var runs: String
        /// What a saved secret or sign-in belongs to; a changed entry has another.
        var target: String
        /// "connecting", "connected", "needs-token", "needs-sign-in", "failed" or "disabled".
        var state: String
        var error: String? = nil
        var retrying = false
        var enabled = true
        var secrets: [Secret] = []
        var signsIn = false
        var signedIn = false
        var signingIn = false
        var tools: [Tool] = []
        var resources = 0
        var prompts: [Prompt] = []
        var id: String { name }

        var tag: String {
            switch state {
            case "connected": "Connected"
            case "connecting": "Connecting"
            case "needs-token": secrets.map(\.slot) == ["token"] ? "Needs token" : "Needs a secret"
            case "needs-sign-in": signingIn ? "Signing in" : "Needs sign-in"
            case "disabled": "Off"
            default: retrying ? "Retrying" : "Failed"
            }
        }

        /// "3 tools · 2 resources · 1 prompt".
        var counts: String {
            func say(_ count: Int, _ word: String) -> String { "\(count) \(word)\(count == 1 ? "" : "s")" }
            return [say(tools.count, "tool"), say(resources, "resource"), say(prompts.count, "prompt")].joined(separator: " · ")
        }
    }

    var file: String
    var problem: String?
    var servers: [Server]
}

/// Where a server's secrets and sign-in are kept. Each remembers the command or address it was saved for, and is handed
/// to the core for that one only.
@MainActor enum McpKeys {
    static func account(_ server: String, _ slot: String) -> String { slot == "token" ? "mcp_key:\(server)" : "mcp_secret:\(server):\(slot)" }
    private static func targetKey(_ server: String, _ slot: String) -> String { slot == "token" ? "mcp.\(server).target" : "mcp.\(server).secrets.\(slot).target" }
    private static func tailKey(_ server: String, _ slot: String) -> String { slot == "token" ? "mcp.\(server).keyTail" : "mcp.\(server).secrets.\(slot).tail" }
    private static func signInAccount(_ server: String) -> String { "mcp_oauth:\(server)" }

    /// The end of the saved value, when one is saved for this command or address.
    static func tail(_ server: McpStatus.Server, _ slot: String) -> String? {
        Settings.string(targetKey(server.name, slot)) == server.target ? Settings.string(tailKey(server.name, slot)) : nil
    }

    /// Nil forgets it. False when the Keychain refused.
    static func keep(_ value: String?, slot: String, server: String, target: String) -> Bool {
        guard Settings.setSecret(value, for: account(server, slot)) else { return false }
        Settings.set(value == nil ? nil : target, for: targetKey(server, slot))
        Settings.set(value.map { String($0.suffix(4)) }, for: tailKey(server, slot))
        return true
    }

    /// The saved values the core is still without.
    static func saved(_ server: McpStatus.Server) async -> [String: String] {
        var values: [String: String] = [:]
        for secret in server.secrets where !secret.set && Settings.string(targetKey(server.name, secret.slot)) == server.target {
            values[secret.slot] = await Settings.secretInBackground(account(server.name, secret.slot))
        }
        return values
    }

    static func keepSignIn(_ state: String?, server: String, target: String) -> Bool {
        guard Settings.setSecret(state, for: signInAccount(server)) else { return false }
        Settings.set(state == nil ? nil : target, for: "mcp.\(server).oauthTarget")
        return true
    }

    static func savedSignIn(_ server: McpStatus.Server) async -> String? {
        guard server.signsIn, !server.signedIn, Settings.string("mcp.\(server.name).oauthTarget") == server.target else { return nil }
        return await Settings.secretInBackground(signInAccount(server.name))
    }

    static func forget(_ server: McpStatus.Server) {
        for secret in server.secrets { _ = keep(nil, slot: secret.slot, server: server.name, target: server.target) }
        _ = keepSignIn(nil, server: server.name, target: server.target)
    }

    /// A renamed server keeps what was saved for it.
    static func move(_ server: McpStatus.Server, to name: String) async {
        for secret in server.secrets where Settings.string(targetKey(server.name, secret.slot)) == server.target {
            if let value = await Settings.secretInBackground(account(server.name, secret.slot)) {
                _ = keep(value, slot: secret.slot, server: name, target: server.target)
            }
        }
        if Settings.string("mcp.\(server.name).oauthTarget") == server.target, let state = await Settings.secretInBackground(signInAccount(server.name)) {
            _ = keepSignIn(state, server: name, target: server.target)
        }
        forget(server)
    }

    /// A sign-in page is the server's word, so only a web page is opened: over https, or on this computer.
    nonisolated static func page(_ text: String) -> URL? {
        guard let url = URL(string: text), let host = url.host(), !host.isEmpty else { return nil }
        if url.scheme == "https" { return url }
        return url.scheme == "http" && ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host) ? url : nil
    }
}

/// What the form for adding or changing a server holds, as typed.
struct McpForm: Equatable {
    /// The name it had; empty for a new one.
    var previous = ""
    var name = ""
    /// "program" or "address".
    var kind = "program"
    var command = ""
    /// One to a line.
    var args = ""
    /// `NAME=value`, one to a line.
    var env = ""
    var cwd = ""
    var tokenEnv = ""
    var url = ""
    /// `Name: value`, one to a line.
    var headers = ""
    var token = false

    var ready: Bool {
        let blank = { (text: String) in text.trimmingCharacters(in: .whitespaces).isEmpty }
        return !blank(name) && !blank(kind == "program" ? command : url)
    }

    private static func lines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private static func pairs(_ text: String, _ separator: Character, shape: String) throws -> [String: JSON] {
        var result: [String: JSON] = [:]
        for line in lines(text) {
            let name = line.prefix { $0 != separator }.trimmingCharacters(in: .whitespaces)
            guard line.contains(separator), !name.isEmpty else { throw CoreError(message: "Write each line as \(shape).") }
            result[name] = .string(line.drop { $0 != separator }.dropFirst().trimmingCharacters(in: .whitespaces))
        }
        return result
    }

    /// The parameters of `mcp.save`.
    func params() throws -> [String: JSON] {
        var entry: [String: JSON] = ["kind": .string(kind)]
        if kind == "program" {
            entry["command"] = .string(command.trimmingCharacters(in: .whitespaces))
            entry["args"] = .array(Self.lines(args).map { .string($0) })
            entry["env"] = .object(try Self.pairs(env, "=", shape: "NAME=value"))
            entry["cwd"] = .string(cwd.trimmingCharacters(in: .whitespaces))
            entry["tokenEnv"] = .string(tokenEnv.trimmingCharacters(in: .whitespaces))
        } else {
            entry["url"] = .string(url.trimmingCharacters(in: .whitespaces))
            entry["headers"] = .object(try Self.pairs(headers, ":", shape: "Name: value"))
            entry["token"] = .bool(token)
        }
        return ["previous": .string(previous), "name": .string(name.trimmingCharacters(in: .whitespaces)), "entry": .object(entry)]
    }
}

/// The core's `mcp.entry`.
struct McpEntry: Decodable, Sendable {
    var name: String
    var kind: String
    var command: String
    var args: [String]
    var env: [String: String]
    var cwd: String
    var url: String
    var headers: [String: String]
    var token: Bool
    var tokenEnv: String

    var form: McpForm {
        McpForm(previous: name, name: name, kind: kind, command: command, args: args.joined(separator: "\n"),
                env: env.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "\n"), cwd: cwd, tokenEnv: tokenEnv, url: url,
                headers: headers.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n"), token: token)
    }
}

extension AppModel {
    /// Secrets and sign-ins are in the Keychain and the core keeps them in memory only, so it is handed them again at
    /// each start. One saved for a different command or address is not sent.
    func applySavedMcpSecrets() async {
        guard let core else { return }
        mcp = try? await core.call("mcp.status")
        for server in mcp?.servers ?? [] {
            let values = await McpKeys.saved(server)
            if !values.isEmpty {
                let _: McpStatus? = try? await core.call("mcp.setSecrets", ["name": .string(server.name), "target": .string(server.target), "values": .object(values.mapValues { .string($0) })])
            }
            if let state = await McpKeys.savedSignIn(server) {
                let _: McpStatus? = try? await core.call("mcp.setOAuth", ["name": .string(server.name), "target": .string(server.target), "state": .string(state)])
            }
        }
        mcp = try? await core.call("mcp.status")
    }

    /// A sign-in was made, renewed or ended: the Keychain follows.
    func keepMcpSignIns() async {
        struct Taken: Decodable, Sendable {
            struct Credential: Decodable, Sendable {
                let name: String
                let target: String
                let state: String?
            }
            let credentials: [Credential]
        }
        guard let core, let taken: Taken = try? await core.call("mcp.takeCredentials") else { return }
        for credential in taken.credentials where !McpKeys.keepSignIn(credential.state, server: credential.name, target: credential.target) {
            mcpNote = "The Keychain refused the sign-in to \(credential.name). It works until Vision quits; it was not saved."
        }
    }

    private func mcpCall(_ method: String, _ params: [String: JSON] = [:]) async -> String? {
        guard let core else { return problem ?? "Vision's core is not running." }
        do {
            mcp = try await core.call(method, params)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func reloadMcp() async -> String? {
        mcpNote = nil
        if let why = await mcpCall("mcp.reload") { return why }
        await applySavedMcpSecrets()
        return nil
    }

    func reconnectMcp(_ server: McpStatus.Server) async -> String? {
        await mcpCall("mcp.reconnect", ["name": .string(server.name)])
    }

    /// Saves secrets in the Keychain, for this command or address only, and hands them over. An empty one is forgotten.
    func setMcpSecrets(_ server: McpStatus.Server, _ values: [String: String]) async -> String? {
        if let why = await mcpCall("mcp.setSecrets", ["name": .string(server.name), "target": .string(server.target), "values": .object(values.mapValues { .string($0) })]) { return why }
        var refused = false
        for (slot, value) in values {
            let typed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !McpKeys.keep(typed.isEmpty ? nil : typed, slot: slot, server: server.name, target: server.target) { refused = true }
        }
        return refused ? "The Keychain refused it. It works until Vision quits; it was not saved." : nil
    }

    /// Opens the server's sign-in page in your browser. The core waits for the browser to come back.
    func signInMcp(_ server: McpStatus.Server) async -> String? {
        struct Page: Decodable, Sendable { let url: String? }
        guard let core else { return problem ?? "Vision's core is not running." }
        do {
            let page: Page = try await core.call("mcp.signIn", ["name": .string(server.name)])
            guard let text = page.url else { return nil }
            guard let url = McpKeys.page(text), NSWorkspace.shared.open(url) else {
                await cancelMcpSignIn(server)
                return "The sign-in page could not be opened."
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func cancelMcpSignIn(_ server: McpStatus.Server) async {
        _ = await mcpCall("mcp.cancelSignIn", ["name": .string(server.name)])
    }

    func signOutMcp(_ server: McpStatus.Server) async -> String? {
        let why = await mcpCall("mcp.signOut", ["name": .string(server.name)])
        if why == nil { _ = McpKeys.keepSignIn(nil, server: server.name, target: server.target) }
        return why
    }

    func askAgain(_ server: McpStatus.Server, tool: String) async {
        _ = await mcpCall("mcp.askAgain", ["name": .string(server.name), "tool": .string(tool)])
    }

    func setMcpEnabled(_ server: McpStatus.Server, _ on: Bool) async -> String? {
        if let why = await mcpCall("mcp.setEnabled", ["name": .string(server.name), "enabled": .bool(on)]) { return why }
        if on { await applySavedMcpSecrets() }
        return nil
    }

    func setMcpToolEnabled(_ server: McpStatus.Server, tool: String, _ on: Bool) async -> String? {
        await mcpCall("mcp.setToolEnabled", ["name": .string(server.name), "tool": .string(tool), "enabled": .bool(on)])
    }

    func mcpForm(_ server: McpStatus.Server) async -> McpForm? {
        let entry: McpEntry? = try? await core?.call("mcp.entry", ["name": .string(server.name)])
        return entry?.form
    }

    func saveMcp(_ form: McpForm) async -> String? {
        let before = mcp?.servers.first { $0.name == form.previous }
        do {
            if let why = await mcpCall("mcp.save", try form.params()) { return why }
        } catch {
            return error.localizedDescription
        }
        let name = form.name.trimmingCharacters(in: .whitespaces)
        if let before, before.name != name { await McpKeys.move(before, to: name) }
        await applySavedMcpSecrets()
        return nil
    }

    func removeMcp(_ server: McpStatus.Server) async -> String? {
        if let why = await mcpCall("mcp.remove", ["name": .string(server.name)]) { return why }
        McpKeys.forget(server)
        return nil
    }

    /// Opens `mcp.json` in whatever edits JSON on this Mac, writing an empty one first.
    func openMcpFile() {
        guard let path = mcp?.file else { return }
        let url = URL(fileURLWithPath: path)
        if !FileManager.default.fileExists(atPath: path) {
            try? "{\n  \"mcpServers\": {}\n}\n".write(to: url, atomically: true, encoding: .utf8)
        }
        NSWorkspace.shared.open(url)
    }
}

struct McpServersList: View {
    @Environment(AppModel.self) private var model
    // In a snapshot render one server starts open, so the picture shows its tools.
    @State private var open: String? = Snapshotter.folder == nil ? nil : Snapshotter.openServer
    @State private var problem: String?
    /// The server being added or changed.
    @State var form: McpForm?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            let servers = model.mcp?.servers ?? []
            if servers.isEmpty {
                Text("No servers yet. Add one here or in mcp.json.").font(.vMeta).foregroundStyle(P.textSecondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(servers.enumerated()), id: \.element.id) { index, server in
                        if index > 0 { Rectangle().fill(P.border).frame(height: 1) }
                        McpServerRow(server: server, open: open == server.name, toggle: { open = open == server.name ? nil : server.name }, edit: {
                            Task { form = await model.mcpForm(server) }
                        })
                    }
                }
                .background(P.bg, in: RoundedRectangle(cornerRadius: P.Radius.base))
                .clipShape(RoundedRectangle(cornerRadius: P.Radius.base))
                .overlay(RoundedRectangle(cornerRadius: P.Radius.base).strokeBorder(P.border))
            }
            if let said = problem ?? model.mcpNote ?? model.mcp?.problem {
                Text(said).font(.vMeta).foregroundStyle(P.caution).textSelection(.enabled)
            }
            if form != nil {
                McpServerForm(form: SwiftUI.Binding(get: { form ?? McpForm() }, set: { form = $0 })) { form = nil }
                    .id(form?.previous)
            }
            HStack(spacing: 8) {
                Button("Add server") { form = McpForm() }.buttonStyle(ActionButtonStyle())
                Button("Open mcp.json") { model.openMcpFile() }.buttonStyle(ActionButtonStyle())
                Button("Reload") { Task { problem = await model.reloadMcp() } }.buttonStyle(ActionButtonStyle())
            }
        }
    }
}

private struct McpServerRow: View {
    @Environment(AppModel.self) private var model
    let server: McpStatus.Server
    let open: Bool
    let toggle: () -> Void
    let edit: () -> Void
    @State private var typed: [String: String] = [:]
    @State private var removing = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(server.name).font(.system(size: 13, weight: .semibold))
                        Text(server.runs).font(.system(size: 11, design: .monospaced)).foregroundStyle(P.textSecondary).lineLimit(1).truncationMode(.middle)
                        if let error = server.error {
                            Text(error).font(.vMeta).foregroundStyle(P.caution).fixedSize(horizontal: false, vertical: true)
                        } else if server.state == "connected" {
                            Text(server.counts).font(.vMeta).foregroundStyle(P.textSecondary)
                        }
                    }
                    Spacer(minLength: 8)
                    Tag(text: server.tag, active: server.state == "connected")
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(P.textSecondary)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open { details.padding(.horizontal, 14).padding(.bottom, 14) }
        }
    }

    private func run(_ action: @escaping @MainActor () async -> String?) {
        Task { problem = await action() }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            SwitchRow(title: "Use this server", hint: "Off, it is not started or reached.", isOn: SwiftUI.Binding(get: { server.enabled }, set: { on in run { await model.setMcpEnabled(server, on) } }))
            ForEach(server.tools) { tool in row(tool) }
            if !server.prompts.isEmpty {
                Text("Prompts, from the message box: " + server.prompts.map { "/prompt \(server.name):\($0.name)" }.joined(separator: ", "))
                    .font(.vMeta).foregroundStyle(P.textSecondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(server.secrets) { secret in secretField(secret) }
            if server.signingIn {
                Text("Finish signing in in your browser.").font(.vMeta).foregroundStyle(P.textSecondary)
            }
            if let problem { Text(problem).font(.vMeta).foregroundStyle(P.caution).textSelection(.enabled) }
            HStack(spacing: 8) {
                if server.signingIn {
                    Button("Cancel sign-in") { Task { await model.cancelMcpSignIn(server) } }.buttonStyle(ActionButtonStyle())
                } else if server.state == "needs-sign-in" {
                    Button("Sign in") { run { await model.signInMcp(server) } }.buttonStyle(ActionButtonStyle(primary: true))
                }
                if server.signedIn {
                    Button("Sign out") { run { await model.signOutMcp(server) } }.buttonStyle(ActionButtonStyle())
                }
                if server.enabled {
                    Button("Reconnect") { run { await model.reconnectMcp(server) } }.buttonStyle(ActionButtonStyle())
                }
                Spacer()
                Button("Edit", action: edit).buttonStyle(QuietButtonStyle())
                Button(removing ? "Press again to remove" : "Remove") {
                    guard removing else { return removing = true }
                    removing = false
                    run { await model.removeMcp(server) }
                }
                .buttonStyle(QuietButtonStyle())
            }
        }
    }

    private func row(_ tool: McpStatus.Tool) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(tool.name).font(.system(size: 12, weight: .semibold, design: .monospaced))
                if !tool.description.isEmpty { Text(tool.description).font(.vMeta).foregroundStyle(P.textSecondary).lineLimit(2) }
            }
            Spacer(minLength: 8)
            if !tool.enabled {
                Text("Off. The assistant does not see it.").font(.vMeta).foregroundStyle(P.textSecondary)
            } else {
                switch tool.access {
                case "reads": Text("Reads only. Runs without asking.").font(.vMeta).foregroundStyle(P.textSecondary)
                case "always":
                    HStack(spacing: 8) {
                        Text("Always allowed in chat.").font(.vMeta).foregroundStyle(P.textSecondary)
                        Button("Ask again") { Task { await model.askAgain(server, tool: tool.name) } }.buttonStyle(QuietButtonStyle())
                    }
                default: Text("Asks first.").font(.vMeta).foregroundStyle(P.textSecondary)
                }
            }
            Toggle("Offer \(tool.name)", isOn: SwiftUI.Binding(get: { tool.enabled }, set: { on in run { await model.setMcpToolEnabled(server, tool: tool.name, on) } }))
                .toggleStyle(.switch).controlSize(.mini).labelsHidden().tint(P.primary)
        }
    }

    @ViewBuilder private func secretField(_ secret: McpStatus.Secret) -> some View {
        let saved = McpKeys.tail(server, secret.slot)
        let label = secret.slot == "token" ? "Token" : secret.slot
        let text = typed[secret.slot] ?? ""
        FormField(label: label, placeholder: saved.map { String(repeating: "•", count: 16) + $0 } ?? "Paste it here", hint: "Kept in the Keychain on this Mac, never in mcp.json.", secure: true,
                  text: SwiftUI.Binding(get: { typed[secret.slot] ?? "" }, set: { typed[secret.slot] = $0 }))
        HStack(spacing: 8) {
            Button("Save \(label)") {
                run {
                    let why = await model.setMcpSecrets(server, [secret.slot: text])
                    if why == nil { typed[secret.slot] = nil }
                    return why
                }
            }
            .buttonStyle(ActionButtonStyle(primary: true))
            .disabled(text.isEmpty)
            .opacity(text.isEmpty ? 0.45 : 1)
            if saved != nil {
                Button("Remove from this device") { run { await model.setMcpSecrets(server, [secret.slot: ""]) } }.buttonStyle(QuietButtonStyle())
            }
        }
    }
}

/// Adds a server, or changes one. What it writes is `mcp.json`; secrets are asked for afterwards, on the server's row.
private struct McpServerForm: View {
    @Environment(AppModel.self) private var model
    @SwiftUI.Binding var form: McpForm
    let close: () -> Void
    @State private var problem: String?
    @State private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(form.previous.isEmpty ? "Add a server" : "Change \(form.previous)").font(.system(size: 13, weight: .semibold))
            FormField(label: "Name", placeholder: "tracker", hint: "Letters, digits, dashes and underscores.", text: $form.name)
            Picker("How it is reached", selection: $form.kind) {
                Text("A program on this Mac").tag("program")
                Text("An address").tag("address")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if form.kind == "program" {
                FormField(label: "Command", placeholder: "npx", text: $form.command)
                LinesField(label: "Arguments", placeholder: "-y\nexample-server", hint: "One to a line. Option-Return starts a new line.", text: $form.args)
                LinesField(label: "Environment", placeholder: "API_KEY=${TRACKER_KEY}", hint: "NAME=value, one to a line. Write ${NAME} where a secret goes.", text: $form.env)
                FormField(label: "Folder", placeholder: "Optional", text: $form.cwd)
                FormField(label: "Variable for a token", placeholder: "Optional", hint: "The program gets your token in this variable.", text: $form.tokenEnv)
            } else {
                FormField(label: "Address", placeholder: "https://example.com/mcp", text: $form.url)
                LinesField(label: "Headers", placeholder: "X-Api-Key: ${DOCS_KEY}", hint: "Name: value, one to a line. Write ${NAME} where a secret goes.", text: $form.headers)
                SwitchRow(title: "Send a bearer token", hint: "Without one or a header, you can sign in if the server asks.", isOn: $form.token)
            }
            Text("A secret is never written in mcp.json. Vision asks for it on the server's row and keeps it in the Keychain.")
                .font(.vMeta).foregroundStyle(P.textSecondary).fixedSize(horizontal: false, vertical: true)
            if let problem { Text(problem).font(.vMeta).foregroundStyle(P.caution).textSelection(.enabled) }
            HStack(spacing: 8) {
                Button("Save server") {
                    saving = true
                    Task {
                        problem = await model.saveMcp(form)
                        saving = false
                        if problem == nil { close() }
                    }
                }
                .buttonStyle(ActionButtonStyle(primary: true))
                .disabled(!form.ready || saving)
                .opacity(!form.ready || saving ? 0.45 : 1)
                Button("Cancel", action: close).buttonStyle(QuietButtonStyle())
            }
        }
        .padding(14)
        .background(P.bg, in: RoundedRectangle(cornerRadius: P.Radius.base))
        .overlay(RoundedRectangle(cornerRadius: P.Radius.base).strokeBorder(P.border))
    }
}

/// A field that takes one thing to a line.
private struct LinesField: View {
    let label: String
    var placeholder = ""
    var hint = ""
    @SwiftUI.Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 12, weight: .semibold))
            TextField(placeholder, text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 12, design: .monospaced))
                .lineLimit(2...8)
                .autocorrectionDisabled()
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(P.bg, in: RoundedRectangle(cornerRadius: P.Radius.sm))
                .overlay(RoundedRectangle(cornerRadius: P.Radius.sm).strokeBorder(focused ? P.primary : P.border))
                .focused($focused)
                .accessibilityLabel(label)
            if !hint.isEmpty { Text(hint).font(.vMeta).foregroundStyle(P.textSecondary) }
        }
    }
}
