import AppKit
import Observation

// What the app knows about newer versions: when it last asked, what it found, what you skipped, and what changed in the
// version you are running. Kept in config.json under "updates". It does not go through the core.

@MainActor
@Observable
final class UpdateCenter {
    static let shared = UpdateCenter()

    enum Download: Equatable {
        case idle
        case running(Double)
        case done(URL)
        case failed(String)
    }

    /// Where "Install and relaunch" has got to.
    enum Install: Equatable {
        case idle
        case downloading(Double)
        case checking
        /// Downloaded and checked, and not installed yet.
        case ready
        /// Checked, but quitting now would cut something off: the sentences say what.
        case asks([String])
        case installing
        case failed(String)

        var underway: Bool {
            switch self {
            case .downloading, .checking, .installing: true
            default: false
            }
        }
    }

    enum Sheet: Identifiable, Equatable {
        case update
        case whatsNew(title: String, sections: [ChangelogSection])
        var id: String {
            switch self {
            case .update: "update"
            case .whatsNew(let title, _): title
            }
        }
    }

    /// About once a day, whether or not the last try worked.
    static let interval: TimeInterval = 24 * 60 * 60
    /// How long after launch the first check waits, so it never competes with starting up.
    private static let afterLaunch = Duration.seconds(20)

    /// The version running; nil in a build that is not a bundle.
    var current: String?
    /// A development build or a snapshot never asks GitHub and never announces anything.
    var checks: Bool
    /// The newer release last found, skipped or not.
    var available: Release?
    var skipped: String?
    var automatic = true {
        didSet {
            guard automatic != oldValue else { return }
            Settings.setFlag(automatic, for: "updates.auto")
            if automatic { Task { await checkIfDue() } }
        }
    }
    var checking = false
    var lastChecked: Date?
    /// What the last check said, in one sentence. Shown in Settings only.
    var result: String?
    var download = Download.idle
    var install = Install.idle
    /// Why this copy of Vision cannot replace itself, when it cannot.
    var obstacle: String?
    var sheet: Sheet?
    /// "What's new" waiting for a window to show it in.
    @ObservationIgnored var news: Sheet?

    @ObservationIgnored private var schedule: Task<Void, Never>?
    @ObservationIgnored private var fetching: Task<Void, Never>?
    @ObservationIgnored private var installingTask: Task<Void, Never>?
    @ObservationIgnored private(set) var staged: StagedUpdate?

    // What installing does outside this object. A test puts stand-ins here.
    @ObservationIgnored var installer = Installer(downloads: Settings.folder.appendingPathComponent("updates"))
    @ObservationIgnored var inFlight: @MainActor () async -> [String] = { await AppModel.shared.workInFlight() }
    @ObservationIgnored var restart: @MainActor (Installer, StagedUpdate) throws -> Void = UpdateCenter.quitAndSwap

    init() {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        current = version
        checks = Self.checks(bundle: Bundle.main.bundleIdentifier, snapshot: Snapshotter.folder != nil)
    }

    /// Only the app people install. `app/scripts/bundle.sh` builds carry `local.vision.app`.
    static func checks(bundle: String?, snapshot: Bool) -> Bool { bundle == "com.idalavye.vision" && !snapshot }

    /// The release to point out: a newer one you have not skipped.
    var offered: Release? { available.flatMap { $0.version == skipped ? nil : $0 } }

    static func due(now: Date, last: Date?) -> Bool {
        guard let last else { return true }
        // A clock set back must not silence the check for good.
        return now.timeIntervalSince(last) >= interval || last > now.addingTimeInterval(60)
    }

    // MARK: - Starting

    func start() {
        guard checks, let running = current.flatMap(SemVer.init) else { return }
        restore(running: running)
        news = Self.whatsNew(running: running, seen: Settings.string("updates.lastSeen").flatMap(SemVer.init), firstLaunch: !Settings.flag("onboarded"), changelog: Changelog.bundled())
        // With nothing to show there is nothing to wait for.
        if news == nil { remember(running) }
        lookForObstacle()
        reportUnfinishedInstall(running: running)
        let installer = installer
        Task.detached(priority: .utility) { installer.removeLeftovers(running: running) }
        schedule = Task { [weak self] in
            try? await Task.sleep(for: Self.afterLaunch)
            while !Task.isCancelled {
                await self?.checkIfDue()
                // Looked at hourly against the wall clock, which keeps counting while the Mac sleeps.
                try? await Task.sleep(for: .seconds(3600))
            }
        }
    }

    private func restore(running: SemVer) {
        automatic = Settings.flag("updates.auto", default: true)
        skipped = Settings.string("updates.skipped")
        result = Settings.string("updates.result")
        lastChecked = Settings.string("updates.lastCheck").flatMap { ISO8601DateFormatter().date(from: $0) }
        let found = Settings.string("updates.found").flatMap { try? JSONDecoder().decode(Release.self, from: Data($0.utf8)) }
        available = found.flatMap { release in SemVer(release.version).flatMap { $0 > running ? release : nil } }
        // Installed since: what was said about it no longer holds.
        if found != nil, available == nil {
            Settings.set(nil, for: "updates.found")
            result = nil
        }
    }

    /// An install was started and this is not the version it was for: say so, once.
    func reportUnfinishedInstall(running: SemVer) {
        guard let wanted = Settings.string("updates.installing") else { return }
        Settings.set(nil, for: "updates.installing")
        guard let version = SemVer(wanted), version > running else { return }
        let sentence = "Vision \(wanted) was not installed; you still have \(running)."
        say(sentence)
        guard available != nil else { return }
        install = .failed(sentence)
        news = .update
    }

    // MARK: - What's new

    /// What to show on this launch. A first-ever launch shows nothing, and so does a version already seen or older.
    static func whatsNew(running: SemVer, seen: SemVer?, firstLaunch: Bool, changelog: [ChangelogSection]) -> Sheet? {
        if let seen, seen >= running { return nil }
        if seen == nil, firstLaunch { return nil }
        let sections = Changelog.between(changelog, after: seen, through: running)
        return sections.isEmpty ? nil : .whatsNew(title: "What's new in \(running)", sections: sections)
    }

    private func remember(_ version: SemVer) {
        if let seen = Settings.string("updates.lastSeen").flatMap(SemVer.init), seen >= version { return }
        Settings.set(version.description, for: "updates.lastSeen")
    }

    /// Called by a window that can hold the sheet.
    func presentNews() {
        guard sheet == nil, let news else { return }
        self.news = nil
        sheet = news
        if let running = current.flatMap(SemVer.init) { remember(running) }
    }

    /// From Settings: this version's lines again. A development build shows the newest section there is.
    func showWhatsNew() {
        let changelog = Changelog.bundled()
        // A development bundle's version number says nothing about what is in it.
        let version = checks || Snapshotter.folder != nil ? current : nil
        var sections = changelog.filter { $0.version == version && !$0.lines.isEmpty }
        var title = "What's new in \(version ?? "")"
        if sections.isEmpty {
            sections = Array(changelog.filter { !$0.lines.isEmpty }.prefix(1))
            title = "What's new in Vision"
        }
        guard !sections.isEmpty else { return }
        sheet = .whatsNew(title: title, sections: sections)
    }

    // MARK: - Checking

    func checkIfDue() async {
        guard checks, automatic, Self.due(now: .now, last: lastChecked) else { return }
        await check(asked: false)
    }

    /// `asked`: the engineer pressed "Check now" and is looking at the answer.
    func check(asked: Bool) async {
        guard checks, !checking, let running = current.flatMap(SemVer.init) else { return }
        checking = true
        defer { checking = false }
        // Written before asking: a failure, or a quit halfway, still counts as today's try.
        lastChecked = .now
        Settings.set(ISO8601DateFormatter().string(from: .now), for: "updates.lastCheck")
        do {
            let release = try await UpdateSource.gitHub.newer(than: running)
            found(release)
            if let release, release.version != skipped {
                if asked {
                    Settings.set(release.version, for: "updates.notified")
                } else {
                    await announce(release)
                }
            }
        } catch {
            say(error.localizedDescription)
        }
    }

    private func found(_ release: Release?) {
        if release?.version != available?.version {
            cancelDownload()
            cancelInstall()
        }
        available = release
        Settings.set(release.flatMap { try? JSONEncoder().encode($0) }.map { String(decoding: $0, as: UTF8.self) }, for: "updates.found")
        say(release.map { "Vision \($0.version) is available." + ($0.version == skipped ? " You chose to skip it." : "") } ?? "Vision is up to date.")
    }

    private func say(_ sentence: String) {
        result = sentence
        Settings.set(sentence, for: "updates.result")
    }

    /// One notification for each new version, however many checks find it.
    static func announces(_ version: String, notified: String?, notificationsOn: Bool) -> Bool {
        notificationsOn && version != notified
    }

    private func announce(_ release: Release) async {
        let app = AppModel.shared
        guard app.onboarded, Self.announces(release.version, notified: Settings.string("updates.notified"), notificationsOn: app.notificationsOn) else { return }
        guard await SystemNotifications.ask() == .allowed else { return }
        await SystemNotifications.post(Notice(title: "Vision \(release.version) is available", subtitle: "", body: "Open Vision to see what's new and install it.", update: release.version))
        Settings.set(release.version, for: "updates.notified")
    }

    // MARK: - What you do about it

    func show() {
        guard available != nil else { return }
        lookForObstacle()
        sheet = .update
    }

    func openFromNotification() {
        let shown = MainWindow.onScreen
        MainWindow.show()
        guard !shown else { return show() }
        // A window just brought back has to be on screen before a sheet can hang from it.
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            show()
        }
    }

    func skip() {
        guard let release = available else { return }
        cancelDownload()
        cancelInstall()
        skipped = release.version
        Settings.set(release.version, for: "updates.skipped")
        say("Vision \(release.version) is available. You chose to skip it.")
        sheet = nil
    }

    /// The disk image: for when Vision cannot put the new version in place itself. Only the buttons call this.
    func startDownload() {
        guard let release = available, fetching == nil else { return }
        cancelInstall()
        guard let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return }
        download = .running(0)
        fetching = Task { [weak self] in
            let progress: @Sendable (Double) -> Void = { value in
                Task { @MainActor in
                    guard let self, case .running(let last) = self.download else { return }
                    self.download = .running(max(last, value))
                }
            }
            do {
                let file = try await UpdateSource.gitHub.download(release, into: folder, progress: progress)
                guard !Task.isCancelled else { return }
                self?.download = .done(file)
                NSWorkspace.shared.open(file)
            } catch {
                guard !Task.isCancelled else { return }
                self?.download = .failed(error.localizedDescription)
            }
            self?.fetching = nil
        }
    }

    func cancelDownload() {
        fetching?.cancel()
        fetching = nil
        download = .idle
    }

    // MARK: - Install and relaunch

    func lookForObstacle() {
        obstacle = Installer.obstacle(for: installer.target) ?? (SignatureCheck.runningTeam() == nil ? UpdateFailure.unsigned.sentence : nil)
    }

    /// Whether the sheet's main button installs, or only the disk image is on offer.
    var canInstall: Bool { available?.zip != nil && obstacle == nil }

    /// Downloads, checks and, with nothing in the way, restarts into the new version. What was downloaded and checked
    /// before is used again.
    func installAndRelaunch() {
        guard canInstall, let release = available, installingTask == nil, install != .installing,
              let running = current.flatMap(SemVer.init) else { return }
        cancelDownload()
        let installer = installer
        install = staged?.version == release.version ? .checking : .downloading(0)
        installingTask = Task { [weak self] in
            var zip: URL?
            do {
                guard let self else { return }
                if let staged = self.staged, staged.version == release.version, FileManager.default.fileExists(atPath: staged.app.path) {
                    try await Task.detached { try installer.verify(staged, running: running) }.value
                } else {
                    self.discardStaged()
                    self.install = .downloading(0)
                    let progress: @Sendable (Double) -> Void = { value in
                        Task { @MainActor in
                            guard case .downloading(let last) = self.install else { return }
                            self.install = .downloading(max(last, value))
                        }
                    }
                    let file = try await installer.source.downloadZip(release, into: installer.downloads, progress: progress)
                    zip = file
                    try Task.checkCancellation()
                    self.install = .checking
                    let staged = try await Task.detached { try installer.stage(file, version: release.version, running: running) }.value
                    // Cancelled while it was being unpacked.
                    guard !Task.isCancelled else { return Self.remove(staged) }
                    self.staged = staged
                }
                let busy = await self.inFlight()
                guard !Task.isCancelled else { return }
                self.installingTask = nil
                // With the sheet closed meanwhile, nothing restarts behind your back.
                if self.sheet != .update {
                    self.install = .ready
                } else if busy.isEmpty {
                    self.swap()
                } else {
                    self.install = .asks(busy)
                }
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.installingTask = nil
                self.discardStaged()
                // Refused after the checksum matched: fetch it anew next time.
                if let zip { try? FileManager.default.removeItem(at: zip) }
                self.install = .failed(error.localizedDescription)
            }
        }
    }

    /// "Install now", after being told what quitting would cut off. The app is checked once more first.
    func installNow() {
        guard case .asks = install, let staged, installingTask == nil, let running = current.flatMap(SemVer.init) else { return }
        let installer = installer
        install = .checking
        installingTask = Task { [weak self] in
            do {
                try await Task.detached { try installer.verify(staged, running: running) }.value
                guard !Task.isCancelled else { return }
                self?.installingTask = nil
                self?.swap()
            } catch {
                guard !Task.isCancelled else { return }
                self?.installingTask = nil
                self?.discardStaged()
                self?.install = .failed(error.localizedDescription)
            }
        }
    }

    /// "Later": what was downloaded and checked waits for the next press.
    func installLater() {
        if case .asks = install { install = .ready }
        sheet = nil
    }

    func cancelInstall() {
        guard install != .installing else { return }
        installingTask?.cancel()
        installingTask = nil
        discardStaged()
        install = .idle
    }

    private func discardStaged() {
        if let staged { Self.remove(staged) }
        staged = nil
    }

    private static func remove(_ staged: StagedUpdate) { try? FileManager.default.removeItem(at: staged.folder) }

    private func swap() {
        guard let staged else { return }
        install = .installing
        // Read on the next launch: it says whether this worked.
        Settings.set(staged.version, for: "updates.installing")
        do {
            try restart(installer, staged)
        } catch {
            installFailed(error.localizedDescription)
        }
    }

    private func installFailed(_ sentence: String) {
        Settings.set(nil, for: "updates.installing")
        discardStaged()
        install = .failed(sentence)
    }

    /// Starts the swap script and quits the ordinary way, which closes the core's input and so stops it.
    static func quitAndSwap(_ installer: Installer, _ staged: StagedUpdate) throws {
        try installer.startSwap(staged, appPID: getpid(), corePID: AppModel.shared.core?.processID ?? 0)
        // A sheet would otherwise hold the quit back.
        for window in NSApp.windows { window.preventsApplicationTerminationWhenModal = false }
        Task { @MainActor in
            NSApp.terminate(nil)
            // Still here after the script has given up waiting.
            try? await Task.sleep(for: .seconds(70))
            UpdateCenter.shared.installFailed(UpdateFailure.didNotQuit.sentence)
        }
    }
}

extension AppModel {
    /// What quitting now would cut off or throw away, a sentence each. Empty when nothing would be lost.
    func workInFlight() async -> [String] {
        var found: [String] = []
        if chat.contains(where: \.pending) || questionsUnderway > 0 { found.append("The assistant is still answering.") }
        if reviewBusy != nil { found.append("A review reply is still being drafted or sent.") }
        var testing = false
        var running = false
        if let core {
            for task in tasks {
                // A core without the extension has no pieces.
                guard let split: TaskPieces = try? await core.call("delegation.get", ["taskId": .string(task.id)]) else { continue }
                testing = testing || split.pieces.contains { $0.test?.state == "running" }
                running = running || split.pieces.contains { $0.state == "running" }
            }
        }
        if testing { found.append("Tests are running after a merge. Quitting stops them.") }
        if running { found.append("A piece of a task is running. Vision watches it again after the restart.") }
        if Unsent.any { found.append("You have typed something that is not sent or saved. It would be lost.") }
        return found
    }
}
