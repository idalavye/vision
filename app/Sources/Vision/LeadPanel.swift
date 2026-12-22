import SwiftUI
import VisionLead

/// The side panel: what is live, where work comes from, the focused session's terminal and changes, and the lead's
/// switches. It can be hidden from the title bar.
struct LeadPanel: View {
    private var lead: LeadModel { .shared }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Panel", selection: SwiftUI.Binding(get: { lead.panelTab }, set: { lead.panelTab = $0 })) {
                ForEach(LeadModel.PanelTab.allCases) { tab in Text(tab.label).tag(tab) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            ScrollView {
                Group {
                    switch lead.panelTab {
                    case .live: LivePane()
                    case .sources: SourcesPane()
                    case .terminal: TerminalPane()
                    case .settings: LeadSettingsPane()
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 16)
            }
            .scrollIndicators(.automatic)
        }
    }
}

private struct LivePane: View {
    @Environment(AppModel.self) private var model
    private var lead: LeadModel { .shared }

    var body: some View {
        let sessions = lead.sessions
        let waitingTasks = model.waiting
        VStack(alignment: .leading, spacing: 14) {
            group("Waiting on you", accent: true, sessions.filter { $0.state == .waiting }, tasks: waitingTasks)
            group("Working", accent: false, sessions.filter { $0.state == .working }, tasks: [])
            group("Can wait", accent: false, sessions.filter { $0.state == .queued || $0.state == .stopped || $0.state == .done }, tasks: [])
        }
    }

    @ViewBuilder
    private func group(_ title: String, accent: Bool, _ sessions: [LeadSession], tasks: [VTask]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.vSection).foregroundStyle(accent ? P.primary : P.textSecondary)
                Text("\(sessions.count + tasks.count)").font(.system(size: 11)).foregroundStyle(P.textSecondary)
            }
            .padding(.horizontal, 8)
            .frame(height: 22)
            if sessions.isEmpty && tasks.isEmpty {
                Text("None").font(.system(size: 12)).foregroundStyle(P.textSecondary).padding(.horizontal, 8)
            }
            ForEach(sessions) { session in
                Button {
                    lead.focus = .session(session.id)
                } label: {
                    row(ref: session.ref, title: session.name ?? session.title, line: session.lastLine.isEmpty ? session.state.word : session.lastLine)
                }
                .buttonStyle(SourceRowStyle(selected: lead.focus == .session(session.id)))
            }
            ForEach(tasks) { task in
                Button {
                    Task { await model.open(task.id) }
                } label: {
                    row(ref: task.key, title: task.title, line: task.asks?.first?.plain ?? task.last)
                }
                .buttonStyle(SourceRowStyle())
            }
        }
    }

    private func row(ref: String?, title: String, line: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                if let ref, ref.count <= 14 { RefChip(text: ref) }
                Text(title).font(.system(size: 13)).lineLimit(1)
            }
            Text(line).font(.system(size: 11)).foregroundStyle(P.textSecondary).lineLimit(2)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
    }
}

private struct SourcesPane: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                SectionHeader(title: "Watching")
                ForEach(model.sources) { source in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Circle().fill(source.on ? P.success : P.border).frame(width: 6, height: 6)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(source.label).font(.system(size: 13))
                            Text(source.detail).font(.system(size: 11)).foregroundStyle(P.textSecondary).lineLimit(2)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                }
                if model.sources.isEmpty {
                    Text("Nothing is connected yet.").font(.system(size: 12)).foregroundStyle(P.textSecondary).padding(.horizontal, 8)
                }
                Button("Connect GitLab, Jira or Slack…") { model.route = .setup }
                    .buttonStyle(QuietButtonStyle())
            }
            VStack(alignment: .leading, spacing: 2) {
                SectionHeader(title: "Latest")
                if model.stream.isEmpty {
                    Text("Nothing has come in yet.").font(.system(size: 12)).foregroundStyle(P.textSecondary).padding(.horizontal, 8)
                }
                ForEach(model.stream) { event in
                    Button {
                        if let task = event.taskId { Task { await model.open(task, showing: event.id) } }
                    } label: {
                        HStack(alignment: .top, spacing: 8) {
                            PlatformSquare(kind: event.source).padding(.top, 5)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("\(event.who) · \(Rel.ago(event.at))").font(.system(size: 11)).foregroundStyle(P.textSecondary)
                                Text(event.text).font(.system(size: 12)).lineLimit(3).multilineTextAlignment(.leading)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(SourceRowStyle())
                }
            }
        }
    }
}

private struct TerminalPane: View {
    private var lead: LeadModel { .shared }

    var body: some View {
        if let session = lead.focusedSession {
            let run = lead.runs[session.id]
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    SectionHeader(title: "Terminal · \(session.name ?? session.title)")
                    if let commands = run?.terminal, !commands.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(commands) { command in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("$ \(command.command)").foregroundStyle(command.failed ? P.caution : P.text)
                                    if !command.output.isEmpty {
                                        Text(tail(command.output)).foregroundStyle(P.textSecondary)
                                    }
                                }
                            }
                        }
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(P.bgSecondary, in: RoundedRectangle(cornerRadius: 8))
                    } else {
                        Text("No commands yet.").font(.system(size: 12)).foregroundStyle(P.textSecondary).padding(.horizontal, 8)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    let totals = run?.totals ?? (added: 0, removed: 0)
                    SectionHeader(title: "Changes  +\(totals.added) −\(totals.removed)")
                    ForEach(run?.changes ?? []) { change in
                        HStack(spacing: 8) {
                            Text(change.path).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.head)
                            Spacer(minLength: 4)
                            Text("+\(change.added)").foregroundStyle(P.success)
                            Text("−\(change.removed)").foregroundStyle(P.caution)
                        }
                        .font(.system(size: 11, design: .monospaced))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                    }
                    if (run?.changes ?? []).isEmpty {
                        Text("No files changed yet.").font(.system(size: 12)).foregroundStyle(P.textSecondary).padding(.horizontal, 8)
                    }
                    Text("Counted from the edits it made: lines it wrote and lines they replaced.")
                        .font(.system(size: 11))
                        .foregroundStyle(P.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.top, 4)
                }
            }
        } else {
            Text("Open a session to see its terminal and the files it changed.")
                .font(.system(size: 12))
                .foregroundStyle(P.textSecondary)
                .padding(8)
        }
    }

    /// The last lines of a command's output.
    private func tail(_ output: String) -> String {
        let lines = output.split(separator: "\n", omittingEmptySubsequences: false)
        return lines.suffix(12).joined(separator: "\n")
    }
}

private struct LeadSettingsPane: View {
    @Environment(AppModel.self) private var model
    private var lead: LeadModel { .shared }

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(title: "The assistant")
                toggle("It makes small decisions itself", detail: "Stops, resumes, queues and messages sessions on this Mac.", isOn: SwiftUI.Binding(get: { lead.policy.smallDecisions }, set: { on in lead.setPolicy { $0.smallDecisions = on } }))
                toggle("It may start sessions on its own", detail: "Off unless you turn it on: pi runs commands without asking.", isOn: SwiftUI.Binding(get: { lead.policy.startsSessionsOnItsOwn }, set: { on in lead.setPolicy { $0.startsSessionsOnItsOwn = on } }))
                toggle("Keep step summaries quiet", detail: "The log shows decisions and what needs you.", isOn: SwiftUI.Binding(get: { lead.policy.quietSteps }, set: { on in lead.setPolicy { $0.quietSteps = on } }))
                Text("Nothing leaves this Mac without you: comments, approvals, merges and messages are drafts with a Send button.")
                    .font(.system(size: 11))
                    .foregroundStyle(P.textSecondary)
                    .padding(.horizontal, 8)
            }
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(title: "Appearance")
                Picker("Theme", selection: $model.appearance) {
                    ForEach(Appearance.allCases, id: \.self) { look in Text(look.title).tag(look) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 8)
                toggle("Space icons", detail: nil, isOn: SwiftUI.Binding(get: { lead.spaceIcons }, set: { lead.spaceIcons = $0 }))
                toggle("macOS notifications", detail: nil, isOn: $model.notificationsOn)
                toggle("Only for what needs a decision", detail: nil, isOn: $model.notifyOnlyNeeded)
                    .disabled(!model.notificationsOn)
                toggle("Monospaced session flow", detail: nil, isOn: SwiftUI.Binding(get: { lead.monoFlow }, set: { lead.monoFlow = $0 }))
            }
            Button("All settings…") { model.route = .setup }.buttonStyle(QuietButtonStyle())
        }
    }

    private func toggle(_ title: String, detail: String?, isOn: SwiftUI.Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13))
                if let detail { Text(detail).font(.system(size: 11)).foregroundStyle(P.textSecondary) }
            }
        }
        .toggleStyle(.checkbox)
        .padding(.horizontal, 8)
    }
}
