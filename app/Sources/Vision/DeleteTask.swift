import AppKit
import SwiftUI
@preconcurrency import UserNotifications

// Deleting a task. It removes what Vision keeps about it and nothing anywhere else, it cannot be undone, and it is
// always asked about first.

/// The question asked before a task is deleted. A real `NSAlert`, so that Return deletes nothing.
@MainActor
enum DeleteConfirmation {
    static func alert(for task: VTask) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete \(task.key) “\(task.title)”?"
        alert.informativeText = "Its flow, bindings and asks are removed from Vision. Nothing is deleted in Jira, GitLab or Slack. This cannot be undone."
        let delete = alert.addButton(withTitle: "Delete")
        delete.hasDestructiveAction = true
        // The first button would be the default. There is none here; Escape cancels.
        delete.keyEquivalent = ""
        alert.addButton(withTitle: "Cancel")
        return alert
    }
}

/// The quiet "…" beside the task's state.
struct TaskMoreMenu: View {
    @Environment(AppModel.self) private var model
    let task: VTask

    var body: some View {
        Menu {
            CopyKeyButton(key: task.key)
            DeleteTaskButton(task: task)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(P.textSecondary)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More about this task")
        .accessibilityLabel("More")
    }
}

/// In the "…" menu and in a task row's context menu.
struct DeleteTaskButton: View {
    @Environment(AppModel.self) private var model
    let task: VTask

    var body: some View {
        Button("Delete task…", role: .destructive) { model.confirmDelete(task) }
    }
}

extension AppModel {
    func confirmDelete(_ task: VTask) {
        let alert = DeleteConfirmation.alert(for: task)
        let answered: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .alertFirstButtonReturn else { return }
            Task { await self.deleteTask(task.id) }
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            alert.beginSheetModal(for: window, completionHandler: answered)
        } else {
            answered(alert.runModal())
        }
    }

    /// Only the confirmation's Delete calls this.
    func deleteTask(_ id: String) async {
        guard let core else { return }
        struct Deleted: Decodable, Sendable { let id: String }
        // Marked first: the core says `tasks.changed` before it answers, and that refresh must not ask for the task.
        deletedTasks.insert(id)
        do {
            let _: Deleted = try await core.call("tasks.delete", ["id": .string(id)])
        } catch {
            deletedTasks.remove(id)
            problem = error.localizedDescription
            return
        }
        forget(id)
        await SystemNotifications.withdraw(task: id)
        await refresh()
    }

    /// Takes a deleted task off every screen without waiting for the core to be read again.
    private func forget(_ id: String) {
        switch route {
        case .task(id), .review(id, _):
            taskProblem = nil
            route = .home
        default: break
        }
        if current?.id == id { current = nil }
        dropDeletedTasks()
        forgetVisits()
        batch.drop(task: id)
        showDockBadge()
    }

    /// A read that set out before a delete may still carry the task. Ids are never reused, so it is simply left out.
    func dropDeletedTasks() {
        guard !deletedTasks.isEmpty else { return }
        tasks.removeAll { deletedTasks.contains($0.id) }
        stream.removeAll { deletedTasks.contains($0.taskId ?? "") }
        for index in sessions.indices where deletedTasks.contains(sessions[index].taskId ?? "") { sessions[index].taskId = nil }
    }
}

extension SystemNotifications {
    /// Takes back what macOS was told about a task. A summary across several tasks is no one task's, and stays.
    @MainActor static func withdraw(task: String) async {
        guard available else { return }
        await remove(thread: task)
    }

    private static func remove(thread: String) async {
        let center = UNUserNotificationCenter.current()
        let delivered = await center.deliveredNotifications().map(\.request)
        let pending = await center.pendingNotificationRequests()
        center.removePendingNotificationRequests(withIdentifiers: pending.filter { $0.content.threadIdentifier == thread }.map(\.identifier))
        center.removeDeliveredNotifications(withIdentifiers: delivered.filter { $0.content.threadIdentifier == thread }.map(\.identifier))
    }
}
