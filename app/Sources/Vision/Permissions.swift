import AppKit
import Observation
import ServiceManagement
import SwiftUI

// What macOS has to allow, for first-run setup and Settings. docs/permissions.md says why each row is here.

/// A place in System Settings.
enum SettingsPane: Equatable {
    case notifications, loginItems
    /// A list in Privacy & Security, by macOS's own name for it.
    case privacy(String)

    static let filesAndFolders = SettingsPane.privacy("Privacy_FilesAndFolders")
    static let localNetwork = SettingsPane.privacy("Privacy_LocalNetwork")

    /// Nil for the two that have their own call.
    var url: URL? {
        guard case .privacy(let list) = self else { return nil }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(list)")
    }

    @MainActor func open() {
        switch self {
        case .notifications: SystemNotifications.openSystemSettings()
        case .loginItems: SMAppService.openSystemSettingsLoginItems()
        case .privacy: if let url { NSWorkspace.shared.open(url) }
        }
    }
}

/// What is asked of macOS, so a snapshot run can answer it itself.
struct PermissionService {
    var notifications: @MainActor () async -> NotificationPermission?
    var askNotifications: @MainActor () async -> NotificationPermission?
    var open: @MainActor (SettingsPane) -> Void
    /// Whether anyone can see the rows; nothing is re-read behind a closed or hidden window.
    var onScreen: @MainActor () -> Bool

    static var system: PermissionService {
        // The Interruptions rows show the same answer, so it is handed on to them.
        @MainActor func shared(_ answer: NotificationPermission?) -> NotificationPermission? {
            if let answer { AppModel.shared.notificationPermission = answer }
            return answer
        }
        return PermissionService(
            notifications: { shared(await SystemNotifications.permission()) },
            askNotifications: { shared(await SystemNotifications.ask()) },
            open: { $0.open() },
            onScreen: { MainWindow.onScreen }
        )
    }
}

enum PermissionState: Equatable {
    case granted, notYet, denied, needsApproval
    /// macOS cannot be asked about it without asking you for it.
    case unreadable
    case unavailable

    var title: String {
        switch self {
        case .granted: "Granted"
        case .notYet: "Not yet"
        case .denied: "Denied"
        case .needsApproval: "Needs approval"
        case .unreadable: "Asked when needed"
        case .unavailable: "Not in this build"
        }
    }
}

enum PermissionAction: Equatable {
    case askNotifications, openAtLogin
    case open(SettingsPane)

    var title: String {
        switch self {
        case .askNotifications: "Allow"
        case .openAtLogin: "Turn on"
        case .open(.loginItems): "Open Login Items"
        case .open: "Open System Settings"
        }
    }
}

struct PermissionRow: Identifiable, Equatable {
    let id: String
    let name: String
    let purpose: String
    /// What you lose without it, or what to do about a no.
    let without: String
    /// Nil until macOS has answered.
    let state: PermissionState?
    var action: PermissionAction?
}

@MainActor
@Observable
final class Permissions {
    static let shared = Permissions(works: SystemNotifications.available, service: .system)

    /// False in a build with no bundle and in a snapshot run: notifications are never asked about.
    let works: Bool
    private(set) var notifications: NotificationPermission?

    @ObservationIgnored let service: PermissionService
    @ObservationIgnored let interval: Duration

    init(works: Bool, service: PermissionService, interval: Duration = .seconds(2)) {
        self.works = works
        self.service = service
        self.interval = interval
    }

    /// Only reads. macOS shows nothing.
    func refresh() async {
        guard works else { return }
        notifications = await service.notifications() ?? notifications
    }

    func perform(_ action: PermissionAction, login: LoginItem?) async {
        switch action {
        case .askNotifications:
            guard works else { return }
            notifications = await service.askNotifications() ?? notifications
        case .openAtLogin: login?.set(true)
        case .open(let pane): service.open(pane)
        }
    }

    /// `login` is nil where its switch is already on screen.
    func rows(login: LoginItem?) -> [PermissionRow] {
        var rows = [notificationRow]
        if let login { rows.append(loginRow(login)) }
        rows.append(PermissionRow(
            id: "downloads", name: "Downloads folder",
            purpose: "Saves an update's disk image when you press Download.",
            without: "Without it, an update cannot be saved. macOS asks the first time.",
            state: .unreadable, action: .open(.filesAndFolders)
        ))
        rows.append(PermissionRow(
            id: "network", name: "Local network",
            purpose: "Reaches a GitLab, Jira or AI service on your own network.",
            without: "Without it, those addresses fail. Internet services are not affected.",
            state: .unreadable, action: .open(.localNetwork)
        ))
        return rows
    }

    private var notificationRow: PermissionRow {
        var state: PermissionState? = switch notifications {
        case .allowed: .granted
        case .denied: .denied
        case .notAsked: .notYet
        case nil: nil
        }
        if !works { state = .unavailable }
        let action: PermissionAction? = switch state {
        case .notYet: .askNotifications
        case .denied: .open(.notifications)
        default: nil
        }
        return PermissionRow(
            id: "notifications", name: "Notifications",
            purpose: "Tells you when something new arrives on a task.",
            without: state == .denied
                ? "macOS is blocking them. Switch them on in System Settings."
                : "Without it, news shows only inside Vision and in the notch.",
            state: state, action: action
        )
    }

    private func loginRow(_ login: LoginItem) -> PermissionRow {
        let state: PermissionState = !login.works ? .unavailable : login.isOn ? .granted : login.needsApproval ? .needsApproval : .notYet
        let action: PermissionAction? = switch state {
        case .notYet: .openAtLogin
        case .needsApproval: .open(.loginItems)
        default: nil
        }
        return PermissionRow(
            id: "login", name: "Open at login",
            purpose: "Starts Vision when you log in, so it watches from the start.",
            without: login.problem ?? "Without it, nothing is watched until you open Vision.",
            state: state, action: action
        )
    }
}

// MARK: - Rows

private struct PermissionRowView: View {
    let row: PermissionRow
    let perform: (PermissionAction) -> Void

    private var wrong: Bool { row.state == .denied || row.state == .needsApproval }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(row.name).font(.system(size: 13, weight: .semibold))
                    if let state = row.state { Tag(text: state.title, active: state == .granted) }
                }
                Text(row.purpose).font(.vMeta)
                Text(row.without).font(.vMeta).foregroundStyle(wrong ? P.caution : P.textSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            if let action = row.action {
                Button(action.title) { perform(action) }
                    .buttonStyle(ActionButtonStyle())
                    .fixedSize()
                    .accessibilityLabel("\(action.title): \(row.name)")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

struct PermissionsList: View {
    var permissions = Permissions.shared
    var login: LoginItem?

    private func refresh() async {
        login?.refresh()
        await permissions.refresh()
    }

    var body: some View {
        Rows(items: permissions.rows(login: login)) { row in
            PermissionRowView(row: row) { action in Task { await permissions.perform(action, login: login) } }
        }
        .background(P.bg, in: RoundedRectangle(cornerRadius: P.Radius.base))
        .overlay(RoundedRectangle(cornerRadius: P.Radius.base).strokeBorder(P.border))
        // A grant made in System Settings beside this window shows without Vision becoming active. Cancelled when the
        // rows go away.
        .task {
            await refresh()
            while !Task.isCancelled {
                try? await Task.sleep(for: permissions.interval)
                if !Task.isCancelled, permissions.service.onScreen() { await refresh() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await refresh() } }
        .onDisappear { login?.forget() }
    }
}

/// The step in first-run setup.
struct PermissionsStep: View {
    var permissions = Permissions.shared
    var login = LoginItem.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Permissions").font(.vHeading)
                    Text("What macOS has to allow. Every one is optional, and all of it can be done later.")
                        .font(.vMeta).foregroundStyle(P.textSecondary)
                }
                .rise()
                PermissionsList(permissions: permissions, login: login).rise(1)
            }
            .padding(.top, 32)
            .padding(.horizontal, 1)
        }
        .scrollIndicators(.never)
    }
}

/// The section in Settings. The login switch is under General there, so it has no row here.
struct PermissionsBlock: View {
    var permissions = Permissions.shared

    var body: some View {
        SettingsBlock(title: SettingsSection.permissions.title, hint: SettingsSection.permissions.hint) {
            PermissionsList(permissions: permissions)
        }
    }
}

// MARK: - Dragging Vision into a list

/// The copy of Vision that is running: a grant must go to this one.
struct RunningApp: Equatable {
    var url: URL
    var identifier: String?

    static var running: RunningApp { RunningApp(url: Bundle.main.bundleURL, identifier: Bundle.main.bundleIdentifier) }

    /// Run with `swift run` there is no app to drag.
    var isBundle: Bool { url.pathExtension == "app" }
    var isDevelopment: Bool { identifier == "local.vision.app" }
    var icon: NSImage { NSWorkspace.shared.icon(forFile: url.path) }
}

/// For a permission that is granted by adding the app to a list in System Settings: opens the pane and offers the app's
/// icon to drag into it. Nothing Vision does needs one today; see docs/permissions.md.
struct DragIntoList: View {
    let pane: SettingsPane
    var app = RunningApp.running
    var icon: NSImage?
    var open: @MainActor (SettingsPane) -> Void = { $0.open() }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Button("Open System Settings") { open(pane) }.buttonStyle(ActionButtonStyle())
                if app.isBundle {
                    tile
                    Text("Drag this into the list.").font(.vMeta)
                } else {
                    Text("This build is not an app, so there is nothing to drag.").font(.vMeta).foregroundStyle(P.textSecondary)
                }
            }
            if app.isBundle && app.isDevelopment {
                Text("A grant made here belongs to the development copy.").font(.vMeta).foregroundStyle(P.textSecondary)
            }
        }
    }

    private var tile: some View {
        let image = icon ?? app.icon
        return HStack(spacing: 6) {
            Image(nsImage: image).resizable().frame(width: 28, height: 28)
            Text("Vision").font(.system(size: 12, weight: .semibold))
        }
        .padding(.leading, 6)
        .padding(.trailing, 10)
        .padding(.vertical, 4)
        .background(P.bgSecondary, in: RoundedRectangle(cornerRadius: P.Radius.md))
        .overlay(RoundedRectangle(cornerRadius: P.Radius.md).strokeBorder(P.primary.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        .overlay(AppDragSource(url: app.url, icon: image))
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Vision. Drag it into the list in System Settings.")
        .help("Drag into the list in System Settings")
    }
}

/// AppKit, because SwiftUI's drag of a bundle may hand over a copy of it. This puts the bundle's own file URL on the
/// pasteboard, as a drag from Finder does.
private struct AppDragSource: NSViewRepresentable {
    let url: URL
    let icon: NSImage

    func makeNSView(context: Context) -> AppDragView { AppDragView(url: url, icon: icon) }

    func updateNSView(_ view: AppDragView, context: Context) {
        view.url = url
        view.icon = icon
    }
}

final class AppDragView: NSView, NSDraggingSource {
    var url: URL
    var icon: NSImage
    private var pressed: NSPoint?

    init(url: URL, icon: NSImage) {
        self.url = url
        self.icon = icon
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    var writer: NSPasteboardWriting { url as NSURL }

    /// The main window can be dragged by its background; this is not background.
    override var mouseDownCanMoveWindow: Bool { false }
    /// System Settings is in front when you reach for the icon.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

    override func mouseDown(with event: NSEvent) { pressed = event.locationInWindow }
    override func mouseUp(with event: NSEvent) { pressed = nil }

    override func mouseDragged(with event: NSEvent) {
        guard let from = pressed, hypot(event.locationInWindow.x - from.x, event.locationInWindow.y - from.y) > 3 else { return }
        pressed = nil
        let point = convert(event.locationInWindow, from: nil)
        let item = NSDraggingItem(pasteboardWriter: writer)
        item.setDraggingFrame(NSRect(x: point.x - 16, y: point.y - 16, width: 32, height: 32), contents: icon)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    /// Copy only, so a drop on a folder can never move the running app. Nothing inside Vision takes it.
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }
}
