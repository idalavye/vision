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

/// Release notes, which are Markdown: changelog lines, or whatever came with a release.
private struct NoteLines: View {
    let lines: [String]

    var body: some View {
        MarkdownText(source: lines.joined(separator: "\n"), size: 13, lineSpacing: 2)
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

    /// The disk image takes over once it was asked for, and is all there is when Vision cannot install by itself.
    private var diskImage: Bool { updates.download != .idle || !updates.canInstall }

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
                if diskImage {
                    imageState
                    imageButtons
                } else {
                    installState
                    installButtons
                }
            }
        }
        .padding(20)
        .frame(width: 440)
        .background(P.bg)
        .foregroundStyle(P.text)
        .onExitCommand { updates.installLater() }
    }

    private func line(_ text: String, _ color: Color = P.textSecondary) -> some View {
        Text(text).font(.vMeta).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }

    /// For what cannot say how far it is.
    private func working(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            Text(text).font(.vMeta).foregroundStyle(P.textSecondary)
        }
    }

    private func progress(_ value: Double, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ProgressView(value: value).progressViewStyle(.linear).tint(P.primary).accessibilityLabel(text)
            Text(text).font(.vMeta.monospacedDigit()).foregroundStyle(P.textSecondary)
        }
    }

    // MARK: Install and relaunch

    @ViewBuilder private var installState: some View {
        switch updates.install {
        case .idle:
            line("Vision downloads the new version, checks it and opens it again. You do not have to drag anything.")
        case .downloading(let value):
            progress(value, "Downloading… \(Int(value * 100))%")
        case .checking:
            working("Checking the new version…")
        case .ready:
            line("Downloaded and checked. It is ready to install.", P.success)
        case .asks(let reasons):
            VStack(alignment: .leading, spacing: 4) {
                line("Downloaded and checked. Vision has to quit to install it.", P.success)
                ForEach(reasons, id: \.self) { line($0, P.caution) }
            }
        case .installing:
            working("Restarting Vision…")
        case .failed(let sentence):
            line(sentence, P.caution).textSelection(.enabled)
        }
    }

    private var installButtons: some View {
        HStack(spacing: 8) {
            if case .asks = updates.install {
                Spacer()
                Button("Later") { updates.installLater() }.buttonStyle(ActionButtonStyle()).keyboardShortcut(.cancelAction)
                // Not the default: Return must not throw work away.
                Button("Install now") { updates.installNow() }.buttonStyle(ActionButtonStyle(primary: true))
            } else if updates.install != .installing {
                // After a failure the room goes to the disk image.
                if updates.skipped != updates.available?.version, !retry {
                    Button("Skip this version") { updates.skip() }.buttonStyle(QuietButtonStyle()).padding(.leading, -8)
                }
                Spacer()
                if retry {
                    Button("Open disk image") { updates.startDownload() }.buttonStyle(ActionButtonStyle())
                }
                if updates.install.underway {
                    Button("Cancel") { updates.cancelInstall() }.buttonStyle(ActionButtonStyle())
                }
                Button("Later") { updates.installLater() }.buttonStyle(ActionButtonStyle()).keyboardShortcut(.cancelAction)
                if !updates.install.underway {
                    Button(retry ? "Try again" : "Install and relaunch") { updates.installAndRelaunch() }
                        .buttonStyle(ActionButtonStyle(primary: true))
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        // The same height with and without buttons, so the sheet does not jump as Vision goes.
        .frame(minHeight: 30)
    }

    private var retry: Bool {
        if case .failed = updates.install { return true }
        return false
    }

    // MARK: The disk image

    private var downloading: Bool {
        if case .running = updates.download { return true }
        return false
    }

    @ViewBuilder private var imageState: some View {
        switch updates.download {
        case .idle:
            VStack(alignment: .leading, spacing: 4) {
                if updates.available?.zip != nil, let obstacle = updates.obstacle { line(obstacle, P.caution) }
                line("Download saves the disk image to your Downloads folder, checks it and opens it.")
            }
        case .running(let value):
            progress(value, "Downloading… \(Int(value * 100))%")
        case .done:
            line("Downloaded and matched against the release's checksum. Quit Vision, then drag the new one to Applications.", P.success)
        case .failed(let sentence):
            line(sentence, P.caution).textSelection(.enabled)
        }
    }

    private var imageButtons: some View {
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
                if downloading {
                    Button("Cancel download") { updates.cancelDownload() }.buttonStyle(ActionButtonStyle())
                }
                Button("Later") { updates.sheet = nil }.buttonStyle(ActionButtonStyle()).keyboardShortcut(.cancelAction)
                if !downloading {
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
        if let version = updates.available?.version {
            switch updates.install {
            case .downloading(let value): return "Downloading Vision \(version)… \(Int(value * 100))%"
            case .checking: return "Checking Vision \(version)…"
            case .ready, .asks: return "Vision \(version) is downloaded and ready to install."
            case .installing: return "Restarting Vision…"
            case .failed(let sentence): return sentence
            case .idle: break
            }
        }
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
