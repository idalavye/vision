import Foundation

/// `Vision --updates-test <server> --current X.Y.Z [--skipped X.Y.Z] [--download <folder> [--zip]]` runs one check, and
/// with --download one download (the disk image, or with --zip the app that "Install and relaunch" would fetch), against a stand-in server on this computer, prints what came of it as one JSON line and
/// quits before the app starts. scripts/tests/updates.test.mjs drives it. It reads and writes no settings, and it
/// refuses any server that is not on 127.0.0.1.
enum UpdateCommand {
    static func runIfAsked() {
        let arguments = CommandLine.arguments
        func value(_ flag: String) -> String? {
            arguments.firstIndex(of: flag).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        }
        guard arguments.contains("--updates-test") else { return }
        guard let server = value("--updates-test").flatMap(URL.init(string:)), UpdateSource.isThisComputer(server),
              let current = value("--current").flatMap(SemVer.init) else {
            FileHandle.standardError.write(Data("usage: --updates-test http://127.0.0.1:<port> --current X.Y.Z\n".utf8))
            exit(2)
        }
        let skipped = value("--skipped")
        let folder = value("--download").map { URL(fileURLWithPath: $0) }
        let zip = arguments.contains("--zip")
        Task.detached {
            let source = UpdateSource(api: server)
            var report: [String: String] = [:]
            do {
                if let release = try await source.newer(than: current) {
                    report = ["outcome": release.version == skipped ? "skipped" : "update", "version": release.version, "notes": release.notes]
                    if let folder {
                        do {
                            let file = zip
                                ? try await source.downloadZip(release, into: folder) { _ in }
                                : try await source.download(release, into: folder) { _ in }
                            report["file"] = file.path
                        } catch {
                            report["error"] = error.localizedDescription
                        }
                    }
                } else {
                    report = ["outcome": "current"]
                }
            } catch {
                report = ["outcome": "failed", "error": error.localizedDescription]
            }
            let line = (try? JSONSerialization.data(withJSONObject: report, options: .sortedKeys)) ?? Data("{}".utf8)
            FileHandle.standardOutput.write(line + Data("\n".utf8))
            exit(0)
        }
        // Parks the main thread; the task above ends the process.
        dispatchMain()
    }
}
