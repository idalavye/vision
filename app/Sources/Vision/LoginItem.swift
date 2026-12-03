import AppKit
import Observation
import ServiceManagement
import SwiftUI

// "Open Vision at login". macOS owns the answer, because it can be changed in System Settings → General → Login Items,
// so it is read from the system and never kept in config.json.

/// The three things asked of macOS, so a snapshot run can answer them itself.
struct LoginService {
    var status: () -> SMAppService.Status
    var register: () throws -> Void
    var unregister: () throws -> Void

    static var system: LoginService {
        LoginService(
            status: { SMAppService.mainApp.status },
            register: { try SMAppService.mainApp.register() },
            unregister: { try SMAppService.mainApp.unregister() }
        )
    }
}

@MainActor
@Observable
final class LoginItem {
    static let shared = LoginItem(
        // The same rule as updates: only the app people install, never a development build or a snapshot.
        works: UpdateCenter.checks(bundle: Bundle.main.bundleIdentifier, snapshot: Snapshotter.folder != nil),
        service: .system
    )

    /// False means the service is never asked anything.
    let works: Bool
    private(set) var status = SMAppService.Status.notRegistered
    /// Why the last switch did not take, in one sentence.
    private(set) var problem: String?

    @ObservationIgnored private let service: LoginService

    init(works: Bool, service: LoginService) {
        self.works = works
        self.service = service
        refresh()
    }

    /// Registered but not yet allowed is off: Vision would not open.
    var isOn: Bool { status == .enabled }
    var needsApproval: Bool { status == .requiresApproval }

    func refresh() {
        guard works else { return }
        let now = service.status()
        // What was said about the old state no longer holds.
        if now != status { problem = nil }
        status = now
    }

    func set(_ on: Bool) {
        guard works else { return }
        problem = nil
        var failed = false
        do {
            try on ? service.register() : service.unregister()
        } catch {
            failed = true
        }
        // `.notFound` is also what macOS says before the first registration, so it only matters once registering fails.
        status = service.status()
        // An error that still leaves things as asked, or waiting for approval, has nothing more to say.
        let landed = on ? status == .enabled || status == .requiresApproval : status != .enabled
        guard failed, !landed else { return }
        problem = if !on {
            "Vision could not be removed from your login items."
        } else if status == .notFound {
            "macOS could not find Vision. Move it to Applications and try again."
        } else {
            "Vision could not be added to your login items."
        }
    }

    /// Leaving Settings and coming back starts clean.
    func forget() { problem = nil }

    /// Whether macOS started Vision because you logged in. It says so on the event that opens the app, which is only
    /// current while the app is finishing launching.
    static func openedAtLogin(_ event: NSAppleEventDescriptor?) -> Bool {
        event?.eventID == AEEventID(kAEOpenApplication)
            && event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
    }
}

struct LoginItemRow: View {
    var item = LoginItem.shared

    /// A snapshot run has no bundle, so its own row is the development one; the other states are handed in.
    private var hint: String {
        item.works ? "Vision starts when you log in, without coming to the front." : "Needs a packaged build; not available in this one."
    }

    var body: some View {
        VStack(spacing: 0) {
            SwitchRow(title: "Open Vision at login", hint: hint, isOn: SwiftUI.Binding(get: { item.isOn }, set: { item.set($0) }), enabled: item.works)
            if item.needsApproval {
                HStack(spacing: 12) {
                    Text("macOS needs you to allow Vision in System Settings → Login Items.").font(.vMeta).foregroundStyle(P.caution)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }.buttonStyle(QuietButtonStyle())
                }
                .padding(.bottom, 8)
            }
            if let problem = item.problem {
                Text(problem).font(.vMeta).foregroundStyle(P.caution)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 8)
            }
        }
        .onAppear { item.refresh() }
        .onDisappear { item.forget() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in item.refresh() }
    }
}
