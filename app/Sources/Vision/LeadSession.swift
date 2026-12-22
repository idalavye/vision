import AppKit
import SwiftUI
import VisionLead

/// One session in the centre: its space and state, the task it works for, its run as it happens, and a message box to
/// comment or turn it while it works.
struct SessionScreen: View {
    @Environment(AppModel.self) private var model
    private var lead: LeadModel { .shared }
    var id: String
    @State private var feedback = ""
    @State private var skippedStuck = false

    private var session: LeadSession? { lead.orchestrator.session(id) }
    private var run: SessionRun? { lead.runs[id] }
    private var task: VTask? { session?.taskId.flatMap { taskId in model.tasks.first { $0.id == taskId } } }

    var body: some View {
        if let session {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 22) {
                            header(session)
                            if let run, run.stuck, !skippedStuck { stuck(session) }
                            flow(session)
                            if session.state == .waiting, let question = run?.question { questionCard(session, question) }
                            Color.clear.frame(height: 1).id("end")
                        }
                        .frame(maxWidth: AssistantScreen.column, alignment: .leading)
                        .padding(.horizontal, 40)
                        .padding(.top, 28)
                        .padding(.bottom, 20)
                        .frame(maxWidth: .infinity)
                    }
                    .onChange(of: run?.steps.count) {
                        if lead.following { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("end", anchor: .bottom) } }
                    }
                    .onAppear { if lead.following { proxy.scrollTo("end", anchor: .bottom) } }
                }
                composer(session)
            }
            .task(id: id) { await keepReading() }
        } else {
            VStack(spacing: 8) {
                Text("That session is gone.").font(.vTitle)
                Button("Back to the assistant") { lead.focus = .assistant }.buttonStyle(PillButtonStyle())
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Reads the run now and every few seconds while the screen is up.
    private func keepReading() async {
        lead.note = nil
        guard !Snapshotter.writesPictures else { return }
        while !Task.isCancelled {
            await lead.loadRun(id, app: model)
            try? await Task.sleep(for: .seconds(3))
        }
    }

    // MARK: Parts

    private func header(_ session: LeadSession) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if let ref = session.ref, ref.count <= 14 { RefChip(text: ref) }
                Text(session.name ?? session.title).font(.vTitle).lineLimit(2)
                Spacer(minLength: 8)
                StateWord(state: session.state)
            }
            WrapLayout(spacing: 6) {
                ForEach(task?.bindings.filter { $0.kind != .session } ?? [], id: \.self) { binding in
                    Button {
                        if let url = binding.url.flatMap(URL.init(string:)) { NSWorkspace.shared.open(url) }
                    } label: {
                        HStack(spacing: 6) {
                            PlatformSquare(kind: binding.kind.rawValue)
                            Text(binding.name).font(.vChip).lineLimit(1)
                        }
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background(P.card, in: Capsule())
                        .overlay(Capsule().strokeBorder(P.border))
                    }
                    .buttonStyle(.plain)
                    .help(binding.url ?? binding.label)
                }
                Text("Opened in \(lead.spaceName(session.space)), stays there")
                    .font(.system(size: 12))
                    .foregroundStyle(P.textSecondary)
                    .frame(height: 24)
            }
            HStack(spacing: 2) {
                Button(lead.following ? "Unfollow" : "Follow") { lead.following.toggle() }
                if session.state == .working {
                    Button("Stop") { Task { await lead.perform(.stop(id), app: model) } }
                        .disabled(!session.connected)
                        .help(session.connected ? "Stops the run under way" : "Not connected to Vision's extension for pi")
                } else if session.state == .stopped || session.state == .queued {
                    Button("Resume") { Task { await lead.perform(.resume(id), app: model) } }
                        .disabled(!session.connected)
                }
                if session.state != .queued && session.state != .done {
                    Button("Queue") { Task { await lead.perform(.queue(id), app: model) } }
                }
                Button("Ask the assistant") {
                    lead.focus = .assistant
                    Task { await model.send("About the session \(session.name ?? session.title): where does it stand, and what should happen next?") }
                }
                Button("Open terminal") {
                    lead.panelShown = true
                    lead.panelTab = .terminal
                }
                if let task {
                    Button("Open \(task.key)") { Task { await model.open(task.id) } }
                }
            }
            .buttonStyle(QuietButtonStyle())
            .padding(.leading, -9)
        }
    }

    private func stuck(_ session: LeadSession) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("It got stuck here").font(.system(size: 14, weight: .semibold))
            Text("Two of its last steps failed. Tell it what it should know, and it is kept for the next session in \(lead.spaceName(session.space)).")
                .font(.system(size: 13))
                .foregroundStyle(P.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("What should it know next time?", text: $feedback, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .lineLimit(1...4)
                .padding(10)
                .background(P.card, in: RoundedRectangle(cornerRadius: 8))
            HStack(spacing: 8) {
                Button("Save my feedback to memory") {
                    let text = feedback
                    feedback = ""
                    Task { await lead.remember(text, for: session, app: model) }
                }
                .buttonStyle(PillButtonStyle(primary: true))
                .disabled(feedback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Fix it in a new session") {
                    lead.startingBrief = "The session \(session.name ?? session.title) got stuck: \(run?.steps.last(where: { $0.shape == .error })?.text ?? "a tool kept failing"). Find out why and fix it."
                    lead.starting = Space.task.id
                }
                .buttonStyle(PillButtonStyle())
                Button("Skip") { skippedStuck = true }.buttonStyle(QuietButtonStyle())
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(P.cautionLight, in: RoundedRectangle(cornerRadius: P.Radius.card))
    }

    @ViewBuilder
    private func flow(_ session: LeadSession) -> some View {
        if let run {
            VStack(alignment: .leading, spacing: 12) {
                if run.truncated {
                    Text("Older steps are left out.").font(.system(size: 11)).foregroundStyle(P.textSecondary)
                }
                if run.steps.isEmpty {
                    Text("Nothing in its run yet.").font(.system(size: 13)).foregroundStyle(P.textSecondary)
                }
                ForEach(run.steps) { step in StepLine(step: step, mono: lead.monoFlow) }
            }
        } else if let problem = lead.runProblems[id] {
            Text(problem).font(.system(size: 13)).foregroundStyle(P.textSecondary)
        } else {
            Text("Reading its run…").font(.system(size: 13)).foregroundStyle(P.textSecondary)
        }
    }

    private func questionCard(_ session: LeadSession, _ question: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("It has a question for you").font(.system(size: 12, weight: .semibold)).foregroundStyle(P.primary)
                Spacer()
            }
            Text(question.split(whereSeparator: \.isNewline).last.map(String.init) ?? question)
                .font(.system(size: 15, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Yes, go ahead") { answer("Yes, go ahead.", session) }.buttonStyle(PillButtonStyle(primary: true))
                Button("No, not yet") { answer("No, not yet. Wait for me.", session) }.buttonStyle(PillButtonStyle())
            }
            .disabled(!session.connected)
            Text(session.connected ? "Or write your own answer below." : "Not connected, so answer it in its terminal.")
                .font(.system(size: 11))
                .foregroundStyle(P.textSecondary)
        }
        .leadCard()
    }

    private func answer(_ text: String, _ session: LeadSession) {
        Task { await lead.perform(.message(session.id, text: text, mode: .comment), app: model) }
    }

    private func composer(_ session: LeadSession) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("How it goes", selection: SwiftUI.Binding(get: { lead.mode }, set: { lead.mode = $0 })) {
                Text("Add a comment").tag(MessageMode.comment)
                Text("Stop and steer").tag(MessageMode.steer)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help(lead.mode == .comment ? "It keeps going and reads it when its current step ends." : "It stops what it is doing and goes on in the new direction.")
            LeadComposer(
                placeholder: session.connected ? (lead.mode == .comment ? "Comment while it works" : "Tell it where to go instead") : "Not connected to Vision",
                footer: session.connected ? nil : "Install Vision's extension for pi in Settings → Tools",
                disabled: !session.connected
            ) { text in
                Task { await lead.perform(.message(session.id, text: text, mode: lead.mode), app: model) }
            }
            if let note = lead.note {
                Text(note.text).font(.system(size: 12)).foregroundStyle(note.failed ? P.caution : P.textSecondary)
            }
        }
        .frame(maxWidth: AssistantScreen.column)
        .padding(.horizontal, 40)
        .padding(.bottom, 18)
    }
}

/// One step of a run.
private struct StepLine: View {
    var step: SessionRun.Step
    var mono: Bool

    var body: some View {
        switch step.shape {
        case .you:
            HStack {
                Spacer(minLength: 80)
                VStack(alignment: .trailing, spacing: 3) {
                    Text("You").font(.system(size: 11)).foregroundStyle(P.textSecondary)
                    Text(step.text)
                        .font(.system(size: 14))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(P.bgHover, in: RoundedRectangle(cornerRadius: 14))
                        .textSelection(.enabled)
                }
            }
        case .agent:
            if mono {
                Text(step.text).font(.system(size: 13, design: .monospaced)).textSelection(.enabled)
            } else {
                MarkdownText(source: step.text)
            }
        case .tool:
            Label { Text(step.text).lineLimit(2) } icon: { Image(systemName: icon) }
                .font(.system(size: 12, design: mono ? .monospaced : .default))
                .foregroundStyle(P.textSecondary)
        case .subagent:
            VStack(alignment: .leading, spacing: 4) {
                Label("Subagent", systemImage: "person.2").font(.system(size: 11, weight: .semibold)).foregroundStyle(P.textSecondary)
                Text(step.text).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, 12)
            .overlay(alignment: .leading) { Rectangle().fill(P.border).frame(width: 2) }
        case .error:
            Label { Text(step.text).lineLimit(3) } icon: { Image(systemName: "exclamationmark.triangle") }
                .font(.system(size: 12, design: mono ? .monospaced : .default))
                .foregroundStyle(P.caution)
        case .other:
            Text(step.text).font(.system(size: 12)).foregroundStyle(P.textSecondary)
        }
    }

    private var icon: String {
        switch step.tool {
        case "read": "doc.text"
        case "edit", "write": "pencil"
        case "bash": "terminal"
        case "grep", "find", "ls": "magnifyingglass"
        default: "wrench.and.screwdriver"
        }
    }
}

/// A new session in a space: what it works on, the brief it starts with, and the folder.
struct NewSessionSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    private var lead: LeadModel { .shared }
    @State var space: String
    @State private var ref = ""
    @State private var brief = ""
    @State private var folder = ""
    @State private var problem: String?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New session").font(.vTitle)
            Picker("Space", selection: $space) {
                ForEach(lead.spaces) { space in Text(space.name).tag(space.id) }
            }
            TextField("Works on: an issue key or a few words", text: $ref)
            TextField("The brief it starts with", text: $brief, axis: .vertical).lineLimit(3...8)
            HStack {
                TextField("Folder", text: $folder)
                Button("Choose…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.directoryURL = URL(fileURLWithPath: folder)
                    if panel.runModal() == .OK, let url = panel.url { folder = url.path }
                }
            }
            Text("It is named “\(SessionName.make(space: space, ref: ref.isEmpty ? "<key>" : ref))” and stays in \(lead.spaceName(space)). pi runs commands without asking, in that folder, and cannot push anywhere.")
                .font(.system(size: 12))
                .foregroundStyle(P.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let problem {
                Text(problem).font(.system(size: 12)).foregroundStyle(P.caution)
            }
            HStack {
                Spacer()
                Button("Cancel") { close() }.buttonStyle(PillButtonStyle()).keyboardShortcut(.cancelAction)
                Button("Start") {
                    busy = true
                    Task {
                        problem = await lead.start(space: space, ref: ref, brief: brief, cwd: folder, app: model)
                        busy = false
                        if problem == nil { close() }
                    }
                }
                .buttonStyle(PillButtonStyle(primary: true))
                .keyboardShortcut(.defaultAction)
                .disabled(busy || ref.trimmingCharacters(in: .whitespaces).isEmpty || brief.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(24)
        .frame(width: 480)
        .background(P.bg)
        .onAppear {
            folder = lead.likelyFolder
            if let prefill = lead.startingBrief {
                brief = prefill
                lead.startingBrief = nil
            }
        }
    }

    private func close() {
        lead.starting = nil
        dismiss()
    }
}
