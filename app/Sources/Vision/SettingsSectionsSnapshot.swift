import AppKit
import SwiftUI

// The pictures of Settings with its section list, and checks of the rule that marks a section.

extension Snapshotter {
    static func settingsSections(to folder: URL, model: AppModel) async {
        checkSettingsSpy()
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let suffix = appearance == .aqua ? "light" : "dark"
            let scroll = SettingsScroll()
            model.route = .setup
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1200, height: 760), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: appearance)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            let host = NSHostingView(rootView: RootView().environment(model).environment(\.settingsScroll, scroll))
            window.contentView = host
            window.setContentSize(CGSize(width: 1200, height: 760))
            func settle() async { try? await Task.sleep(for: .milliseconds(900)) }
            func picture(_ name: String) { write(host.superview ?? host, to: folder.appendingPathComponent("settings-sections-\(name)-\(suffix).png")) }
            func check(_ passed: Bool, _ what: String) { if appearance == .aqua { print("settings sections: \(passed ? "ok" : "FAIL") \(what)") } }
            /// The page: the longest scroll view there is. The list beside it is one too, and does not scroll here.
            func page() -> NSScrollView? {
                func all(_ view: NSView) -> [NSScrollView] { (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(all) }
                return all(host).max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
            }
            func drag(to y: CGFloat) async {
                guard let view = page() else { return }
                // A scroll made from code does not tell SwiftUI that a hand moved the page, so now and then it puts the
                // page back where the last click sent it. A real hand does not meet this; here the drag is made again.
                for _ in 0..<4 {
                    view.contentView.scroll(to: CGPoint(x: 0, y: y))
                    view.reflectScrolledClipView(view.contentView)
                    await settle()
                    if abs(scroll.place.offset - min(max(0, y), scroll.place.end)) <= 1 { return }
                }
            }
            func lands(on section: SettingsSection) -> Bool {
                abs(scroll.place.offset - SettingsSpy.landing(scroll.tops[section] ?? -1, in: scroll.place)) < 2
            }

            await settle()
            let tops = SettingsSection.allCases.compactMap { scroll.tops[$0] }
            check(tops.count == SettingsSection.allCases.count && zip(tops, tops.dropFirst()).allSatisfy(<), "the list is in the order of the blocks on the page")
            check(scroll.current == .ai && page()?.frame.width == 1200 - SettingsLayout.list, "a wide window shows the list, with the first section marked")
            picture("top")

            scroll.choose(.skills)
            await settle()
            check(lands(on: .skills) && scroll.current == .skills, "a click scrolls to the section and marks it")
            picture("middle")

            await drag(to: (scroll.tops[.mcp] ?? 0) - SettingsLayout.gap)
            check(scroll.current == .mcp, "scrolling by hand after a click marks what is at the top")

            // The page ends before Updates reaches the top.
            scroll.choose(.updates)
            await settle()
            check(lands(on: .updates) && scroll.current == .updates, "a section near the end stays marked after a click")

            await drag(to: scroll.place.end)
            scroll.choose(.general)
            await settle()
            await drag(to: scroll.place.end - 60)
            await drag(to: scroll.place.end)
            check(scroll.current == .general, "the end of the page marks the last section")
            picture("end")

            await drag(to: 0)
            check(scroll.current == .ai, "back at the top, the first section is marked")

            window.setContentSize(CGSize(width: 760, height: 760))
            await settle()
            check(page()?.frame.width == 760, "a narrow window hides the list")
            picture("narrow")
        }
        model.route = .home
    }

    private static func checkSettingsSpy() {
        func check(_ passed: Bool, _ what: String) { print("settings sections: \(passed ? "ok" : "FAIL") \(what)") }
        // Nine sections 200 apart, in a page that ends before the last two can reach the top.
        let tops = Dictionary(uniqueKeysWithValues: SettingsSection.allCases.enumerated().map { ($1, SettingsLayout.gap + CGFloat($0) * 200) })
        func place(_ offset: CGFloat) -> SettingsPlace { SettingsPlace(offset: offset, height: 500, length: 1828) }
        func at(_ offset: CGFloat) -> SettingsSection { SettingsSpy.section(tops, in: place(offset)) }

        check(at(0) == .ai && at(-30) == .ai && SettingsSpy.section(tops, in: SettingsPlace(offset: 0, height: 2000, length: 1828)) == .ai,
            "the top, a bounce above it and a page too short to scroll mark the first section")
        let reached = (tops[.tools] ?? 0) - SettingsSpy.line
        check(at(reached - 1) == .ai && at(reached) == .tools && at(reached + 150) == .tools, "between sections the one last passed is marked")
        check(at(place(0).end) == .general && at(place(0).end + 30) == .general && at(place(0).end - 40) != .general, "the end marks the last section")

        var spy = SettingsSpy()
        let target = spy.choose(.updates, tops: tops, in: place(0))
        spy.moved(tops, in: place(600))
        let onTheWay = spy.current(tops, in: place(600))
        spy.moved(tops, in: place(target))
        spy.stopped(in: place(target))
        let arrived = spy.current(tops, in: place(target))
        spy.moved(tops, in: place(target - 400))
        check(target == place(0).end && onTheWay == .updates && arrived == .updates && spy.current(tops, in: place(target - 400)) == at(target - 400),
            "a clicked section stays marked on the way and on arrival, until you scroll")

        var early = SettingsSpy()
        let end = early.choose(.updates, tops: tops, in: place(0))
        early.stopped(in: place(end - 8))
        early.moved(tops, in: place(end))
        check(early.current(tops, in: place(end)) == .updates, "a stop reported just before arrival keeps the mark")

        _ = spy.choose(.general, tops: tops, in: place(place(0).end))
        let still = spy.current(tops, in: place(place(0).end))
        _ = spy.choose(.updates, tops: tops, in: place(place(0).end))
        let other = spy.current(tops, in: place(place(0).end))
        spy.takenOver()
        check(still == .general && other == .updates && spy.current(tops, in: place(place(0).end)) == .general,
            "a click that moves nothing still marks, and your own scroll ends it")

        check(SettingsLayout.listFrom == 808, "the list shows from \(Int(SettingsLayout.listFrom)) points of width")
    }
}
