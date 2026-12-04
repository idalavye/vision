import AppKit
import SwiftUI

/// The core's `mcp.status`: the servers in `mcp.json`, and what each offers the assistant.
struct McpStatus: Decodable, Sendable {
    struct Tool: Decodable, Sendable, Identifiable, Hashable {
        var name: String
        var description: String
        /// "reads" (runs without asking), "asks" or "always".
        var access: String
        var id: String { name }
    }

    struct Server: Decodable, Sendable, Identifiable, Hashable {
        var name: String
        /// The command that is run, or the address that is reached.
        var runs: String
        /// What a saved token belongs to; a changed entry has another.
        var target: String
        var needsToken: Bool
        /// "starting", "ready", "needs-token" or "error".
        var state: String
        var error: String?
        var tools: [Tool]
        var id: String { name }
    }

    var file: String
    var problem: String?
    var servers: [Server]
}

extension AppModel {
    /// Tokens are in the Keychain and the core keeps them in memory only, so it is handed them again at each start.
    /// One saved for a different command or address is not sent.
    func applySavedMcpTokens() async {
        guard let core else { return }
        mcp = try? await core.call("mcp.status")
        for server in mcp?.servers ?? [] where server.state == "needs-token" && Settings.string("mcp.\(server.name).target") == server.target {
            guard let token = await Settings.secretInBackground("mcp_key:\(server.name)") else { continue }
            let _: McpStatus? = try? await core.call("mcp.setToken", ["name": .string(server.name), "target": .string(server.target), "token": .string(token)])
        }
        mcp = try? await core.call("mcp.status")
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
        if let why = await mcpCall("mcp.reload") { return why }
        await applySavedMcpTokens()
        return nil
    }

    /// Saves a server's token in the Keychain, for this command or address only, and hands it over. Nil forgets it.
    func setMcpToken(_ server: McpStatus.Server, _ token: String?) async -> String? {
        if let why = await mcpCall("mcp.setToken", ["name": .string(server.name), "target": .string(server.target), "token": .string(token ?? "")]) { return why }
        guard Settings.setSecret(token, for: "mcp_key:\(server.name)") else { return "The Keychain refused the token. It works until Vision quits; it was not saved." }
        Settings.set(token == nil ? nil : server.target, for: "mcp.\(server.name).target")
        Settings.set(token.map { String($0.suffix(4)) }, for: "mcp.\(server.name).keyTail")
        return nil
    }

    func askAgain(_ server: McpStatus.Server, tool: String) async {
        _ = await mcpCall("mcp.askAgain", ["name": .string(server.name), "tool": .string(tool)])
    }

    /// Opens `mcp.json` in whatever edits JSON on this Mac, writing an empty one first.
    func openMcpFile() {
        guard let path = mcp?.file else { return }
        let url = URL(fileURLWithPath: path)
        if !FileManager.default.fileExists(atPath: path) {
            try? "{\n  \"servers\": {}\n}\n".write(to: url, atomically: true, encoding: .utf8)
        }
        NSWorkspace.shared.open(url)
    }
}

struct McpServersList: View {
    @Environment(AppModel.self) private var model
    // In a snapshot render one server starts open, so the picture shows its tools.
    @State private var open: String? = Snapshotter.folder == nil ? nil : Snapshotter.openServer
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            let servers = model.mcp?.servers ?? []
            if servers.isEmpty {
                Text("No servers yet. Add one in mcp.json, then press Reload.").font(.vMeta).foregroundStyle(P.textSecondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(servers.enumerated()), id: \.element.id) { index, server in
                        if index > 0 { Rectangle().fill(P.border).frame(height: 1) }
                        McpServerRow(server: server, open: open == server.name) { open = open == server.name ? nil : server.name }
                    }
                }
                .background(P.bg, in: RoundedRectangle(cornerRadius: P.Radius.base))
                .clipShape(RoundedRectangle(cornerRadius: P.Radius.base))
                .overlay(RoundedRectangle(cornerRadius: P.Radius.base).strokeBorder(P.border))
            }
            if let said = problem ?? model.mcp?.problem {
                Text(said).font(.vMeta).foregroundStyle(P.caution).textSelection(.enabled)
            }
            HStack(spacing: 8) {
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
    @State private var token = ""
    @State private var problem: String?

    private var tag: String {
        switch server.state {
        case "ready": "Ready"
        case "starting": "Starting"
        case "needs-token": "Needs token"
        default: "Error"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(server.name).font(.system(size: 13, weight: .semibold))
                        Text(server.runs).font(.system(size: 11, design: .monospaced)).foregroundStyle(P.textSecondary).lineLimit(1).truncationMode(.middle)
                        if let error = server.error {
                            Text(error).font(.vMeta).foregroundStyle(P.caution).fixedSize(horizontal: false, vertical: true)
                        } else if server.state == "ready" {
                            Text("\(server.tools.count) tool\(server.tools.count == 1 ? "" : "s")").font(.vMeta).foregroundStyle(P.textSecondary)
                        }
                    }
                    Spacer(minLength: 8)
                    Tag(text: tag, active: server.state == "ready")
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

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(server.tools) { tool in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(tool.name).font(.system(size: 12, weight: .semibold, design: .monospaced))
                        if !tool.description.isEmpty { Text(tool.description).font(.vMeta).foregroundStyle(P.textSecondary).lineLimit(2) }
                    }
                    Spacer(minLength: 8)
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
            }
            if server.needsToken { tokenForm }
            if let problem { Text(problem).font(.vMeta).foregroundStyle(P.caution).textSelection(.enabled) }
        }
    }

    @ViewBuilder private var tokenForm: some View {
        let saved = Settings.string("mcp.\(server.name).target") == server.target ? Settings.string("mcp.\(server.name).keyTail") : nil
        FormField(label: "Token", placeholder: saved.map { String(repeating: "•", count: 16) + $0 } ?? "Paste the token", hint: "Kept in the Keychain on this Mac, never in mcp.json.", secure: true, text: $token)
        HStack(spacing: 8) {
            Button("Save token") {
                Task {
                    problem = await model.setMcpToken(server, token)
                    if problem == nil { token = "" }
                }
            }
            .buttonStyle(ActionButtonStyle(primary: true))
            .disabled(token.isEmpty)
            .opacity(token.isEmpty ? 0.45 : 1)
            if saved != nil {
                Button("Remove from this device") { Task { problem = await model.setMcpToken(server, nil) } }.buttonStyle(QuietButtonStyle())
            }
        }
    }
}
