import AppKit
import SwiftUI
@preconcurrency import UserNotifications

// What is new on your tasks while you were not looking: the unread marks, the Dock badge and macOS notifications.
//
// One rule for notifications, so a poll does not turn into a burst: events are held until none has arrived for a few
// seconds, then each task with news gets one notification. News on more than three tasks at once becomes a single one.

/// What macOS says about Vision's notifications.
enum NotificationPermission: Sendable {
    case notAsked, allowed, denied
}

/// `UNUserNotificationCenter` crashes in a process with no bundle identifier, and a snapshot run must never post or ask,
/// so every use of it goes through `center`.
enum SystemNotifications {
    @MainActor static var available: Bool { Bundle.main.bundleIdentifier != nil && Snapshotter.folder == nil && !Settings.ephemeral }

    @MainActor private static var center: UNUserNotificationCenter? { available ? .current() : nil }

    private static let clicks = NotificationClicks()

    /// Call while the app launches, so the click that launched it is delivered too.
    @MainActor static func listen() { center?.delegate = clicks }

    @MainActor static func permission() async -> NotificationPermission? {
        guard available else { return nil }
        switch await status() {
        case .notDetermined: return .notAsked
        case .denied: return .denied
        default: return .allowed
        }
    }

    private static func status() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    /// Shows the system's prompt the first time only; afterwards macOS answers without asking.
    @MainActor static func ask() async -> NotificationPermission? {
        guard available else { return nil }
        if await permission() == .notAsked { await request() }
        return await permission()
    }

    private static func request() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
    }

    @MainActor static func post(_ notice: Notice) async {
        guard available else { return }
        await add(notice)
    }

    private static func add(_ notice: Notice) async {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.subtitle = notice.subtitle
        content.body = notice.body
        content.sound = .default
        content.threadIdentifier = notice.task ?? "vision.summary"
        var info: [String: Any] = [:]
        if let task = notice.task { info["task"] = task }
        if let event = notice.event { info["event"] = event }
        if let update = notice.update { info["update"] = update }
        content.userInfo = info
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    @MainActor static func openSystemSettings() {
        let id = Bundle.main.bundleIdentifier.map { "?id=\($0)" } ?? ""
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension\(id)") { NSWorkspace.shared.open(url) }
    }
}

private final class NotificationClicks: NSObject, UNUserNotificationCenterDelegate, Sendable {
    /// Vision in front but showing something else still gets the banner.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            let info = response.notification.request.content.userInfo
            let task = info["task"] as? String
            let event = info["event"] as? Int
            if info["update"] != nil {
                Task { @MainActor in UpdateCenter.shared.openFromNotification() }
            } else {
                Task { @MainActor in AppModel.shared.openFromNotification(task: task, event: event) }
            }
        }
        completionHandler()
    }
}

/// The main window, for code that is not a view. SwiftUI's `openWindow` is only handed to views, so one lends it.
@MainActor
enum MainWindow {
    static var reopen: (() -> Void)?

    private static var current: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true && ($0.isVisible || $0.isMiniaturized || NSApp.isHidden) }
    }

    static var onScreen: Bool { !NSApp.isHidden && current.map { !$0.isMiniaturized } ?? false }

    static func show() {
        // A hidden app's windows count as not visible; without this a second one would be opened.
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)
        guard let window = current else {
            reopen?()
            return
        }
        window.deminiaturize(nil)
        window.makeKeyAndOrderFront(nil)
    }
}

struct LendsWindowOpener: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    func body(content: Content) -> some View {
        content.onAppear { MainWindow.reopen = { openWindow(id: "main") } }
    }
}

/// One notification, ready to post.
struct Notice: Equatable, Sendable {
    /// Nil for the one summary across tasks.
    var task: String?
    /// The newest event it speaks of.
    var event: Int?
    var title: String
    var subtitle: String
    var body: String
    /// The version a notification about an update is for; clicking it opens that sheet.
    var update: String?

    /// More tasks than this with news at once become one notification.
    static let mostTasks = 3

    /// `keys` is what each task is called, by id; the id stands in for one that is missing.
    static func make(for events: [FlowEvent], titles: [String: String], keys: [String: String] = [:]) -> [Notice] {
        let byTask = Dictionary(grouping: events.filter { $0.taskId != nil }) { $0.taskId ?? "" }
        // In the order their latest news arrived.
        let tasks = byTask.keys.sorted { (byTask[$0]?.last?.id ?? 0) < (byTask[$1]?.last?.id ?? 0) }
        func name(_ task: String) -> String {
            let key = keys[task] ?? task
            return titles[task].map { "\(key) · \($0)" } ?? key
        }
        if tasks.count > mostTasks {
            let total = tasks.reduce(0) { $0 + (byTask[$1]?.count ?? 0) }
            return [Notice(title: "\(total) new on \(tasks.count) tasks", subtitle: sources(events), body: tasks.reversed().map(name).joined(separator: "\n"))]
        }
        return tasks.compactMap { task in
            guard let news = byTask[task], let latest = news.last else { return nil }
            let from = sources(news)
            return Notice(
                task: task, event: latest.id, title: name(task),
                subtitle: news.count == 1 ? from : "\(news.count) new · \(from)",
                body: "\(latest.who): \(Markdown.preview(latest.text))"
            )
        }
    }

    private static func sources(_ events: [FlowEvent]) -> String {
        var names: [String] = []
        for event in events {
            let name = switch event.source {
            case "gitlab": "GitLab"
            case "slack": "Slack"
            case "jira": "Jira"
            case "session": "Session"
            default: event.source.capitalized
            }
            if !names.contains(name) { names.append(name) }
        }
        return names.joined(separator: ", ")
    }
}

/// Holds events until they stop arriving, so one round of polling is told once.
@MainActor
final class NewsBatch {
    private var held: [FlowEvent] = []
    private var since = ContinuousClock.now
    private var timer: Task<Void, Never>?
    var deliver: (([FlowEvent]) -> Void)?

    private static let quiet = Duration.seconds(4)
    private static let longest = Duration.seconds(15)

    func hold(_ events: [FlowEvent]) {
        guard !events.isEmpty else { return }
        if held.isEmpty { since = .now }
        held += events
        timer?.cancel()
        let wait = max(.zero, min(Self.quiet, Self.longest - since.duration(to: .now)))
        timer = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled, let self else { return }
            let events = held
            held = []
            if !events.isEmpty { deliver?(events) }
        }
    }

    /// The engineer has seen this task; what is held for it is no longer news.
    func drop(task: String) { held.removeAll { $0.taskId == task } }
}

// MARK: - What the app does with news

extension AppModel {
    /// Tasks with something unread: the Dock badge and the folded rail count these.
    var unreadTasks: Int { tasks.filter { $0.unreadCount > 0 }.count }

    /// The task's flow is on screen in front of the engineer.
    func isLooking(at task: String) -> Bool {
        guard onboarded, case .task(let id) = route, id == task else { return false }
        return NSApp.isActive && MainWindow.onScreen
    }

    /// Called once the core is up and before anything can write into it: what is already there is not announced.
    func startNotifications() async {
        notificationsOn = Settings.flag("notify.enabled", default: true)
        notifyOnlyNeeded = Settings.flag("notify.onlyNeeded")
        batch.deliver = { [weak self] events in Task { await self?.announce(events) } }
        let newest: [FlowEvent]? = try? await core?.call("events.recent", ["limit": 1])
        announcedThrough = newest.map { $0.first?.id ?? 0 }
        for name in [NSWindow.didBecomeKeyNotification, NSApplication.didBecomeActiveNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in
                    await AppModel.shared.markSeenIfLooking()
                    await AppModel.shared.checkNotificationPermission()
                }
            }
        }
        await checkNotificationPermission()
    }

    /// After each refresh: the open task is read, the Dock badge follows, and what arrived is held for a notification.
    func noticeNews() async {
        await markSeenIfLooking()
        showDockBadge()
        guard let core, let after = announcedThrough else { return }
        guard let news: [FlowEvent] = try? await core.call("events.unread", ["after": .int(after)]) else { return }
        // Refreshes overlap; whichever answers first claims the events.
        let fresh = news.filter { $0.id > (announcedThrough ?? 0) }
        announcedThrough = fresh.last?.id ?? announcedThrough
        guard notificationsOn, onboarded else { return }
        batch.hold(fresh.filter { event in
            (!notifyOnlyNeeded || event.wakes == true) && !isLooking(at: event.taskId ?? "")
        })
    }

    func showDockBadge() {
        if Snapshotter.folder == nil { NSApp.dockTile.badgeLabel = unreadTasks > 0 ? "\(unreadTasks)" : nil }
    }

    /// Marks the open task read, up to the last event its flow shows.
    func markSeenIfLooking() async {
        guard let core, case .task(let id) = route, isLooking(at: id) else { return }
        batch.drop(task: id)
        guard let flow = current?.id == id ? current?.flow : nil, let last = flow.last,
              (tasks.first { $0.id == id }?.unreadCount ?? 0) > 0 else { return }
        let _: VTask? = try? await core.call("tasks.markSeen", ["id": .string(id), "upTo": .int(last.id)])
    }

    private func announce(_ events: [FlowEvent]) async {
        guard notificationsOn else { return }
        // Read since it arrived, here or on screen right now.
        let news = events.filter { event in
            let task = event.taskId ?? ""
            return !isLooking(at: task) && (tasks.first { $0.id == task }?.unreadCount ?? 0) > 0
        }
        guard !news.isEmpty else { return }
        notificationPermission = await SystemNotifications.ask() ?? notificationPermission
        guard notificationPermission == .allowed else { return }
        let titles = Dictionary(tasks.map { ($0.id, $0.title) }) { first, _ in first }
        // One may have been deleted while macOS was being asked.
        let kept = news.filter { !deletedTasks.contains($0.taskId ?? "") }
        let keys = Dictionary(tasks.map { ($0.id, $0.key) }) { first, _ in first }
        for notice in Notice.make(for: kept, titles: titles, keys: keys) { await SystemNotifications.post(notice) }
    }

    func checkNotificationPermission() async {
        notificationPermission = await SystemNotifications.permission() ?? notificationPermission
    }

    func openFromNotification(task: String?, event: Int?) {
        MainWindow.show()
        guard onboarded else { return }
        guard let task else {
            route = .tasks
            return
        }
        // AFTER THE MERGE: `event` is the id of the newest event the notification spoke of; hand it to the task screen
        // here so it opens scrolled to it.
        Task { await open(task) }
    }
}

// MARK: - Marks

/// How many are unread, as a small filled capsule that sits on the corner of something without taking room.
struct UnreadBadge: View {
    let count: Int
    var body: some View {
        Text(count > 9 ? "9+" : "\(count)")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(P.onPrimary)
            .padding(.horizontal, 3)
            .frame(minWidth: 14, minHeight: 14)
            .background(P.primary, in: Capsule())
            .overlay(Capsule().strokeBorder(P.bg, lineWidth: 1.5).padding(-1.5))
            .fixedSize()
    }
}

/// The dot on a single unread event.
struct UnreadDot: View {
    var body: some View {
        Circle()
            .fill(P.primary)
            .frame(width: 8, height: 8)
            .overlay(Circle().strokeBorder(P.bg, lineWidth: 1.5).padding(-1.5))
            .accessibilityLabel("Unread")
    }
}

// MARK: - Settings

/// The notification rows of Settings → Interruptions.
struct NotificationRows: View {
    @Environment(AppModel.self) private var model

    private var hint: String {
        // A snapshot run has no bundle either, but it pictures the app people install.
        SystemNotifications.available || Snapshotter.folder != nil
            ? "When something new arrives on a task you are not looking at."
            : "This development build is not an app bundle, so macOS cannot show them."
    }

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            SwitchRow(title: "Notifications", hint: hint, isOn: $model.notificationsOn)
            if model.notificationsOn {
                HStack(spacing: 12) {
                    Text("Notify me about").font(.vMeta).foregroundStyle(P.textSecondary)
                    Spacer()
                    Picker("Notify me about", selection: $model.notifyOnlyNeeded) {
                        Text("Everything from outside").tag(false)
                        Text("Only what needs me").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                .padding(.bottom, 8)
                if model.notificationPermission == .denied {
                    HStack(spacing: 12) {
                        Text("macOS is blocking Vision's notifications.").font(.vMeta).foregroundStyle(P.caution)
                        Spacer()
                        Button("Open System Settings") { SystemNotifications.openSystemSettings() }.buttonStyle(QuietButtonStyle())
                    }
                    .padding(.bottom, 8)
                }
            }
        }
        .task { await model.checkNotificationPermission() }
    }
}
