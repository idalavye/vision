import AppKit
import SwiftUI

/// The pictures of the assistant as a harness: the lines for what it read and ran, and the card that asks. The values
/// are made up.
extension Snapshotter {
    static func harness(to folder: URL, model: AppModel) async {
        let chatBefore = model.chat
        defer { model.chat = chatBefore }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let suffix = appearance == .aqua ? "light" : "dark"
            await toolRows(to: folder, model: model, appearance: appearance, suffix: suffix)
        }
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
