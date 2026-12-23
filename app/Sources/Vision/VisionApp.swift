import AppKit
import SwiftUI

@main
struct VisionApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    init() {
        UpdateCommand.runIfAsked()
        Snapshotter.isolate()
    }

    var body: some Scene {
        WindowGroup("Vision", id: "main") {
            RootView()
                .environment(AppModel.shared)
                .modifier(LendsWindowOpener())
                .frame(minWidth: 760, minHeight: 560)
                .task { await AppModel.shared.start() }
        }
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.enabled)
        .defaultSize(width: 1200, height: 760)
        // A run that only writes pictures never shows the window, not even for the moment before it could be hidden.
        .defaultLaunchBehavior(Snapshotter.writesPictures ? .suppressed : .automatic)
        .commands { NewTaskCommands() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var notch: NotchPanel?

    /// Before any window shows, so none is drawn in the wrong appearance first.
    func applicationWillFinishLaunching(_ notification: Notification) {
        Appearance.saved.apply()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let folder = Snapshotter.iconFolder {
            Snapshotter.writeIcon(to: folder)
            NSApp.terminate(nil)
            return
        }
        if let folder = Snapshotter.installerArtFolder {
            Snapshotter.writeInstallerArt(to: folder)
            NSApp.terminate(nil)
            return
        }
        if let folder = Snapshotter.leadFolder {
            NSApp.setActivationPolicy(.accessory)
            NSApp.windows.forEach { $0.orderOut(nil) }
            Task { await LeadSnapshot.run(to: folder) }
            return
        }
        if let folder = Snapshotter.folder {
            NSApp.setActivationPolicy(.accessory)
            NSApp.windows.forEach { $0.orderOut(nil) }
            Task { await Snapshotter.run(to: folder) }
            return
        }
        // Only readable now. Opened at login, Vision starts hidden: the notch is there and no window comes forward.
        let atLogin = LoginItem.openedAtLogin(NSAppleEventManager.shared().currentAppleEvent)
        SystemNotifications.listen()
        Clock.shared.start()
        // Run from `swift run` there is no bundle, so ask to be a regular, foreground app.
        NSApp.setActivationPolicy(.regular)
        if !atLogin { NSApp.activate(ignoringOtherApps: true) }
        let model = AppModel.shared
        showNotch(Settings.flag("notch.enabled", default: true))
        UpdateCenter.shared.start()
        model.onNotchToggle = { [weak self] on in self?.showNotch(on) }
        if atLogin {
            notch?.canHide = false
            // Hidden, not closed: the window's view still loads, and that is what starts the core.
            NSApp.hide(nil)
        }
    }

    /// From here on, hiding Vision takes the notch with it, as it always has.
    func applicationDidUnhide(_ notification: Notification) {
        notch?.canHide = true
    }

    private func showNotch(_ on: Bool) {
        if on {
            notch = notch ?? NotchPanel(model: AppModel.shared)
            notch?.orderFrontRegardless()
        } else {
            notch?.orderOut(nil)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { true }
}
