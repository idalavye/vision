import Foundation

// MARK: - /prompt

/// The prompts of your MCP servers. One chosen is fetched and written into the message box, to read, change and send:
/// nothing reaches the assistant until you send it.
extension SlashMenu {
    @MainActor static func prompts(_ argument: String, _ app: AppModel) -> SlashMenu {
        let typed = argument.prefix { !$0.isWhitespace }
        let rest = argument.dropFirst(typed.count).trimmingCharacters(in: .whitespaces)
        let all = (app.mcp?.servers ?? []).filter { $0.state == "connected" }.flatMap { server in server.prompts.map { (server: server.name, prompt: $0) } }
        var menu = SlashMenu(id: "prompt", sections: [])

        // Named in full: what follows is for its arguments.
        if let found = all.first(where: { "\($0.server):\($0.prompt.name)" == typed }) {
            let id = String(typed)
            let waiting = rest.isEmpty && found.prompt.arguments.contains(where: \.required)
            let row = SlashRow(id: id, title: id, detail: McpPromptArguments.hint(found.prompt), choice: waiting ? .write("/prompt \(id) ") : .fill { app in
                await app.mcpPrompt(server: found.server, found.prompt, rest)
            })
            let note = waiting ? "Type what it needs after the name, then press Return." : "Return puts it in the message box. Nothing is sent."
            menu.sections = [.init(id: "chosen", rows: [row], note: note)]
            return menu
        }

        let rows = all.filter { found in
            argument.lowercased().split(whereSeparator: \.isWhitespace).allSatisfy { "\(found.server):\(found.prompt.name) \(found.prompt.description)".lowercased().contains($0) }
        }.map { found in
            let id = "\(found.server):\(found.prompt.name)"
            let detail = found.prompt.description.isEmpty ? McpPromptArguments.hint(found.prompt) : found.prompt.description
            return SlashRow(id: id, title: id, detail: detail, choice: found.prompt.arguments.isEmpty
                ? .fill { app in await app.mcpPrompt(server: found.server, found.prompt, "") }
                : .write("/prompt \(id) "))
        }
        let note: String? = all.isEmpty ? "No connected MCP server offers a prompt." : rows.isEmpty ? "No prompt matches." : nil
        menu.sections = [.init(id: "prompts", rows: rows, note: note)]
        return menu
    }
}

/// What is typed after a prompt's name, as its arguments.
enum McpPromptArguments {
    /// "file, [tone]": the ones in brackets may be left out.
    static func hint(_ prompt: McpStatus.Prompt) -> String? {
        prompt.arguments.isEmpty ? nil : prompt.arguments.map { $0.required ? $0.name : "[\($0.name)]" }.joined(separator: ", ")
    }

    /// One argument takes all of it. Several are given as `name=value`, or in order with the last taking what is left.
    static func parse(_ text: String, _ arguments: [McpStatus.Argument]) -> [String: String] {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, let first = arguments.first else { return [:] }
        if arguments.count == 1 {
            let named = "\(first.name)="
            return [first.name: text.hasPrefix(named) ? String(text.dropFirst(named.count)) : text]
        }
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let name = { (word: String) in arguments.first { word.hasPrefix("\($0.name)=") }?.name }
        var result: [String: String] = [:]
        if name(words[0]) != nil {
            var current = ""
            for word in words {
                if let next = name(word) {
                    current = next
                    result[current] = String(word.dropFirst(current.count + 1))
                } else {
                    result[current, default: ""] += " \(word)"
                }
            }
        } else {
            for (index, argument) in arguments.enumerated() where index < words.count {
                result[argument.name] = index == arguments.count - 1 ? words[index...].joined(separator: " ") : words[index]
            }
        }
        return result
    }
}

extension AppModel {
    /// The prompt's text, or why there is none.
    func mcpPrompt(server: String, _ prompt: McpStatus.Prompt, _ typed: String) async -> (text: String?, problem: String?) {
        let values = McpPromptArguments.parse(typed, prompt.arguments)
        let missing = prompt.arguments.filter { $0.required && (values[$0.name] ?? "").isEmpty }.map(\.name)
        guard missing.isEmpty else { return (nil, "It needs: \(missing.joined(separator: ", ")).") }
        guard let core else { return (nil, problem ?? "Vision's core is not running.") }
        struct Fetched: Decodable, Sendable { let text: String }
        do {
            let fetched: Fetched = try await core.call("mcp.prompt", ["name": .string(server), "prompt": .string(prompt.name), "arguments": .object(values.mapValues { .string($0) })])
            // Text that starts with a slash would be read as a command.
            return (fetched.text.hasPrefix("/") ? " \(fetched.text)" : fetched.text, nil)
        } catch {
            return (nil, "Couldn't get the prompt. \(error.localizedDescription)")
        }
    }
}
