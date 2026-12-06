import SwiftUI

/// What the core's `pi` extension reports: whether Vision's extension is in pi, which sessions can receive, and the
/// last thing each one said.
struct PiLink: Codable, Hashable, Sendable {
    struct Said: Codable, Hashable, Sendable {
        var sessionId: String
        var name: String
        var text: String
        var at: String
    }

    /// pi has been run on this Mac, so there is somewhere to install into.
    var available: Bool
    var installed: Bool
    /// Installed, but not the file this Vision would write.
    var outdated: Bool
    var path: String
    var connected: [String]
    var messages: [Said]
}

extension AppModel {
    func canSend(to session: AgentSession) -> Bool { piLink?.connected.contains(session.id) == true }

    /// The connected session a task's session binding names, newest first when two share the name.
    func connectedSession(named ref: String) -> AgentSession? {
        sessions.first { $0.name?.caseInsensitiveCompare(ref) == .orderedSame && canSend(to: $0) }
    }
}

/// A one-line box that sends a prompt to a session. Nothing goes until Send or Return.
struct PromptBox: View {
    @Environment(AppModel.self) private var model
    let session: AgentSession
    /// The task it was sent from, so its flow records it.
    var taskId: String?
    var close: () -> Void

    @State private var text = ""
    @State private var busy = false
    @State private var result: (text: String, failed: Bool)?
    @FocusState private var focused: Bool

    private func send() {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !busy else { return }
        busy = true
        result = nil
        Task {
            let outcome = await model.sendPrompt(prompt, to: session.id, from: taskId)
            busy = false
            result = (outcome.sentence, outcome.failed)
            if !outcome.failed { text = "" }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TextField("Prompt for \(session.title)", text: $text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.vBody)
                    .lineLimit(1...5)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(P.bg, in: RoundedRectangle(cornerRadius: P.Radius.sm))
                    .overlay(RoundedRectangle(cornerRadius: P.Radius.sm).strokeBorder(focused ? P.primary : P.border))
                    .focused($focused)
                    .onSubmit(send)
                    .holdsUnsent(!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button(busy ? "Sending…" : "Send", action: send).buttonStyle(ActionButtonStyle(primary: true)).disabled(busy)
                Button("Close", action: close).buttonStyle(QuietButtonStyle())
            }
            Text(result?.text ?? "It runs in that terminal as if you typed it there.")
                .font(.system(size: 11))
                .foregroundStyle(result?.failed == true ? P.caution : P.textSecondary)
                .textSelection(.enabled)
        }
        .onAppear { focused = true }
    }
}

/// "connected" or "read only", beside a pi session.
struct PiReach: View {
    let connected: Bool
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(connected ? P.success : P.border).frame(width: 6, height: 6)
            Text(connected ? "connected" : "read only").font(.system(size: 12)).foregroundStyle(P.textSecondary)
        }
        .help(connected ? "You can send this session a prompt." : "Vision can read this session, not send to it.")
    }
}

/// The "pi sessions" row of Settings → Tools, opened: what installing does, and the button that does it.
struct PiToolBody: View {
    @Environment(AppModel.self) private var model
    @State private var busy = false
    @State private var problem: String?

    private func run(_ method: String) {
        busy = true
        Task {
            problem = await model.changePi(method)
            busy = false
        }
    }

    var body: some View {
        if let link = model.piLink {
            let path = (link.path as NSString).abbreviatingWithTildeInPath
            VStack(alignment: .leading, spacing: 10) {
                Text("To send a session a prompt, and to let it message you, Vision adds one extension file to pi:")
                    .font(.vMeta)
                Text(path).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                Text("pi runs it in your terminal sessions. It connects to Vision on this computer only, checks a token, and gives the agent a message_vision tool. Sessions already open need /reload. Reading sessions needs none of this.")
                    .font(.vMeta).foregroundStyle(P.textSecondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    if !link.installed {
                        Button("Install in pi") { run("pi.install") }.buttonStyle(ActionButtonStyle(primary: true)).disabled(busy || !link.available)
                            .opacity(link.available ? 1 : 0.45)
                    } else {
                        if link.outdated {
                            Button("Update") { run("pi.install") }.buttonStyle(ActionButtonStyle(primary: true)).disabled(busy)
                        }
                        Button("Remove from pi") { run("pi.uninstall") }.buttonStyle(ActionButtonStyle()).disabled(busy)
                    }
                    if let problem {
                        Text(problem).font(.vMeta).foregroundStyle(P.caution).textSelection(.enabled)
                    } else if !link.available {
                        Text("pi was not found. Run it once first.").font(.vMeta).foregroundStyle(P.textSecondary)
                    } else if link.installed {
                        Text("Removing deletes that file; open sessions disconnect at once.").font(.vMeta).foregroundStyle(P.textSecondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
