import AppKit
import ServiceManagement
import SwiftUI

// The pictures of "Open Vision at login", and checks of its rules. macOS is never asked: every state is answered here.

extension Snapshotter {
    /// Stands in for macOS: what it says, what registering leads to, and whether it refuses.
    private final class FakeLogin {
        var status: SMAppService.Status
        var afterRegister = SMAppService.Status.enabled
        var refuses = false
        var calls: [String] = []

        init(_ status: SMAppService.Status) { self.status = status }

        @MainActor func item(works: Bool = true) -> LoginItem {
            func ask(_ call: String, _ result: SMAppService.Status) throws {
                calls.append(call)
                if refuses { throw CocoaError(.featureUnsupported) }
                status = result
            }
            return LoginItem(works: works, service: LoginService(
                status: { self.calls.append("status"); return self.status },
                register: { try ask("register", self.afterRegister) },
                unregister: { try ask("unregister", .notRegistered) }
            ))
        }
    }

    static func loginItem(to folder: URL) async {
        checkLoginRules()
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let suffix = appearance == .aqua ? "light" : "dark"
            let refused = FakeLogin(.notRegistered)
            refused.refuses = true
            let failed = refused.item()
            failed.set(true)
            let states: [(String, LoginItem)] = [
                ("off", FakeLogin(.notRegistered).item()), ("on", FakeLogin(.enabled).item()),
                ("approval", FakeLogin(.requiresApproval).item()), ("failed", failed),
                ("unavailable", FakeLogin(.notRegistered).item(works: false)),
            ]
            for (name, item) in states {
                let rows = SettingsBlock(title: "General") { LoginItemRow(item: item) }
                    .padding(24).frame(width: 648).background(P.bg).foregroundStyle(P.text)
                await picture(rows, appearance, folder.appendingPathComponent("login-\(name)-\(suffix).png"))
            }
        }
    }

    private static func checkLoginRules() {
        func check(_ passed: Bool, _ what: String) { print("login: \(passed ? "ok" : "FAIL") \(what)") }

        let unused = FakeLogin(.enabled)
        let development = unused.item(works: false)
        development.set(true)
        development.set(false)
        development.refresh()
        check(!LoginItem.shared.works && !development.isOn && unused.calls.isEmpty, "a development build or a snapshot never asks macOS anything")

        let mac = FakeLogin(.notFound)
        let item = mac.item()
        item.set(true)
        let on = item.isOn && item.problem == nil
        item.set(false)
        check(on && !item.isOn && item.problem == nil && mac.calls.filter { $0 != "status" } == ["register", "unregister"], "on registers and off unregisters")

        mac.status = .enabled
        item.refresh()
        let seen = item.isOn
        mac.status = .requiresApproval
        item.refresh()
        check(seen && !item.isOn && item.needsApproval, "a change made in System Settings shows, and waiting for approval is off")

        mac.status = .notRegistered
        mac.refuses = true
        item.refresh()
        item.set(true)
        let added = !item.isOn && item.problem == "Vision could not be added to your login items."
        item.refresh()
        let kept = item.problem != nil
        mac.status = .enabled
        item.refresh()
        let cleared = item.problem == nil
        item.set(false)
        check(added && kept && cleared && item.isOn && item.problem == "Vision could not be removed from your login items.",
            "a refusal says one sentence and the switch shows what is true")

        mac.status = .notFound
        item.set(true)
        let missing = item.problem == "macOS could not find Vision. Move it to Applications and try again."
        mac.status = .requiresApproval
        item.set(true)
        check(missing && item.needsApproval && item.problem == nil, "not found says what to do; waiting for approval is not called a failure")

        func opening(_ mark: OSType?) -> NSAppleEventDescriptor {
            let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenApplication), targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
            if let mark { event.setParam(NSAppleEventDescriptor(enumCode: mark), forKeyword: AEKeyword(keyAEPropData)) }
            return event
        }
        check(LoginItem.openedAtLogin(opening(OSType(keyAELaunchedAsLogInItem))) && !LoginItem.openedAtLogin(opening(nil)) && !LoginItem.openedAtLogin(nil),
            "only the event macOS sends at login counts as opening at login")
    }
}
