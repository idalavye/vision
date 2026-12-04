import SwiftUI

/// One thing the assistant read or ran while answering, as the core reports it.
struct ToolCall: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    /// "Read Jira issue PAY-12".
    var title: String
    /// "running", "waiting" (for your press), "done", "failed" or "denied".
    var status: String
    var detail: String?
    /// What it is about to be run with, while it waits.
    var args: String?
    var canAlways: Bool
}

/// The core's `chat.tool` notification.
struct ToolCallNews: Decodable, Sendable {
    struct Params: Decodable, Sendable {
        var requestId: String
        var call: ToolCall
    }
    var params: Params
}

extension AppModel {
    /// A call started, finished or is waiting. Only the answer still being written takes news; a finished one has
    /// the whole list already.
    func noteToolCall(_ line: Data) {
        guard let news = try? JSONDecoder().decode(ToolCallNews.self, from: line).params,
              let index = chat.firstIndex(where: { $0.request == news.requestId && $0.pending })
        else { return }
        if let at = chat[index].tools.firstIndex(where: { $0.id == news.call.id }) {
            chat[index].tools[at] = news.call
        } else {
            chat[index].tools.append(news.call)
        }
    }

    /// The only way a tool that is not read-only gets to run: one press, for one call. `decision` is "once", "always"
    /// or "deny".
    func allowCall(_ call: ToolCall, _ decision: String) async {
        func change(_ edit: (inout ToolCall) -> Void) {
            for index in chat.indices {
                if let at = chat[index].tools.firstIndex(where: { $0.id == call.id }) { edit(&chat[index].tools[at]) }
            }
        }
        // The buttons go at once, so one press is one answer.
        change { $0.status = decision == "deny" ? "denied" : "running" }
        struct Done: Decodable, Sendable { let ok: Bool }
        do {
            guard let core else { throw CoreError(message: "Vision's core is not running.") }
            let _: Done = try await core.call("chat.allow", ["callId": .string(call.id), "decision": .string(decision)])
        } catch {
            change {
                $0.status = "failed"
                $0.detail = error.localizedDescription
            }
        }
    }
}

/// A quiet line for each call, and a card with buttons for one that waits.
struct ToolCallList: View {
    let calls: [ToolCall]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(calls) { call in
                if call.status == "waiting" { ToolCallAsk(call: call) } else { ToolCallLine(call: call) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ToolCallLine: View {
    let call: ToolCall

    private var mark: (symbol: String, color: Color, word: String) {
        switch call.status {
        case "done": ("checkmark", P.textSecondary, "")
        case "failed": ("exclamationmark.triangle", P.caution, "failed")
        case "denied": ("slash.circle", P.caution, "not run")
        default: ("circle.dotted", P.textSecondary, "running")
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: mark.symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(mark.color)
                .frame(width: 12)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(mark.word.isEmpty ? call.title : "\(call.title) · \(mark.word)")
                    .foregroundStyle(P.textSecondary)
                if let detail = call.detail {
                    Text(detail).foregroundStyle(mark.color)
                }
            }
            .font(.vMeta)
            .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct ToolCallAsk: View {
    @Environment(AppModel.self) private var model
    let call: ToolCall

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Vision asks to run a tool").font(.system(size: 12, weight: .semibold)).foregroundStyle(P.caution)
                Text(call.title).font(.vRowTitle)
                Text("It may change something outside Vision. Nothing runs until you allow it.").font(.vMeta).foregroundStyle(P.textSecondary)
            }
            if let args = call.args, args != "{}" {
                ScrollView {
                    Text(args)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 140)
                .fixedSize(horizontal: false, vertical: true)
                .padding(8)
                .background(P.bgSecondary, in: RoundedRectangle(cornerRadius: P.Radius.sm))
            }
            HStack(spacing: 8) {
                Button("Allow once") { Task { await model.allowCall(call, "once") } }.buttonStyle(ActionButtonStyle(primary: true))
                if call.canAlways {
                    Button("Always allow this tool") { Task { await model.allowCall(call, "always") } }.buttonStyle(ActionButtonStyle())
                }
                Button("Don't allow") { Task { await model.allowCall(call, "deny") } }.buttonStyle(QuietButtonStyle())
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(P.cautionLight, in: RoundedRectangle(cornerRadius: P.Radius.base))
        .overlay(RoundedRectangle(cornerRadius: P.Radius.base).strokeBorder(P.caution.opacity(0.4)))
    }
}

extension AppModel {
    /// The core keeps nothing: it is told at each start, and on each change.
    func applyCodeMode() async {
        struct Mode: Decodable, Sendable { let on: Bool }
        let _: Mode? = try? await core?.call("chat.setCodeMode", ["on": .bool(codeMode)])
    }
}

struct CodeModeRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        SwitchRow(title: "Let the assistant write scripts", hint: "For work that takes many tool calls. A script runs sealed off, with no files and no network, and still asks before a tool that may change something.", isOn: $model.codeMode)
    }
}

