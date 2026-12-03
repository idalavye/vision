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
        if let folder = Snapshotter.folder {
            NSApp.setActivationPolicy(.accessory)
            NSApp.windows.forEach { $0.orderOut(nil) }
            Task { await Snapshotter.run(to: folder) }
            return
        }
        SystemNotifications.listen()
        // Run from `swift run` there is no bundle, so ask to be a regular, foreground app.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        let model = AppModel.shared
        showNotch(Settings.flag("notch.enabled", default: true))
        UpdateCenter.shared.start()
        model.onNotchToggle = { [weak self] on in self?.showNotch(on) }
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
