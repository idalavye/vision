import Foundation

/// A JSON-RPC parameter value.
enum JSON: Encodable, Sendable, ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral {
    case string(String), bool(Bool), int(Int)
    indirect case array([JSON]), object([String: JSON])

    init(stringLiteral value: String) { self = .string(value) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(integerLiteral value: Int) { self = .int(value) }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}

struct CoreError: LocalizedError, Sendable {
    let message: String
    var errorDescription: String? { message }
}

private struct Request: Encodable {
    let jsonrpc = "2.0"
    let id: Int
    let method: String
    let params: [String: JSON]
}

private struct Reply<Result: Decodable>: Decodable {
    struct Failure: Decodable { let message: String }
    let result: Result?
    let error: Failure?
}

/// Runs vision-core as a child process and talks JSON-RPC to it, one JSON object per line.
final class CoreClient: @unchecked Sendable {
    private let process = Process()
    private let input: FileHandle
    private let queue = DispatchQueue(label: "vision.core.rpc")
    private var pending: [Int: CheckedContinuation<Data, any Error>] = [:]
    private var nextID = 1
    private var buffer = Data()
    private let onNotification: @Sendable (String, Data) -> Void

    /// `onNotification` receives the method name and the whole line of each server notification, on a background queue.
    init(node: URL, script: URL, onNotification: @escaping @Sendable (String, Data) -> Void) throws {
        self.onNotification = onNotification
        let stdin = Pipe()
        let stdout = Pipe()
        input = stdin.fileHandleForWriting
        process.executableURL = node
        process.arguments = [script.path]
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.standardError
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self, !data.isEmpty else { return }
            self.queue.async { self.ingest(data) }
        }
        process.terminationHandler = { [weak self] _ in
            guard let self else { return }
            self.queue.async { self.failAll("Vision's core stopped running.") }
        }
        try process.run()
    }

    /// For the updater, which waits for the core to be gone before the new Vision starts one.
    var processID: Int32 { process.isRunning ? process.processIdentifier : 0 }

    deinit {
        try? input.close()
        if process.isRunning { process.terminate() }
    }

    private func ingest(_ data: Data) {
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<newline)
            buffer.removeSubrange(buffer.startIndex...newline)
            guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            if let id = object["id"] as? Int, let continuation = pending.removeValue(forKey: id) {
                continuation.resume(returning: line)
            } else if let method = object["method"] as? String {
                onNotification(method, line)
            }
        }
    }

    private func failAll(_ message: String) {
        for continuation in pending.values { continuation.resume(throwing: CoreError(message: message)) }
        pending.removeAll()
    }

    func call<Result: Decodable & Sendable>(_ method: String, _ params: [String: JSON] = [:], as type: Result.Type = Result.self) async throws -> Result {
        let line: Data = try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard self.process.isRunning else {
                    continuation.resume(throwing: CoreError(message: "Vision's core is not running."))
                    return
                }
                let id = self.nextID
                self.nextID += 1
                self.pending[id] = continuation
                do {
                    var data = try JSONEncoder().encode(Request(id: id, method: method, params: params))
                    data.append(0x0A)
                    try self.input.write(contentsOf: data)
                } catch {
                    self.pending.removeValue(forKey: id)?.resume(throwing: error)
                }
            }
        }
        let reply = try JSONDecoder().decode(Reply<Result>.self, from: line)
        if let failure = reply.error { throw CoreError(message: failure.message) }
        guard let result = reply.result else { throw CoreError(message: "The core sent no result for \(method).") }
        return result
    }
}

/// Finds Node and the built core. A released Vision.app carries both inside its bundle; a development build finds
/// Node on this Mac and the core in the repository it was built from.
enum CoreLocator {
    /// `Contents/Helpers/node`, in a packaged app.
    private static var bundledNode: URL? {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/node")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    /// `Contents/Resources/core/dist/main.js`, in a packaged app.
    private static var bundledScript: URL? {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("core/dist/main.js") else { return nil }
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static func node() -> URL? {
        let files = FileManager.default
        if let path = ProcessInfo.processInfo.environment["VISION_NODE"], files.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        if let bundledNode { return bundledNode }
        // A GUI process does not inherit the shell's PATH, so ask an interactive login shell (this also finds nvm).
        let shell = Process()
        let output = Pipe()
        shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
        shell.arguments = ["-ilc", "command -v node"]
        shell.standardOutput = output
        shell.standardError = FileHandle.nullDevice
        if (try? shell.run()) != nil {
            let data = output.fileHandleForReading.readDataToEndOfFile()
            shell.waitUntilExit()
            let path = String(decoding: data, as: UTF8.self).split(separator: "\n").last.map { $0.trimmingCharacters(in: .whitespaces) }
            if let path, files.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
        }
        return ["/opt/homebrew/bin/node", "/usr/local/bin/node"].first(where: files.isExecutableFile(atPath:)).map(URL.init(fileURLWithPath:))
    }

    static func script(sourceFile: String = #filePath) -> URL? {
        let files = FileManager.default
        if let path = ProcessInfo.processInfo.environment["VISION_CORE"], files.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        if let bundledScript { return bundledScript }
        // app/Sources/Vision/CoreClient.swift → repo root → core/dist/main.js
        let root = URL(fileURLWithPath: sourceFile).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = root.appendingPathComponent("core/dist/main.js")
        return files.fileExists(atPath: script.path) ? script : nil
    }
}
