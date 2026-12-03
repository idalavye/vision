import SwiftUI

// What the engineer sees of updates: a mark in the title bar, the sheet it opens, "What's new", and the Settings rows.

/// A small arrow beside the title bar's lists while there is a newer version you have not skipped. The button style
/// comes from where it is placed.
struct UpdateMarker: View {
    @Environment(UpdateCenter.self) private var updates

    var body: some View {
        if let release = updates.offered {
            Button { updates.show() } label: {
                Image(systemName: "arrow.down.circle.fill").font(.system(size: 13, weight: .semibold))
            }
            .help("Vision \(release.version) is available")
            .accessibilityLabel("Update available: Vision \(release.version)")
        }
    }
}

/// Goes on the window's content: it holds the two sheets.
struct UpdateSheets: ViewModifier {
    @State private var updates = UpdateCenter.shared

    func body(content: Content) -> some View {
        content
            .sheet(item: $updates.sheet) { sheet in
                switch sheet {
                case .update: UpdateSheet().environment(updates)
                case .whatsNew(let title, let sections): WhatsNewSheet(title: title, sections: sections) { updates.sheet = nil }
                }
            }
            .environment(updates)
            .task {
                // A sheet asked for before the window is on screen can be lost.
                try? await Task.sleep(for: .milliseconds(800))
                // Opened at login the window is hidden, and the news waits until it is shown.
                if !NSApp.isHidden { updates.presentNews() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didUnhideNotification)) { _ in updates.presentNews() }
    }
}

/// Lines starting "- " as bullets, anything else as it is.
private struct NoteLines: View {
    let lines: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                if line.hasPrefix("- ") {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•").foregroundStyle(P.textSecondary).accessibilityHidden(true)
                        Text(line.dropFirst(2)).fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                } else {
                    Text(line).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(.vBody)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// As tall as its content, and scrolling only when that would be too tall for a sheet.
private struct Fitting<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }
        .frame(maxHeight: 300)
    }
}

struct UpdateSheet: View {
    @Environment(UpdateCenter.self) private var updates

    private var busy: Bool {
        if case .running = updates.download { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let release = updates.available {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Vision \(release.version) is available").font(.system(size: 17, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    if let current = updates.current { Text("You have \(current).").font(.vMeta).foregroundStyle(P.textSecondary) }
                }
                Fitting {
                    NoteLines(lines: release.notes.isEmpty ? ["No notes came with this release."] : release.notes.split(separator: "\n").map(String.init))
                }
                state
                buttons
            }
        }
        .padding(20)
        .frame(width: 440)
        .background(P.bg)
        .foregroundStyle(P.text)
        .onExitCommand { updates.sheet = nil }
    }

    @ViewBuilder private var state: some View {
        switch updates.download {
        case .idle:
            Text("Download saves the disk image to your Downloads folder, checks it and opens it.").font(.vMeta).foregroundStyle(P.textSecondary)
        case .running(let value):
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: value).tint(P.primary).accessibilityLabel("Download")
                Text("Downloading… \(Int(value * 100))%").font(.vMeta.monospacedDigit()).foregroundStyle(P.textSecondary)
            }
        case .done:
            Text("Downloaded and matched against the release's checksum. Quit Vision, then drag the new one to Applications.")
                .font(.vMeta).foregroundStyle(P.success).fixedSize(horizontal: false, vertical: true)
        case .failed(let sentence):
            Text(sentence).font(.vMeta).foregroundStyle(P.caution).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            if case .done(let file) = updates.download {
                Spacer()
                Button("Open again") { NSWorkspace.shared.open(file) }.buttonStyle(ActionButtonStyle())
                Button("Done") { updates.sheet = nil }.buttonStyle(ActionButtonStyle(primary: true)).keyboardShortcut(.defaultAction)
            } else {
                if updates.skipped != updates.available?.version {
                    Button("Skip this version") { updates.skip() }.buttonStyle(QuietButtonStyle()).padding(.leading, -8)
                }
                Spacer()
                if busy {
                    Button("Cancel download") { updates.cancelDownload() }.buttonStyle(ActionButtonStyle())
                }
                Button("Later") { updates.sheet = nil }.buttonStyle(ActionButtonStyle()).keyboardShortcut(.cancelAction)
                if !busy {
                    Button(updates.download == .idle ? "Download" : "Try again") { updates.startDownload() }
                        .buttonStyle(ActionButtonStyle(primary: true))
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
    }
}

struct WhatsNewSheet: View {
    let title: String
    let sections: [ChangelogSection]
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.system(size: 17, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Fitting {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(sections) { section in
                        VStack(alignment: .leading, spacing: 6) {
                            if sections.count > 1 {
                                Text([section.version, section.date].compactMap { $0 }.joined(separator: " · "))
                                    .font(.vRowTitle).accessibilityAddTraits(.isHeader)
                            }
                            NoteLines(lines: section.lines.map { "- \($0)" })
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button("Done", action: close).buttonStyle(ActionButtonStyle(primary: true)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
        .background(P.bg)
        .foregroundStyle(P.text)
        .onExitCommand(perform: close)
    }
}

/// Settings → Updates.
struct UpdateRows: View {
    @Environment(UpdateCenter.self) private var updates

    private var versionLine: String {
        guard let current = updates.current else { return "Vision, development build" }
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        return "Vision \(current)" + (build.map { " (\($0))" } ?? "")
    }

    /// A snapshot run has no bundle, but it pictures the app people install.
    private var works: Bool { updates.checks || Snapshotter.folder != nil }

    private var status: String {
        guard works else { return "This is a development build; it does not check for updates." }
        if updates.checking { return "Checking…" }
        guard let when = updates.lastChecked else { return "Not checked yet." }
        let ago = when.timeIntervalSinceNow > -60 ? "just now" : when.formatted(.relative(presentation: .named))
        return [updates.result, "Checked \(ago)."].compactMap { $0 }.joined(separator: " ")
    }

    var body: some View {
        @Bindable var updates = updates
        VStack(alignment: .leading, spacing: 0) {
            Text(versionLine).font(.system(size: 13, weight: .medium)).textSelection(.enabled).padding(.vertical, 8)
            Rectangle().fill(P.border).frame(height: 1)
            SwitchRow(
                title: "Check for updates automatically",
                hint: "Once a day Vision asks GitHub for the latest release. Nothing about you or your tasks is sent, only the request.",
                isOn: $updates.automatic, enabled: works
            )
            Rectangle().fill(P.border).frame(height: 1)
            HStack(spacing: 12) {
                Text(status).font(.vMeta).foregroundStyle(P.textSecondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if updates.available != nil {
                    Button("Show update") { updates.show() }.buttonStyle(ActionButtonStyle(primary: true))
                }
                Button("Check now") { Task { await updates.check(asked: true) } }
                    .buttonStyle(ActionButtonStyle())
                    .disabled(!works || updates.checking)
                    .opacity(works ? 1 : 0.45)
            }
            .padding(.vertical, 8)
            Button("What's new in this version") { updates.showWhatsNew() }.buttonStyle(QuietButtonStyle()).padding(.leading, -8)
        }
    }
}
