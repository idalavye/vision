import Foundation
import Security

/// What Vision remembers on this Mac. Settings live in `~/.vision/config.json`, beside the core's data; keys go to the
/// Keychain and nowhere else. In snapshot mode nothing touches the disk, so a render never reads or writes your real
/// settings.
@MainActor
enum Settings {
    static var ephemeral = false
    private static var secrets: [String: String] = [:]
    private static var cache: [String: Any]?
    nonisolated private static let service = "local.vision.app"

    /// Vision's folder: `~/.vision`, or wherever `VISION_DATA_DIR` points. The core uses the same rule.
    static var folder: URL {
        if let path = ProcessInfo.processInfo.environment["VISION_DATA_DIR"], !path.isEmpty { return URL(fileURLWithPath: path) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".vision")
    }

    private static var file: URL { folder.appendingPathComponent("config.json") }

    private static func load() -> [String: Any] {
        if let cache { return cache }
        var root: [String: Any] = [:]
        if ephemeral {
            // Nothing on disk.
        } else if let data = try? Data(contentsOf: file), let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            root = saved
        } else if !FileManager.default.fileExists(atPath: file.path) {
            root = importedFromDefaults()
            if !root.isEmpty { save(root) }
        }
        cache = root
        return root
    }

    private static func save(_ root: [String: Any]) {
        cache = root
        guard !ephemeral else { return }
        let files = FileManager.default
        try? files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: file, options: .atomic)
        try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    /// Earlier builds kept settings in the app's preferences. Carry them over once, the first time there is no file.
    private static func importedFromDefaults() -> [String: Any] {
        let old = UserDefaults.standard
        var root: [String: Any] = [:]
        for key in ["onboarded", "notch.enabled"] {
            if let value = old.string(forKey: key) { root = setting(root, key.split(separator: ".").map(String.init), value == "1") }
        }
        if let active = old.string(forKey: "ai.active") { root = setting(root, ["ai", "active"], active) }
        for provider in ["anthropic", "custom", "local"] {
            for field in ["address", "model", "keyTail"] {
                if let value = old.string(forKey: "ai.\(provider).\(field)") { root = setting(root, ["ai", "providers", provider, field], value) }
            }
        }
        return root
    }

    private static func value(_ key: String) -> Any? {
        var node: Any? = load()
        for part in key.split(separator: ".") { node = (node as? [String: Any])?[String(part)] }
        return node
    }

    /// `tree` with the value at `path` replaced, or removed when `value` is nil.
    private static func setting(_ tree: [String: Any], _ path: [String], _ value: Any?) -> [String: Any] {
        var tree = tree
        guard let head = path.first else { return tree }
        if path.count == 1 {
            tree[head] = value
        } else {
            let child = setting(tree[head] as? [String: Any] ?? [:], Array(path.dropFirst()), value)
            tree[head] = child.isEmpty ? nil : child
        }
        return tree
    }

    static func string(_ key: String) -> String? { value(key) as? String }

    static func set(_ value: String?, for key: String) {
        save(setting(load(), key.split(separator: ".").map(String.init), value))
    }

    static func flag(_ key: String, default fallback: Bool = false) -> Bool { value(key) as? Bool ?? fallback }

    static func setFlag(_ value: Bool, for key: String) {
        save(setting(load(), key.split(separator: ".").map(String.init), value))
    }

    // MARK: Keys

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    static func secret(_ account: String) -> String? {
        if ephemeral { return secrets[account] }
        return keychainRead(account)
    }

    /// The same read off the main thread: macOS may stop on a Keychain prompt, and the window must keep drawing meanwhile.
    static func secretInBackground(_ account: String) async -> String? {
        if ephemeral { return secrets[account] }
        return await Task.detached(priority: .userInitiated) { keychainRead(account) }.value
    }

    nonisolated private static func keychainRead(_ account: String) -> String? {
        let request: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account,
            kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Saves a key, or removes it when `value` is nil. Returns false when the Keychain refused.
    @discardableResult
    static func setSecret(_ value: String?, for account: String) -> Bool {
        if ephemeral {
            secrets[account] = value
            return true
        }
        guard let value else {
            let status = SecItemDelete(query(account) as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let data = Data(value.utf8)
        let update = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return true }
        guard update == errSecItemNotFound else { return false }
        var item = query(account)
        item[kSecValueData as String] = data
        item[kSecAttrLabel as String] = "Vision AI key"
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}

/// An AI provider row. Only the two OpenAI-compatible kinds are wired up; the hosted ones are listed as not yet available.
struct AIProvider: Identifiable, Hashable {
    let id: String
    let name: String
    let hint: String
    var available = true
    /// False when the service has one fixed address, as Anthropic does.
    var needsAddress = true
    var needsKey = false
    var keyPlaceholder = "Bearer token (if it needs one)"
    /// Where a key is created.
    var keyURL: URL?
    var addressLabel = "Endpoint address"
    var addressPlaceholder = ""
    var addressHint = ""
    var defaultAddress = ""

    /// The ones that work come first; the rest follow until each is wired up.
    static let all: [AIProvider] = [
        AIProvider(
            id: "anthropic", name: "Anthropic", hint: "Claude models with your API key.",
            needsAddress: false, needsKey: true, keyPlaceholder: "sk-ant-…",
            keyURL: URL(string: "https://console.anthropic.com/settings/keys")
        ),
        AIProvider(
            id: "custom", name: "Custom endpoint", hint: "Any OpenAI-compatible address, such as a company gateway.",
            addressPlaceholder: "https://gateway.example.com/v1", addressHint: "Needs https://, except for this computer."
        ),
        AIProvider(
            id: "local", name: "Local server", hint: "Ollama or LM Studio on this computer.",
            addressLabel: "Server address", addressPlaceholder: "http://localhost:11434",
            addressHint: "This computer only, so http:// is fine.", defaultAddress: "http://localhost:11434"
        ),
        AIProvider(id: "openai", name: "OpenAI", hint: "GPT models", available: false),
        AIProvider(id: "openrouter", name: "OpenRouter", hint: "Many models behind one key", available: false),
        AIProvider(id: "gemini", name: "Google Gemini", hint: "Gemini models", available: false),
    ]

    static func named(_ id: String) -> AIProvider? { all.first { $0.id == id } }

    @MainActor var address: String { Settings.string("ai.providers.\(id).address") ?? "" }
    @MainActor var model: String { Settings.string("ai.providers.\(id).model") ?? "" }
    @MainActor var key: String? { Settings.secret("ai_key:\(id)") }
    /// The last four characters of the saved key behind bullets, never the key itself.
    @MainActor var keyMask: String? { key.map { String(repeating: "•", count: 16) + $0.suffix(4) } }
}
