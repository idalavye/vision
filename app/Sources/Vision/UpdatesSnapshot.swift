import AppKit
import SwiftUI

// The pictures of updating, and checks of its rules that need no server. Nothing here asks GitHub: a snapshot run never
// does, and the release shown is made up.

extension Snapshotter {
    static func updates(to folder: URL, model: AppModel) async {
        let center = UpdateCenter.shared
        let release = Release(
            version: "0.2.0",
            notes: "- Jira: see the status and comments of the issues your tasks bind.\n- Unread marks on tasks and a count on the Dock icon.\n- Start a task with Command-N.",
            dmgName: "Vision-0.2.0-arm64.dmg",
            dmg: URL(string: "https://github.com/idalavye/vision/releases/download/v0.2.0/Vision-0.2.0-arm64.dmg")!,
            sums: URL(string: "https://github.com/idalavye/vision/releases/download/v0.2.0/SHA256SUMS.txt")!,
            zip: URL(string: "https://github.com/idalavye/vision/releases/download/v0.2.0/Vision-0.2.0-arm64.zip")!
        )
        checkUpdateRules(center, release)
        await checkInstalling(center, model)

        center.current = "0.1.2"
        let news = Changelog.bundled()
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let suffix = appearance == .aqua ? "light" : "dark"

            // The Settings section, up to date and with something found.
            for (name, found) in [("current", Release?.none), ("available", release)] {
                center.available = found
                center.lastChecked = .now.addingTimeInterval(-7200)
                center.result = found == nil ? "Vision is up to date." : "Vision 0.2.0 is available."
                let rows = SettingsBlock(title: "Updates") { UpdateRows() }
                    .padding(24).frame(width: 648).background(P.bg).foregroundStyle(P.text).environment(center)
                await picture(rows, appearance, folder.appendingPathComponent("updates-settings-\(name)-\(suffix).png"))
            }

            // The mark in the title bar, on a wide window and on the narrowest one with a task's long title.
            center.available = release
            let task = model.tasks.first { $0.state == .waiting }?.id
            for (name, width) in [("marker", 1200.0), ("marker-narrow", 760)] {
                if width < 1000, let task { await model.open(task) } else { model.route = .home }
                let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: 760), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: appearance)
                window.titlebarAppearsTransparent = true
                window.titleVisibility = .hidden
                let host = NSHostingView(rootView: RootView().environment(model))
                window.contentView = host
                window.setContentSize(CGSize(width: width, height: 760))
                try? await Task.sleep(for: .milliseconds(600))
                write(host.superview ?? host, to: folder.appendingPathComponent("update-\(name)-\(suffix).png"))
            }
            model.route = .home

            // A sheet is a window of its own, so each is drawn alone. First "Install and relaunch" on its way.
            center.obstacle = nil
            center.download = .idle
            let installing: [(String, UpdateCenter.Install)] = [
                ("sheet", .idle), ("install-downloading", .downloading(0.42)), ("install-checking", .checking), ("install-ready", .ready),
                ("install-asks", .asks(["The assistant is still answering.", "You have typed something that is not sent or saved. It would be lost."])),
                ("install-failed", .failed(UpdateFailure.otherDeveloper.sentence)),
            ]
            for (name, state) in installing {
                center.install = state
                await picture(UpdateSheet().environment(center), appearance, folder.appendingPathComponent("update-\(name)-\(suffix).png"))
            }
            center.install = .idle

            // Then the disk image: where Vision cannot replace itself, and what asking for it looks like.
            center.obstacle = Installer.obstacle(for: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"))
            await picture(UpdateSheet().environment(center), appearance, folder.appendingPathComponent("update-cannot-install-\(suffix).png"))
            center.obstacle = nil
            let states: [(String, UpdateCenter.Download)] = [
                ("downloading", .running(0.42)), ("downloaded", .done(folder.appendingPathComponent(release.dmgName))),
                ("mismatch", .failed(UpdateFailure.mismatch.sentence)),
            ]
            for (name, state) in states {
                center.download = state
                await picture(UpdateSheet().environment(center), appearance, folder.appendingPathComponent("update-\(name)-\(suffix).png"))
            }
            center.download = .idle

            let one = Changelog.between(news, after: SemVer("0.1.1"), through: SemVer("0.1.2")!)
            await picture(WhatsNewSheet(title: "What's new in 0.1.2", sections: one) {}, appearance, folder.appendingPathComponent("whats-new-\(suffix).png"))
            let several = Changelog.between(news, after: SemVer("0.0.9"), through: SemVer("0.1.2")!)
            await picture(WhatsNewSheet(title: "What's new in 0.1.2", sections: several) {}, appearance, folder.appendingPathComponent("whats-new-several-\(suffix).png"))
        }
        center.available = nil
        center.result = nil
        center.lastChecked = nil
    }

    static func picture(_ view: some View, _ appearance: NSAppearance.Name, _ file: URL) async {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 440, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        let host = NSHostingView(rootView: view)
        window.contentView = host
        try? await Task.sleep(for: .milliseconds(400))
        window.setContentSize(host.fittingSize)
        try? await Task.sleep(for: .milliseconds(300))
        write(host, to: file)
    }

    private static func checkUpdateRules(_ center: UpdateCenter, _ release: Release) {
        func check(_ passed: Bool, _ what: String) { print("updates: \(passed ? "ok" : "FAIL") \(what)") }

        check(!center.checks && UpdateCenter.checks(bundle: "com.idalavye.vision", snapshot: false)
            && !UpdateCenter.checks(bundle: "com.idalavye.vision", snapshot: true)
            && !UpdateCenter.checks(bundle: "local.vision.app", snapshot: false) && !UpdateCenter.checks(bundle: nil, snapshot: false),
            "only a released build checks, never a development build or a snapshot")

        let now = Date.now
        func due(_ ago: TimeInterval) -> Bool { UpdateCenter.due(now: now, last: now.addingTimeInterval(-ago)) }
        check(UpdateCenter.due(now: now, last: nil) && !due(60) && !due(23 * 3600) && due(25 * 3600) && due(-3600),
            "a check is due once a day, whether the last one worked or not")

        check(UpdateCenter.announces("0.2.0", notified: nil, notificationsOn: true) && !UpdateCenter.announces("0.2.0", notified: "0.2.0", notificationsOn: true)
            && UpdateCenter.announces("0.2.1", notified: "0.2.0", notificationsOn: true) && !UpdateCenter.announces("0.2.0", notified: nil, notificationsOn: false),
            "one notification for each new version, and none with notifications off")

        center.available = release
        let marked = center.offered != nil
        center.skipped = release.version
        let hidden = center.offered == nil
        center.available?.version = "0.2.1"
        check(marked && hidden && center.offered?.version == "0.2.1", "a skipped version loses its mark; the next one has it again")
        center.skipped = nil
        center.available = nil

        let changelog = Changelog.parse("""
        ## Unreleased
        - not yet
        ## 0.1.10 - 2026-12-03
        - ten
        ## 0.1.9 - 2026-12-02
        - nine
        ## 0.1.2 - 2026-12-01
        - two
        """)
        func news(_ running: String, _ seen: String?, first: Bool = false) -> [String]? {
            guard case .whatsNew(_, let sections) = UpdateCenter.whatsNew(running: SemVer(running)!, seen: seen.flatMap(SemVer.init), firstLaunch: first, changelog: changelog) else { return nil }
            return sections.map(\.version)
        }
        check(news("0.1.10", "0.1.2") == ["0.1.10", "0.1.9"], "What's new holds every version since the last one seen")
        check(news("0.1.10", nil, first: true) == nil && news("0.1.10", "0.1.10") == nil && news("0.1.9", "0.1.10") == nil,
            "nothing on a first launch, a second one or an older version")
        check(news("0.1.10", nil) == ["0.1.10"], "set up before versions were remembered: this version's lines only")

        let bundled = Changelog.bundled()
        check(bundled.first?.version == "Unreleased" && bundled.contains { $0.version == "0.1.0" && !$0.lines.isEmpty }, "the changelog is found and read")
    }
}
