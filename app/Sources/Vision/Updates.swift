import CryptoKit
import Foundation

// Asking GitHub whether there is a newer Vision, and fetching it. It lives in the app and not in the core: the app knows
// its own version and whether it is a released build, and the answer must show when the core is not running.
//
// Nothing about the engineer goes out: the requests are plain GETs with a generic User-Agent, no cookies, no
// identifiers. Everything here is off the main actor and takes its server as a value, so a stand-in can answer.

/// A semantic version, ordered as semver.org says: numbers as numbers, and a pre-release before its release.
struct SemVer: Comparable, Sendable, CustomStringConvertible {
    let numbers: [Int]
    let pre: [String]

    init?(_ text: String) {
        guard let match = text.wholeMatch(of: /v?(\d{1,9})\.(\d{1,9})\.(\d{1,9})(?:-([0-9A-Za-z.\-]+))?(?:\+[0-9A-Za-z.\-]+)?/),
              let major = Int(match.1), let minor = Int(match.2), let patch = Int(match.3) else { return nil }
        numbers = [major, minor, patch]
        pre = match.4.map { $0.split(separator: ".", omittingEmptySubsequences: false).map(String.init) } ?? []
    }

    var description: String {
        numbers.map(String.init).joined(separator: ".") + (pre.isEmpty ? "" : "-" + pre.joined(separator: "."))
    }

    static func < (a: SemVer, b: SemVer) -> Bool {
        for (x, y) in zip(a.numbers, b.numbers) where x != y { return x < y }
        if a.pre.isEmpty || b.pre.isEmpty { return !a.pre.isEmpty && b.pre.isEmpty }
        for (x, y) in zip(a.pre, b.pre) where x != y {
            switch (Int(x), Int(y)) {
            case let (m?, n?): return m < n
            case (_?, nil): return true
            case (nil, _?): return false
            default: return x < y
            }
        }
        return a.pre.count < b.pre.count
    }
}

/// A newer release, with what it takes to fetch it.
struct Release: Codable, Equatable, Sendable {
    var version: String
    /// The release's body up to GitHub's own links.
    var notes: String
    var dmgName: String
    var dmg: URL
    var sums: URL
    /// The same app as a zip, which Vision can put into place itself. Without one there is only the disk image.
    var zip: URL?

    /// Named from the version, like the disk image.
    var zipName: String { "Vision-\(version)-arm64.zip" }
}

/// Why a check or a download failed, as one sentence for the engineer.
struct UpdateFailure: LocalizedError, Equatable, Sendable {
    let sentence: String
    var errorDescription: String? { sentence }

    static let offline = UpdateFailure(sentence: "Could not reach GitHub; check your connection.")
    static let limited = UpdateFailure(sentence: "GitHub is limiting requests from this network right now.")
    static let noRelease = UpdateFailure(sentence: "GitHub has no release to offer yet.")
    static let unreadable = UpdateFailure(sentence: "GitHub's answer could not be read.")
    static func status(_ code: Int) -> UpdateFailure { UpdateFailure(sentence: "GitHub answered with an error (\(code)).") }
    static func incomplete(_ version: String) -> UpdateFailure { UpdateFailure(sentence: "Vision \(version) is out, but its disk image is not published yet.") }
    static let mismatch = UpdateFailure(sentence: "The download did not match the release's checksum, so Vision deleted it.")
    static let unlisted = UpdateFailure(sentence: "The release's checksum list does not name the disk image, so nothing was downloaded.")
    static let unlistedZip = UpdateFailure(sentence: "The release's checksum list does not name the new version, so nothing was downloaded.")
}

/// Where releases are asked for. The default is GitHub; a test puts a stand-in on this computer here.
struct UpdateSource: Sendable {
    var api = URL(string: "https://api.github.com")!
    var repository = "idalavye/vision"

    static let gitHub = UpdateSource()

    /// Files are only fetched over https from GitHub, or from this computer when the stand-in is.
    func trusts(_ url: URL) -> Bool {
        if Self.isThisComputer(api) { return Self.isThisComputer(url) }
        return url.scheme == "https" && url.host() == "github.com"
    }

    static func isThisComputer(_ url: URL) -> Bool { url.scheme == "http" && url.host() == "127.0.0.1" }

    /// No cookies, no cache, and nothing that says who or where you are beyond what any request does.
    static func session(delegate: URLSessionDelegate? = nil) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        // The system would otherwise send your languages.
        configuration.httpAdditionalHeaders = ["User-Agent": "Vision", "Accept-Language": "en"]
        configuration.timeoutIntervalForRequest = 30
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    private func fetch(_ url: URL, accept: String? = nil) async throws -> Data {
        let session = Self.session()
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        if let accept { request.setValue(accept, forHTTPHeaderField: "Accept") }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw UpdateFailure.offline
        }
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return data
        case 403, 429: throw UpdateFailure.limited
        case 404: throw UpdateFailure.noRelease
        case let code: throw UpdateFailure.status(code ?? 0)
        }
    }

    /// The latest release when it is newer than `current`, or nil when it is not. Pre-releases are never offered.
    func newer(than current: SemVer) async throws -> Release? {
        struct Answer: Decodable {
            struct Asset: Decodable {
                let name: String
                let browser_download_url: URL
            }
            let tag_name: String
            let draft: Bool?
            let prerelease: Bool?
            let body: String?
            let assets: [Asset]
        }
        let data = try await fetch(api.appending(path: "repos/\(repository)/releases/latest"), accept: "application/vnd.github+json")
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data), let version = SemVer(answer.tag_name) else { throw UpdateFailure.unreadable }
        guard answer.draft != true, answer.prerelease != true, version.pre.isEmpty, version > current else { return nil }
        // Named from the parsed version, so nothing the server says becomes a file name.
        let name = "Vision-\(version)-arm64.dmg"
        func asset(_ name: String) -> URL? { answer.assets.first { $0.name == name }.map(\.browser_download_url).flatMap { trusts($0) ? $0 : nil } }
        guard let dmg = asset(name), let sums = asset("SHA256SUMS.txt") else { throw UpdateFailure.incomplete(version.description) }
        return Release(version: version.description, notes: Self.notes(from: answer.body ?? ""), dmgName: name, dmg: dmg, sums: sums, zip: asset("Vision-\(version)-arm64.zip"))
    }

    /// The release's own lines: GitHub appends its "Full Changelog" link and list of pull requests after them.
    static func notes(from body: String) -> String {
        let lines = body.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        let own = lines.prefix { line in
            !["**Full Changelog**", "## What's Changed", "## New Contributors", "<!--"].contains { line.hasPrefix($0) }
        }
        return String(own.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines).prefix(4000))
    }

    // MARK: Download

    /// Fetches the disk image into `folder` and checks it against the release's SHA256SUMS.txt. A file that does not
    /// match is deleted. `progress` runs from 0 to 1.
    func download(_ release: Release, into folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        var (target, fresh) = try await checked(release.dmgName, from: release.dmg, sums: release.sums, into: folder, unlisted: .unlisted, progress: progress)
        if fresh { Self.quarantine(&target, from: release.dmg) }
        return target
    }

    /// The zip, checked the same way. It is not quarantined: the mark would pass to the app inside it and macOS would
    /// ask about it on opening. Vision checks that app's signature and notarization itself (UpdateInstall.swift).
    func downloadZip(_ release: Release, into folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        guard let zip = release.zip else { throw UpdateFailure.unreadable }
        return try await checked(release.zipName, from: zip, sums: release.sums, into: folder, unlisted: .unlistedZip, progress: progress).file
    }

    /// `fresh`: fetched now, not found already whole in the folder.
    private func checked(_ name: String, from url: URL, sums: URL, into folder: URL, unlisted: UpdateFailure, progress: @escaping @Sendable (Double) -> Void) async throws -> (file: URL, fresh: Bool) {
        guard trusts(url), trusts(sums) else { throw UpdateFailure.unreadable }
        let list = String(decoding: try await fetch(sums), as: UTF8.self)
        let expected = list.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count == 2, parts[1].drop(while: { $0 == "*" }) == name[...] else { return nil }
            return parts[0].lowercased()
        }.first
        guard let expected else { throw unlisted }

        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        var target = folder.appendingPathComponent(name)
        // Fetched before and still whole: there is nothing to fetch again.
        if (try? Self.sha256(of: target)) == expected { return (target, false) }

        let partial = folder.appendingPathComponent("\(name).\(UUID().uuidString.prefix(8)).download")
        defer { try? files.removeItem(at: partial) }
        try await FileFetch(to: partial, progress: progress).run(url)
        guard try Self.sha256(of: partial) == expected else { throw UpdateFailure.mismatch }

        // A file of that name that is not this one stays as it is.
        var copy = 2
        while files.fileExists(atPath: target.path) {
            target = folder.appendingPathComponent("\((name as NSString).deletingPathExtension) \(copy).\((name as NSString).pathExtension)")
            copy += 1
        }
        try files.moveItem(at: partial, to: target)
        return (target, true)
    }

    /// Marked as a browser marks what it downloads, so Gatekeeper checks the signature and notarization on opening.
    /// The checksum only says the file arrived as published.
    private static func quarantine(_ file: inout URL, from source: URL) {
        var values = URLResourceValues()
        values.quarantineProperties = ["LSQuarantineAgentName": "Vision", "LSQuarantineType": "LSQuarantineTypeOtherDownload", "LSQuarantineDataURL": source]
        try? file.setResourceValues(values)
    }

    static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// One file to disk, with progress and cancellation. The async `download(for:)` does not report progress.
private final class FileFetch: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let progress: @Sendable (Double) -> Void
    private var continuation: CheckedContinuation<Void, any Error>?
    private var failure: (any Error)?
    private var percent = -1

    init(to destination: URL, progress: @escaping @Sendable (Double) -> Void) {
        self.destination = destination
        self.progress = progress
    }

    func run(_ url: URL) async throws {
        let session = UpdateSource.session(delegate: self)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: url)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    // The session calls these one at a time, on its own queue.

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let now = Int(totalBytesWritten * 100 / totalBytesExpectedToWrite)
        guard now != percent else { return }
        percent = now
        progress(Double(now) / 100)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            failure = UpdateFailure.status(code)
            return
        }
        // The file is gone once this returns.
        do { try FileManager.default.moveItem(at: location, to: destination) } catch { failure = error }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if let error = failure ?? error.map({ _ in UpdateFailure.offline }) {
            continuation?.resume(throwing: error)
        } else {
            continuation?.resume()
        }
        continuation = nil
    }
}
