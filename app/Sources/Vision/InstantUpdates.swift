import AppKit
import SwiftUI

/// GitLab's webhook as the core reports it: whether it is on, where it listens on this computer, the secret GitLab has
/// to send, and when something last arrived.
struct GitLabWebhook: Decodable, Sendable, Equatable {
    var on: Bool
    var url: String
    var token: String
    var lastEventAt: String?

    /// The address to give GitLab: the public one in front of the local path, or the local one when none is given.
    func address(publicAddress: String) -> String {
        var base = publicAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty, let path = URL(string: url)?.path else { return url }
        if !base.contains("://") { base = "https://" + base }
        while base.hasSuffix("/") { base.removeLast() }
        return base.hasSuffix(path) ? base : base + path
    }

    /// "127.0.0.1:4747", what a tunnel has to forward to.
    var localHost: String {
        guard let parts = URLComponents(string: url), let host = parts.host, let port = parts.port else { return url }
        return "\(host):\(port)"
    }
}

/// The "Instant updates" part of the connected GitLab row in Settings → Tools.
struct InstantUpdates: View {
    @Environment(AppModel.self) private var model
    @State private var publicAddress = ""

    private var webhook: GitLabWebhook? { model.gitlabWebhook }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Rectangle().fill(P.border).frame(height: 1)
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Instant updates").font(.system(size: 13, weight: .medium))
                    Text("GitLab's webhook tells Vision as things happen. Checking carries on as a safety net.")
                        .font(.vMeta).foregroundStyle(P.textSecondary)
                }
                Spacer()
                Toggle("Instant updates", isOn: SwiftUI.Binding(get: { webhook?.on == true }, set: { on in Task { await model.setInstantUpdates(on) } }))
                    .toggleStyle(.switch).controlSize(.small).labelsHidden().tint(P.primary)
            }
            if let webhook, webhook.on { details(webhook) }
        }
        .onAppear { publicAddress = Settings.string("tools.gitlab.publicAddress") ?? "" }
    }

    @ViewBuilder private func details(_ webhook: GitLabWebhook) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            FormField(label: "Public address", placeholder: "https://something.example", text: $publicAddress)
                .onChange(of: publicAddress) { _, typed in
                    let kept = typed.trimmingCharacters(in: .whitespacesAndNewlines)
                    Settings.set(kept.isEmpty ? nil : kept, for: "tools.gitlab.publicAddress")
                }
            Text("GitLab cannot reach this computer by itself: Vision listens only on \(webhook.localHost), so run a tunnel or relay to it and enter its public address.")
                .font(.vMeta)
                .foregroundStyle(P.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if publicAddress.lowercased().hasPrefix("http://") {
            Text("Over http:// the secret token travels unprotected. Use https://.").font(.vMeta).foregroundStyle(P.caution)
        }
        CopyRow(label: "URL", value: webhook.address(publicAddress: publicAddress))
        VStack(alignment: .leading, spacing: 4) {
            CopyRow(label: "Secret token", value: webhook.token)
            Button("New secret") { Task { await model.newWebhookSecret() } }
                .buttonStyle(QuietButtonStyle())
                .padding(.leading, -8)
                .help("The old one stops working until you paste the new one into GitLab.")
        }
        VStack(alignment: .leading, spacing: 4) {
            Text("In the GitLab project, open Settings → Webhooks, paste both, and tick:").font(.vMeta)
            Text("Comments · Merge request events · Pipeline events").font(.system(size: 12, weight: .semibold))
        }
        TimelineView(.periodic(from: .now, by: 30)) { time in
            Text(lastEvent(webhook, now: time.date)).font(.vMeta).foregroundStyle(P.textSecondary)
        }
    }

    private func lastEvent(_ webhook: GitLabWebhook, now: Date) -> String {
        guard let at = webhook.lastEventAt else { return "No events yet" }
        let ago = Rel.ago(at, now: max(now, .now))
        return ago == "now" ? "Last event: just now" : "Last event: \(ago) ago"
    }
}

/// A value to paste somewhere else, with its Copy button.
private struct CopyRow: View {
    let label: String
    let value: String
    @State private var copied: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 12, weight: .semibold))
            HStack(spacing: 8) {
                Text(value)
                    .font(.system(size: 12, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(P.bgSecondary, in: RoundedRectangle(cornerRadius: P.Radius.sm))
                Button(copied == value ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(value, forType: .string)
                    copied = value
                }
                .buttonStyle(ActionButtonStyle())
                .accessibilityLabel("Copy \(label)")
            }
        }
    }
}
