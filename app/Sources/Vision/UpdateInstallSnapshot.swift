import AppKit
import Network
import Security

// Checks of "Install and relaunch". Everything happens in a throwaway folder: the "installed app" is a stand-in bundle
// there, the releases come from a small server on this computer, and what would open an app only writes down that it
// was asked to. The signature check is a stand-in handed over in code; the real one is only shown to refuse.

extension Snapshotter {
    static func checkInstalling(_ center: UpdateCenter, _ model: AppModel) async {
        func check(_ passed: Bool, _ what: String) { print("updates: \(passed ? "ok" : "FAIL") \(what)") }
        let files = FileManager.default
        // A name a careless script would trip over.
        let root = files.temporaryDirectory.appendingPathComponent("vision-install-checks \"$(false)\" it's \(UUID().uuidString.prefix(8))")
        defer { try? files.removeItem(at: root) }

        let server: StandInReleases
        do {
            try files.createDirectory(at: root, withIntermediateDirectories: true)
            server = try await StandInReleases.start()
        } catch {
            return check(false, "the stand-in server starts: \(error.localizedDescription)")
        }
        defer { server.stop() }
        let source = UpdateSource(api: server.base)
        let running = SemVer("0.1.2")!

        // MARK: Stand-in bundles

        func bundle(_ at: URL, version: String, identifier: String = "com.idalavye.vision", team: String = "OURTEAM") throws {
            try files.createDirectory(at: at.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
            let info = ["CFBundleIdentifier": identifier, "CFBundleShortVersionString": version]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: at.appendingPathComponent("Contents/Info.plist"))
            try Data(team.utf8).write(to: at.appendingPathComponent("Contents/team"))
        }
        func version(of app: URL) -> String? {
            NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String
        }
        func zip(_ item: URL, keepingParent: Bool = true) throws -> Data {
            let out = root.appendingPathComponent("\(UUID().uuidString).zip")
            let ditto = try Process.run(URL(fileURLWithPath: "/usr/bin/ditto"), arguments: ["-c", "-k"] + (keepingParent ? ["--keepParent"] : []) + [item.path, out.path])
            ditto.waitUntilExit()
            return try Data(contentsOf: out)
        }
        func zipped(_ version: String, identifier: String = "com.idalavye.vision", team: String = "OURTEAM") throws -> Data {
            let app = root.appendingPathComponent("build-\(UUID().uuidString)/Vision.app")
            try bundle(app, version: version, identifier: identifier, team: team)
            return try zip(app)
        }
        /// An installed 0.1.2 in a folder of its own.
        func installed() throws -> URL {
            let app = root.appendingPathComponent("place-\(UUID().uuidString)/Vision.app")
            try bundle(app, version: "0.1.2")
            return app
        }
        func privateFolders(beside app: URL) -> [String] {
            ((try? files.contentsOfDirectory(atPath: app.deletingLastPathComponent().path)) ?? []).filter { $0.hasPrefix(Installer.folderPrefix) }
        }
        // Stands in for the signature: the team is a line in a file of the bundle.
        let signature = SignatureCheck { app in
            guard (try? String(contentsOf: app.appendingPathComponent("Contents/team"), encoding: .utf8)) == "OURTEAM" else { throw UpdateFailure.otherDeveloper }
        }
        func installer(_ target: URL) -> Installer {
            Installer(source: source, target: target, downloads: target.deletingLastPathComponent().appendingPathComponent("downloads"), identifier: "com.idalavye.vision", signature: signature)
        }
        func refusal(_ work: () throws -> Void) -> UpdateFailure? {
            do {
                try work()
                return nil
            } catch {
                return error as? UpdateFailure
            }
        }

        do {
            // MARK: What a release offers

            let good = try zipped("0.2.0")
            func release(zipAt: String? = "/files/Vision-0.2.0-arm64.zip", zip: Data = good, sum: String? = nil, listed: Bool = true) async throws -> Release? {
                var assets = [("Vision-0.2.0-arm64.dmg", "/files/Vision-0.2.0-arm64.dmg"), ("SHA256SUMS.txt", "/files/SHA256SUMS.txt")]
                if let zipAt { assets.append(("Vision-0.2.0-arm64.zip", zipAt)) }
                let json = assets.map { name, path in ["name": name, "browser_download_url": path.hasPrefix("/") ? server.base.absoluteString + path : path] }
                server.set("/repos/idalavye/vision/releases/latest", try JSONSerialization.data(withJSONObject: ["tag_name": "v0.2.0", "body": "- New.", "assets": json]))
                let line = "\(sum ?? StandInReleases.sha256(zip))  Vision-0.2.0-arm64.zip\n"
                server.set("/files/SHA256SUMS.txt", Data((listed ? line : "\(String(repeating: "0", count: 64))  other.zip\n").utf8))
                server.set("/files/Vision-0.2.0-arm64.zip", zip)
                return try await source.newer(than: running)
            }
            let offered = try await release()
            let without = try await release(zipAt: nil)
            let elsewhere = try await release(zipAt: "https://example.com/Vision-0.2.0-arm64.zip")
            check(offered?.zip?.lastPathComponent == "Vision-0.2.0-arm64.zip" && without != nil && without?.zip == nil && elsewhere != nil && elsewhere?.zip == nil,
                "the zip is taken when the release has it at a trusted address, and left out otherwise")
            let remembered = try JSONDecoder().decode(Release.self, from: Data(#"{"version":"0.2.0","notes":"","dmgName":"a.dmg","dmg":"https://github.com/a","sums":"https://github.com/b"}"#.utf8))
            check(remembered.zip == nil, "a release remembered by an older Vision is still read, without a zip")

            // MARK: Downloading

            let downloads = root.appendingPathComponent("checksums")
            func downloadFailure(_ release: Release?) async -> UpdateFailure? {
                guard let release else { return nil }
                do {
                    _ = try await source.downloadZip(release, into: downloads) { _ in }
                    return nil
                } catch {
                    return error as? UpdateFailure
                }
            }
            let tampered = await downloadFailure(try await release(sum: String(repeating: "1", count: 64)))
            let unlisted = await downloadFailure(try await release(listed: false))
            let left = try files.contentsOfDirectory(atPath: downloads.path)
            check(tampered == .mismatch && unlisted == .unlistedZip && left.isEmpty,
                "a zip with the wrong checksum, or none in the list, is refused and not kept")

            // MARK: What is unpacked

            let target = try installed()
            let staging = installer(target)
            func stage(_ data: Data, offered: String = "0.2.0") throws -> StagedUpdate {
                let file = root.appendingPathComponent("\(UUID().uuidString).zip")
                try data.write(to: file)
                return try staging.stage(file, version: offered, running: running)
            }
            let staged = try stage(good)
            let mode = try files.attributesOfItem(atPath: staged.folder.path)[.posixPermissions] as? Int
            check(version(of: staged.app) == "0.2.0" && staged.folder.deletingLastPathComponent().path == target.deletingLastPathComponent().path && mode == 0o700 && version(of: target) == "0.1.2",
                "a good zip is unpacked into a private folder beside the app, which is untouched")
            try files.removeItem(at: staged.folder)

            let wrongIdentifier = try zipped("0.2.0", identifier: "com.example.other")
            let wrongTeam = try zipped("0.2.0", team: "SOMEONE")
            let older = try zipped("0.1.1")
            let other = try zipped("0.3.0")
            let linked = root.appendingPathComponent("linked/Vision.app")
            try files.createDirectory(at: linked.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.createSymbolicLink(at: linked, withDestinationURL: target)
            // The folder's contents, so the link goes in as a link.
            let link = try zip(linked.deletingLastPathComponent(), keepingParent: false)
            let refusals: [(String, UpdateFailure?, UpdateFailure)] = [
                ("another bundle identifier", refusal { _ = try stage(wrongIdentifier) }, .notVision),
                ("another team", refusal { _ = try stage(wrongTeam) }, .otherDeveloper),
                ("an older version", refusal { _ = try stage(older, offered: "0.1.1") }, .wrongVersion),
                ("a version that was not offered", refusal { _ = try stage(other) }, .wrongVersion),
                ("a link where the app should be", refusal { _ = try stage(link) }, .notVision),
                ("a file that is no zip", refusal { _ = try stage(Data("not a zip".utf8)) }, .unpack),
            ]
            for (what, got, wanted) in refusals { check(got == wanted, "\(what) is refused") }
            check(privateFolders(beside: target).isEmpty && version(of: target) == "0.1.2", "nothing is left behind by what was refused")

            // The real check, on the unsigned stand-in, from this unsigned build.
            let fake = root.appendingPathComponent("unsigned/Vision.app")
            try bundle(fake, version: "0.2.0")
            check(refusal { try SignatureCheck.developerID.check(fake) } != nil, "the real signature check refuses an unsigned bundle")
            var requirement: SecRequirement?
            let text = SignatureCheck.requirement(identifier: "com.idalavye.vision", team: "ABCDE12345")
            check(text.map { SecRequirementCreateWithString($0 as CFString, [], &requirement) == errSecSuccess } == true
                && SignatureCheck.requirement(identifier: "a\" or anchor apple", team: "ABCDE12345") == nil && SignatureCheck.requirement(identifier: "a", team: "\" or true") == nil,
                "the requirement macOS is given is well formed, and takes no words that could change it")

            // MARK: Where it cannot be done

            let writable = try installed()
            let none: (URL) -> Bool = { _ in false }
            check(Installer.obstacle(for: writable, readOnly: none) == nil, "an app in a folder you may write can replace itself")
            try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: writable.deletingLastPathComponent().path)
            let locked = Installer.obstacle(for: writable, readOnly: none)
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: writable.deletingLastPathComponent().path)
            let translocated = root.appendingPathComponent("AppTranslocation/1/d/Vision.app")
            try bundle(translocated, version: "0.1.2")
            check(locked?.contains("may not change") == true
                && Installer.obstacle(for: translocated, readOnly: none)?.contains("temporary copy") == true
                && Installer.obstacle(for: writable, readOnly: { _ in true })?.contains("disk image") == true
                && Installer.onReadOnlyVolume(URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")) && !Installer.onReadOnlyVolume(writable)
                && Installer.obstacle(for: root, readOnly: none)?.contains("not an app") == true,
                "a folder you may not write, a read-only or translocated place and a bare program fall back to the disk image")

            // MARK: The swap

            let record = root.appendingPathComponent("opened.txt")
            let opener = root.appendingPathComponent("opener")
            // Writes down what it was asked to open, and which version was there.
            try Data("#!/bin/sh\necho \"$(/usr/bin/plutil -extract CFBundleShortVersionString raw -o - \"$1/Contents/Info.plist\") $1\" >> \"$(dirname \"$0\")/opened.txt\"\n".utf8).write(to: opener)
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: opener.path)
            func opened() -> [String] {
                defer { try? files.removeItem(at: record) }
                return ((try? String(contentsOf: record, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
            }
            func sleeper(_ seconds: String) throws -> Process { try Process.run(URL(fileURLWithPath: "/bin/sleep"), arguments: [seconds]) }
            func ended(_ pid: pid_t) async -> Int32 {
                await Task.detached {
                    var status: Int32 = 0
                    waitpid(pid, &status, 0)
                    return (status >> 8) & 0xff
                }.value
            }
            func prepare() throws -> (Installer, StagedUpdate) {
                var made = installer(try installed())
                made.opener = opener.path
                let file = root.appendingPathComponent("\(UUID().uuidString).zip")
                try good.write(to: file)
                return (made, try made.stage(file, version: "0.2.0", running: running))
            }

            var (swapping, ready) = try prepare()
            // A pipe of ours, as the core's input is: the script must not keep it open.
            let pipe = Pipe()
            let app = try sleeper("0.8")
            let core = try sleeper("1.4")
            var helper = try swapping.startSwap(ready, appPID: app.processIdentifier, corePID: core.processIdentifier)
            try pipe.fileHandleForWriting.close()
            // The reading end hears the end only when nobody holds the writing end any more.
            var end = pollfd(fd: pipe.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
            check(poll(&end, 1, 500) == 1 && app.isRunning, "the swap script holds none of Vision's pipes open")
            check(version(of: swapping.target) == "0.1.2", "nothing is swapped while Vision runs")
            var status = await ended(helper)
            check(status == 0 && !app.isRunning && !core.isRunning && version(of: swapping.target) == "0.2.0" && opened() == ["0.2.0 \(swapping.target.path)"] && privateFolders(beside: swapping.target).isEmpty,
                "once Vision and its core have quit, the new app is swapped in and opened, and the old one is removed")

            (swapping, ready) = try prepare()
            let stays = try sleeper("20")
            helper = try swapping.startSwap(ready, appPID: stays.processIdentifier, corePID: 0, limit: 2)
            status = await ended(helper)
            check(status != 0 && version(of: swapping.target) == "0.1.2" && opened().isEmpty, "if Vision does not quit in time, nothing is touched")
            stays.terminate()
            stays.waitUntilExit()

            (swapping, ready) = try prepare()
            // The new app cannot be moved out of its folder.
            let holding = ready.app.deletingLastPathComponent().path
            try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: holding)
            let quit = try sleeper("0.2")
            helper = try swapping.startSwap(ready, appPID: quit.processIdentifier, corePID: 0)
            status = await ended(helper)
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: holding)
            check(status != 0 && version(of: swapping.target) == "0.1.2" && opened() == ["0.1.2 \(swapping.target.path)"], "if the rename fails, the old app is put back and opened")

            // MARK: Leftovers

            let beside = try installed()
            let sweeping = installer(beside)
            let place = beside.deletingLastPathComponent()
            let long = Date.now.addingTimeInterval(-3 * 24 * 3600)
            @discardableResult func folder(_ name: String, marked: Bool = true, aged: Bool = true) throws -> URL {
                let url = place.appendingPathComponent(name)
                try bundle(url.appendingPathComponent("old.app"), version: "0.1.1")
                if marked { try Data().write(to: url.appendingPathComponent(Installer.mark)) }
                if aged { try files.setAttributes([.modificationDate: long], ofItemAtPath: url.path) }
                return url
            }
            let stale = Installer.folderPrefix + UUID().uuidString
            try folder(stale)
            let kept = [Installer.folderPrefix + UUID().uuidString, Installer.folderPrefix + UUID().uuidString, Installer.folderPrefix + "mine", "Other"]
            try folder(kept[0], aged: false)
            try folder(kept[1], marked: false)
            try folder(kept[2])
            try folder(kept[3])
            // A link with one of our names is not ours to follow.
            let pointed = try folder("Pointed")
            let shortcut = Installer.folderPrefix + UUID().uuidString
            try files.createSymbolicLink(at: place.appendingPathComponent(shortcut), withDestinationURL: pointed)
            try files.createDirectory(at: sweeping.downloads, withIntermediateDirectories: true)
            let zips = ["Vision-0.1.2-arm64.zip", "Vision-0.2.0-arm64.zip.0A1B2C3D.download", "Vision-0.2.0-arm64.zip", "Vision-0.1.1-arm64.dmg", "notes.zip"]
            for name in zips {
                let url = sweeping.downloads.appendingPathComponent(name)
                try Data("x".utf8).write(to: url)
                try files.setAttributes([.modificationDate: long], ofItemAtPath: url.path)
            }
            sweeping.removeLeftovers(running: running)
            let there = Set(try files.contentsOfDirectory(atPath: place.path))
            check(!there.contains(stale) && there.isSuperset(of: kept + [shortcut, "Pointed", "Vision.app"]) && files.fileExists(atPath: pointed.appendingPathComponent("old.app").path),
                "of the private folders only Vision's own, a day old, are removed")
            let downloaded = Set(try files.contentsOfDirectory(atPath: sweeping.downloads.path))
            check(downloaded == ["Vision-0.2.0-arm64.zip", "Vision-0.1.1-arm64.dmg", "notes.zip"],
                "of the downloads only zips of versions you have, and half-fetched ones, are removed")

            // MARK: The whole way, as the sheet drives it

            let saved = (center.installer, center.inFlight, center.restart, center.current)
            defer {
                center.cancelInstall()
                (center.installer, center.inFlight, center.restart, center.current) = saved
                (center.install, center.available, center.sheet, center.obstacle, center.news) = (.idle, nil, nil, nil, nil)
            }
            let flowTarget = try installed()
            let flow = FlowSeen()
            func settle() async {
                for _ in 0..<200 where center.install.underway && center.install != .installing { try? await Task.sleep(for: .milliseconds(50)) }
            }
            center.current = "0.1.2"
            center.installer = installer(flowTarget)
            center.inFlight = { flow.busy }
            center.restart = { _, staged in flow.restarted.append(staged.version) }
            center.obstacle = nil
            center.available = try await release()
            center.sheet = .update
            server.forget()
            center.installAndRelaunch()
            await settle()
            check(center.install == .asks(flow.busy) && flow.restarted.isEmpty, "with work in flight it asks before quitting")
            center.installLater()
            check(center.install == .ready && center.sheet == nil && center.staged != nil, "Later keeps what was downloaded and checked")
            center.sheet = .update
            flow.busy = []
            center.installAndRelaunch()
            await settle()
            check(center.install == .installing && flow.restarted == ["0.2.0"] && server.hits("/files/Vision-0.2.0-arm64.zip") == 1,
                "the next press installs it without downloading again")
            check(Settings.string("updates.installing") == "0.2.0", "the attempt is remembered for the next launch")

            // That attempt, seen by a launch that is still the old version, and by the new one.
            center.install = .idle
            center.reportUnfinishedInstall(running: running)
            check(center.install == .failed("Vision 0.2.0 was not installed; you still have 0.1.2.") && center.news == .update && Settings.string("updates.installing") == nil,
                "an install that did not happen is said once")
            center.install = .idle
            center.news = nil
            center.reportUnfinishedInstall(running: running)
            Settings.set("0.2.0", for: "updates.installing")
            center.reportUnfinishedInstall(running: SemVer("0.2.0")!)
            check(center.install == .idle && center.news == nil, "nothing is said the second time, or when it worked")

            center.cancelInstall()
            center.restart = { _, _ in throw UpdateFailure.noHelper }
            center.installAndRelaunch()
            await settle()
            check(center.install == .failed(UpdateFailure.noHelper.sentence) && Settings.string("updates.installing") == nil && privateFolders(beside: flowTarget).isEmpty,
                "if the installer cannot start, it is said and nothing is left")

            center.restart = { _, staged in flow.restarted.append(staged.version) }
            flow.restarted = []
            center.cancelInstall()
            center.installAndRelaunch()
            center.sheet = nil
            await settle()
            check(center.install == .ready && flow.restarted.isEmpty, "with the sheet closed meanwhile, nothing restarts by itself")

            center.cancelInstall()
            center.sheet = .update
            center.available = try await release(zip: wrongTeam)
            center.installAndRelaunch()
            await settle()
            check(center.install == .failed(UpdateFailure.otherDeveloper.sentence) && flow.restarted.isEmpty && version(of: flowTarget) == "0.1.2" && privateFolders(beside: flowTarget).isEmpty,
                "a refused download is said, and the installed app stays as it was")
        } catch {
            check(false, "installing checks ran to the end: \(error)")
        }

        let chat = model.chat
        model.chat = [ChatMessage(role: .assistant, text: "Thinking", pending: true)]
        let answering = await model.workInFlight()
        model.chat = []
        let quiet = await model.workInFlight()
        model.chat = chat
        check(answering.contains("The assistant is still answering.") && !quiet.contains("The assistant is still answering."), "an answer on its way counts as work in flight")
    }
}

/// What the stand-ins of the whole-way check saw and answer.
@MainActor
private final class FlowSeen {
    var restarted: [String] = []
    var busy = ["The assistant is still answering."]
}

/// A web server of a few fixed files, on 127.0.0.1 only.
private final class StandInReleases: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "vision.stand-in")
    private let lock = NSLock()
    private var answers: [String: Data] = [:]
    private var asked: [String] = []
    private(set) var base = URL(string: "http://127.0.0.1:9")!

    private init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    static func start() async throws -> StandInReleases {
        let server = try StandInReleases()
        server.listener.newConnectionHandler = { [weak server] connection in server?.serve(connection) }
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            server.listener.stateUpdateHandler = { [weak server] state in
                switch state {
                case .ready:
                    server?.listener.stateUpdateHandler = nil
                    continuation.resume(returning: server?.listener.port?.rawValue ?? 0)
                case .failed(let error):
                    server?.listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            server.listener.start(queue: server.queue)
        }
        server.base = URL(string: "http://127.0.0.1:\(port)")!
        return server
    }

    func stop() { listener.cancel() }
    func set(_ path: String, _ data: Data) { lock.withLock { answers[path] = data } }
    func hits(_ path: String) -> Int { lock.withLock { asked.filter { $0 == path }.count } }
    func forget() { lock.withLock { asked = [] } }

    static func sha256(_ data: Data) -> String {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("vision-sum-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        try? data.write(to: file)
        return (try? UpdateSource.sha256(of: file)) ?? ""
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
            guard let self, let data else { return connection.cancel() }
            let words = String(decoding: data, as: UTF8.self).split(separator: " ")
            let path = words.count > 1 ? String(words[1]) : ""
            let body = self.lock.withLock {
                self.asked.append(path)
                return self.answers[path]
            }
            var reply = Data("HTTP/1.1 \(body == nil ? "404 Not Found" : "200 OK")\r\nContent-Length: \(body?.count ?? 0)\r\nConnection: close\r\n\r\n".utf8)
            reply.append(body ?? Data())
            connection.send(content: reply, completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}
