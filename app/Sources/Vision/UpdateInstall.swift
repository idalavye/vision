import Foundation
import Security

// Putting a downloaded Vision in place of the running one. The zip is unpacked into a private folder beside the
// installed app, the app inside is checked, and a small shell script that outlives Vision swaps the two once Vision
// has quit. Until that script runs, every failure leaves the installed app as it was.
//
// The checksum only says the file arrived as published. Who published it is what the signature check answers.

/// Whether an unpacked app may take the running one's place. The real one is `developerID`. A test hands the installer
/// another in code; nothing outside the program can.
struct SignatureCheck: Sendable {
    let check: @Sendable (URL) throws -> Void

    /// A valid signature all the way down, by the same Developer ID team and with the same identifier as the app
    /// running now, and notarized by Apple.
    static let developerID = SignatureCheck { app in
        guard let identifier = Bundle.main.bundleIdentifier, let team = runningTeam(),
              let text = requirement(identifier: identifier, team: team) else { throw UpdateFailure.unsigned }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { throw UpdateFailure.badSignature }
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode | kSecCSCheckAllArchitectures)
        guard SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess else { throw UpdateFailure.badSignature }
        var wanted: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &wanted) == errSecSuccess, let wanted,
              SecStaticCodeCheckValidity(code, flags, wanted) == errSecSuccess else { throw UpdateFailure.otherDeveloper }
    }

    /// Apple's chain, a Developer ID certificate of this team, this identifier, and notarized. Nil for names that could
    /// say something else inside a requirement.
    static func requirement(identifier: String, team: String) -> String? {
        guard identifier.wholeMatch(of: /[A-Za-z0-9.\-]+/) != nil, team.wholeMatch(of: /[A-Z0-9]+/) != nil else { return nil }
        return "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\""
            // The two marks Apple puts on Developer ID certificates.
            + " and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
            + " and notarized"
    }

    /// The team that signed the app running now; nil for an ad hoc or unsigned build.
    static func runningTeam() -> String? {
        var running: SecCode?
        var code: SecStaticCode?
        var information: CFDictionary?
        guard SecCodeCopySelf([], &running) == errSecSuccess, let running,
              SecCodeCopyStaticCode(running, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess
        else { return nil }
        return (information as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }
}

extension UpdateFailure {
    static let unsigned = UpdateFailure(sentence: "This copy of Vision has no Developer ID signature, so it cannot check a new one.")
    static let noFolder = UpdateFailure(sentence: "Vision could not make a folder beside itself, so nothing was changed.")
    static let unpack = UpdateFailure(sentence: "The download could not be unpacked, so nothing was changed.")
    static let notVision = UpdateFailure(sentence: "The download does not hold Vision, so nothing was changed.")
    static let badSignature = UpdateFailure(sentence: "The new version's signature is not valid, so nothing was changed.")
    static let otherDeveloper = UpdateFailure(sentence: "The new version is not signed and notarized as this Vision's developer, so nothing was changed.")
    static let wrongVersion = UpdateFailure(sentence: "The download is not the version that was offered, so nothing was changed.")
    static let noHelper = UpdateFailure(sentence: "Vision could not start the installer, so nothing was changed.")
    static let didNotQuit = UpdateFailure(sentence: "Vision did not quit, so nothing was changed.")
}

/// A new Vision unpacked and checked, waiting beside the installed one.
struct StagedUpdate: Equatable, Sendable {
    var version: String
    /// The private folder; it goes once the swap is done.
    var folder: URL
    var app: URL
}

struct Installer: Sendable {
    var source = UpdateSource.gitHub
    /// The installed app: the one running.
    var target = Bundle.main.bundleURL
    /// Where the zip is kept, so a second try does not fetch it again.
    var downloads: URL
    var identifier = Bundle.main.bundleIdentifier ?? "com.idalavye.vision"
    var signature = SignatureCheck.developerID
    /// What opens the app after the swap.
    var opener = "/usr/bin/open"

    /// Private folders are named with this, and only such folders are ever removed.
    static let folderPrefix = ".vision-update-"
    /// A second sign inside each that it is ours.
    static let mark = ".made-by-vision-updates"

    // MARK: Whether it can be done

    /// Why the app at `bundle` cannot replace itself, as one sentence; nil when it can. No password is ever asked for.
    static func obstacle(for bundle: URL, readOnly: (URL) -> Bool = Installer.onReadOnlyVolume) -> String? {
        let files = FileManager.default
        var folder: ObjCBool = false
        guard bundle.pathExtension == "app", files.fileExists(atPath: bundle.path, isDirectory: &folder), folder.boolValue else {
            return "This copy of Vision is not an app bundle, so it cannot replace itself."
        }
        // macOS runs a freshly downloaded app from a hidden copy: translocation.
        if bundle.path.contains("/AppTranslocation/") || readOnly(bundle) {
            return "Vision is running from a disk image or a temporary copy, so it cannot replace itself."
        }
        guard files.isWritableFile(atPath: bundle.deletingLastPathComponent().path), files.isWritableFile(atPath: bundle.path) else {
            return "Your account may not change the folder Vision is in, so it cannot replace itself."
        }
        return nil
    }

    /// Asked of the file system itself: a URL's `volumeIsReadOnly` says no for some volumes mounted read-only.
    static func onReadOnlyVolume(_ url: URL) -> Bool {
        var volume = statfs()
        return statfs(url.path, &volume) == 0 && volume.f_flags & UInt32(MNT_RDONLY) != 0
    }

    // MARK: Unpacking and checking

    /// Unpacks the zip into a new private folder on the installed app's volume, so the swap is a rename, and checks
    /// what came out. Nothing stays behind when it is refused.
    func stage(_ zip: URL, version: String, running: SemVer) throws -> StagedUpdate {
        let files = FileManager.default
        let folder = target.deletingLastPathComponent().appendingPathComponent(Self.folderPrefix + UUID().uuidString)
        let unpacked = folder.appendingPathComponent("unpacked")
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try Data().write(to: folder.appendingPathComponent(Self.mark))
            try files.createDirectory(at: unpacked, withIntermediateDirectories: false)
        } catch {
            try? files.removeItem(at: folder)
            throw UpdateFailure.noFolder
        }
        let staged = StagedUpdate(version: version, folder: folder, app: unpacked.appendingPathComponent("Vision.app"))
        do {
            let ditto = Process()
            ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            ditto.arguments = ["-x", "-k", zip.path, unpacked.path]
            ditto.standardOutput = FileHandle.nullDevice
            ditto.standardError = FileHandle.nullDevice
            do { try ditto.run() } catch { throw UpdateFailure.unpack }
            ditto.waitUntilExit()
            guard ditto.terminationStatus == 0 else { throw UpdateFailure.unpack }
            try verify(staged, running: running)
        } catch {
            try? files.removeItem(at: folder)
            throw error
        }
        return staged
    }

    /// The signature, the identifier and the version of an unpacked app. Run again just before the swap.
    func verify(_ staged: StagedUpdate, running: SemVer) throws {
        // A link in the app's place would lead the check, and the swap, somewhere else.
        guard (try? FileManager.default.attributesOfItem(atPath: staged.app.path))?[.type] as? FileAttributeType == .typeDirectory else {
            throw UpdateFailure.notVision
        }
        try signature.check(staged.app)
        let plist = staged.app.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == identifier else { throw UpdateFailure.notVision }
        guard let found = (info["CFBundleShortVersionString"] as? String).flatMap(SemVer.init),
              found == SemVer(staged.version), found > running else { throw UpdateFailure.wrongVersion }
    }

    // MARK: The swap

    /// Waits for Vision and its core to quit, moves the installed app aside, renames the new one into its place and
    /// opens it. If the rename fails the old one goes back and is opened instead. Everything arrives as an argument;
    /// nothing is ever written into this text.
    static let script = """
    #!/bin/sh
    app_pid=$1 core_pid=$2 app=$3 new=$4 folder=$5 opener=$6 limit=$7
    old="$folder/old.app"

    ticks=0
    while kill -0 "$app_pid" 2>/dev/null; do
        # Vision is still running: touch nothing.
        [ "$ticks" -lt "$limit" ] || exit 1
        ticks=$((ticks + 1))
        /bin/sleep 0.2
    done
    # The core lets go of the data folder a moment after the app does.
    ticks=0
    while [ "$core_pid" -gt 0 ] && kill -0 "$core_pid" 2>/dev/null && [ "$ticks" -lt "$limit" ]; do
        ticks=$((ticks + 1))
        /bin/sleep 0.2
    done

    back() {
        "$opener" "$app"
        exit 1
    }
    [ -d "$new" ] || back
    /bin/mv "$app" "$old" || back
    if [ ! -e "$app" ] && /bin/mv "$new" "$app"; then
        # The old one is kept if the new one would not open.
        "$opener" "$app" || exit 1
        case "$folder" in */.vision-update-*) /bin/rm -rf "$folder" ;; esac
    else
        [ -e "$app" ] || /bin/mv "$old" "$app"
        back
    fi

    """

    /// Starts the script in a session of its own, so it lives on after Vision. It inherits no open files: holding the
    /// core's input open would keep the core from ever seeing Vision go. Returns its process id.
    @discardableResult
    func startSwap(_ staged: StagedUpdate, appPID: Int32, corePID: Int32, limit: Int = 300) throws -> pid_t {
        let script = staged.folder.appendingPathComponent("swap.sh")
        do {
            try Data(Self.script.utf8).write(to: script)
            // The age of a left-behind folder counts from here.
            try FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: staged.folder.path)
        } catch {
            throw UpdateFailure.noHelper
        }
        let arguments = ["/bin/sh", script.path, "\(appPID)", "\(corePID)", target.path, staged.app.path, staged.folder.path, opener, "\(limit)"]

        var attributes: posix_spawnattr_t?
        var actions: posix_spawn_file_actions_t?
        posix_spawnattr_init(&attributes)
        posix_spawn_file_actions_init(&actions)
        defer {
            posix_spawnattr_destroy(&attributes)
            posix_spawn_file_actions_destroy(&actions)
        }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        // `open` hands its environment on to the app, so the new Vision gets the one this Vision was started with.
        let variables = ProcessInfo.processInfo.environment.map { "\($0.key)=\($0.value)" }
        let argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = variables.map { strdup($0) } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var pid: pid_t = 0
        guard posix_spawn(&pid, "/bin/sh", &actions, &attributes, argv, envp) == 0 else { throw UpdateFailure.noHelper }
        return pid
    }

    // MARK: Leftovers

    /// Removes what earlier installs left behind, a day or more ago: private folders beside the app (with any app
    /// moved aside into them) and zips of versions no newer than the running one. Nothing else is touched.
    func removeLeftovers(running: SemVer, now: Date = .now) {
        let files = FileManager.default
        func old(_ url: URL, _ type: FileAttributeType) -> Bool {
            guard let attributes = try? files.attributesOfItem(atPath: url.path),
                  attributes[.type] as? FileAttributeType == type,
                  attributes[.ownerAccountID] as? NSNumber == NSNumber(value: getuid()),
                  let changed = attributes[.modificationDate] as? Date else { return false }
            return now.timeIntervalSince(changed) > 24 * 60 * 60
        }
        let beside = target.deletingLastPathComponent()
        for name in (try? files.contentsOfDirectory(atPath: beside.path)) ?? [] {
            guard name.hasPrefix(Self.folderPrefix), UUID(uuidString: String(name.dropFirst(Self.folderPrefix.count))) != nil else { continue }
            let folder = beside.appendingPathComponent(name)
            if old(folder, .typeDirectory), files.fileExists(atPath: folder.appendingPathComponent(Self.mark).path) {
                try? files.removeItem(at: folder)
            }
        }
        for name in (try? files.contentsOfDirectory(atPath: downloads.path)) ?? [] {
            guard let match = name.wholeMatch(of: /Vision-(\d+\.\d+\.\d+)-arm64( \d+)?\.zip(\.[0-9A-F]{8}\.download)?/),
                  let version = SemVer(String(match.1)) else { continue }
            let file = downloads.appendingPathComponent(name)
            // A newer one is kept for the next try; a half-fetched one is of no use to anybody.
            if old(file, .typeRegular), match.3 != nil || version <= running { try? files.removeItem(at: file) }
        }
    }
}
