import AppKit
import ServiceManagement
import SwiftUI

// The pictures of the permission rows, and checks of their rules. macOS is never asked and System Settings never opens:
// every state is answered here.

extension Snapshotter {
    /// Stands in for macOS: what it says, what asking leads to, and what was asked of it.
    private final class FakeMac {
        var notifications: NotificationPermission
        var afterAsking = NotificationPermission.allowed
        var login: SMAppService.Status
        var seen = true
        var calls: [String] = []
        var opened: [SettingsPane] = []

        init(_ notifications: NotificationPermission = .notAsked, login: SMAppService.Status = .notRegistered) {
            self.notifications = notifications
            self.login = login
        }

        @MainActor func permissions(works: Bool = true, interval: Duration = .seconds(2)) -> Permissions {
            Permissions(works: works, service: PermissionService(
                notifications: { self.calls.append("read"); return self.notifications },
                askNotifications: { self.calls.append("ask"); self.notifications = self.afterAsking; return self.notifications },
                open: { self.opened.append($0) },
                onScreen: { self.seen }
            ), interval: interval)
        }

        @MainActor func loginItem(works: Bool = true) -> LoginItem {
            LoginItem(works: works, service: LoginService(
                status: { self.login },
                register: { self.calls.append("register"); self.login = .enabled },
                unregister: { self.login = .notRegistered }
            ))
        }
    }

    static func permissions(to folder: URL) async {
        await checkPermissionRules()
        // The repository's own icon: a snapshot run has no bundle to take one from.
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let icon = NSImage(contentsOf: repository.appendingPathComponent("Resources/AppIcon.icns"))
        let released = RunningApp(url: URL(fileURLWithPath: "/Applications/Vision.app"), identifier: "com.idalavye.vision")
        let development = RunningApp(url: URL(fileURLWithPath: "/Users/you/vision/app/.build/Vision.app"), identifier: "local.vision.app")
        let plain = RunningApp(url: URL(fileURLWithPath: "/Users/you/vision/app/.build/debug"), identifier: nil)

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let suffix = appearance == .aqua ? "light" : "dark"
            func file(_ name: String) -> URL { folder.appendingPathComponent("permissions-\(name)-\(suffix).png") }
            func framed(_ view: some View) -> some View { view.padding(24).frame(width: 648).background(P.bg).foregroundStyle(P.text) }

            let states: [(String, FakeMac, Bool)] = [
                ("none", FakeMac(), true), ("granted", FakeMac(.allowed, login: .enabled), true),
                ("denied", FakeMac(.denied, login: .enabled), true), ("approval", FakeMac(.allowed, login: .requiresApproval), true),
                ("unavailable", FakeMac(), false),
            ]
            for (name, mac, works) in states {
                let permissions = mac.permissions(works: works)
                await permissions.refresh()
                let step = PermissionsStep(permissions: permissions, login: mac.loginItem(works: works))
                await picture(framed(step.frame(height: 520)), appearance, file(name))
            }

            let settings = FakeMac(.denied).permissions()
            await settings.refresh()
            await picture(framed(PermissionsBlock(permissions: settings)), appearance, file("settings"))

            let rows = VStack(alignment: .leading, spacing: 24) {
                ForEach(Array([released, development, plain].enumerated()), id: \.offset) { _, app in
                    DragIntoList(pane: .privacy("Privacy_Accessibility"), app: app, icon: icon, open: { _ in })
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            await picture(framed(rows), appearance, file("drag"))
        }
    }

    private static func checkPermissionRules() async {
        func check(_ passed: Bool, _ what: String) { print("permissions: \(passed ? "ok" : "FAIL") \(what)") }

        let unused = FakeMac(.allowed)
        let quiet = unused.permissions(works: false)
        await quiet.refresh()
        await quiet.perform(.askNotifications, login: unused.loginItem(works: false))
        await quiet.perform(.openAtLogin, login: unused.loginItem(works: false))
        check(!Permissions.shared.works && unused.calls.isEmpty && quiet.rows(login: nil).first?.state == .unavailable,
            "a build with no bundle or a snapshot never asks macOS anything")

        let mac = FakeMac()
        let permissions = mac.permissions()
        let login = mac.loginItem()
        func row(_ id: String) -> PermissionRow? { permissions.rows(login: login).first { $0.id == id } }

        let before = row("notifications")?.state == nil
        await permissions.refresh()
        check(before && mac.calls == ["read"] && row("notifications")?.state == .notYet && row("notifications")?.action == .askNotifications,
            "reading never asks; not asked yet offers to ask")

        await permissions.perform(.askNotifications, login: login)
        check(row("notifications")?.state == .granted && row("notifications")?.action == nil && mac.opened.isEmpty, "allowing shows as granted")

        mac.notifications = .denied
        await permissions.refresh()
        let denied = row("notifications")?.state == .denied && row("notifications")?.action == .open(.notifications)
        await permissions.perform(.open(.notifications), login: login)
        let opened = mac.opened == [.notifications]
        mac.notifications = .allowed
        await permissions.refresh()
        check(denied && opened && row("notifications")?.state == .granted, "a no offers System Settings, and a grant made there shows")

        let off = row("login")?.action == .openAtLogin
        await permissions.perform(.openAtLogin, login: login)
        let on = row("login")?.state == .granted && row("login")?.action == nil
        mac.login = .requiresApproval
        login.refresh()
        check(off && on && row("login")?.state == .needsApproval && row("login")?.action == .open(.loginItems), "the login row follows the login item")

        let all = permissions.rows(login: login)
        let unread = all.filter { $0.state == .unreadable }
        check(all.map(\.id) == ["notifications", "login", "downloads", "network"] && permissions.rows(login: nil).map(\.id) == ["notifications", "downloads", "network"]
            && all.allSatisfy { !$0.purpose.isEmpty && !$0.without.isEmpty }
            && unread.map(\.action) == [.open(.filesAndFolders), .open(.localNetwork)],
            "each row says what it is for and what you lose; what cannot be read says so")

        check(SettingsPane.filesAndFolders.url?.absoluteString == "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders"
            && SettingsPane.localNetwork.url?.absoluteString == "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork",
            "each list has its own pane")

        // A pasteboard of its own, never yours.
        let bundle = URL(fileURLWithPath: "/Applications/Vision.app", isDirectory: true)
        let drag = AppDragView(url: bundle, icon: NSImage())
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.writeObjects([drag.writer])
        let carried = board.readObjects(forClasses: [NSURL.self]) as? [URL]
        check(board.types?.contains(.fileURL) == true && carried?.map(\.path) == [bundle.path] && !drag.mouseDownCanMoveWindow && drag.acceptsFirstMouse(for: nil),
            "the drag carries the app's own file URL and does not move the window")

        let running = RunningApp.running
        check(running.url == Bundle.main.bundleURL && !running.isBundle
            && RunningApp(url: bundle, identifier: "local.vision.app").isDevelopment && !RunningApp(url: bundle, identifier: "com.idalavye.vision").isDevelopment,
            "the running copy is what is dragged, and a development copy is told apart")

        let watched = FakeMac()
        let list = watched.permissions(interval: .milliseconds(40))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: AnyView(PermissionsList(permissions: list)))
        window.contentView = host
        func reads(after milliseconds: Int) async -> Int {
            try? await Task.sleep(for: .milliseconds(milliseconds))
            return watched.calls.count
        }
        let repeated = await reads(after: 500)
        watched.notifications = .allowed
        _ = await reads(after: 300)
        let landed = list.notifications == .allowed
        watched.seen = false
        let hidden = await reads(after: 100)
        let stillHidden = await reads(after: 300)
        watched.seen = true
        host.rootView = AnyView(EmptyView())
        let gone = await reads(after: 200)
        let stillGone = await reads(after: 300)
        check(repeated >= 3 && landed && hidden == stillHidden && gone == stillGone, "the rows re-read only while they are on screen")
    }
}
