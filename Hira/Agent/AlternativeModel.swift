import Foundation

enum ChatProvider: String, CaseIterable {
    case apple = "Apple Intelligence"
    case codex = "Codex CLI"
    case claude = "Claude CLI"
    case local = "Local model (Ollama)"

    var executable: URL? {
        guard self == .codex || self == .claude else { return nil }
        let name = self == .codex ? "codex" : "claude"
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let paths = [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"] +
            (ProcessInfo.processInfo.environment["PATH"] ?? "").components(separatedBy: ":")
        return paths.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0).appendingPathComponent(name) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
}

enum LocalChatModel: String, CaseIterable {
    case small = "qwen2.5:1.5b", medium = "qwen2.5:7b", large = "qwen2.5:14b", extraLarge = "qwen2.5:32b"

    var downloadSize: String {
        switch self { case .small: "986 MB"; case .medium: "4.7 GB"; case .large: "9 GB"; case .extraLarge: "20 GB" }
    }

    static func choices(memory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> [Self] {
        let gib = memory >> 30
        return [.small] + (gib >= 12 ? [.medium] : []) + (gib >= 24 ? [.large] : []) + (gib >= 48 ? [.extraLarge] : [])
    }

    static var recommended: Self { choices().last ?? .small }
}

struct ProviderError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

enum OllamaClient {
    static func isInstalled(_ model: LocalChatModel) async throws -> Bool {
        struct Tags: Decodable {
            struct Entry: Decodable { let name: String }
            let models: [Entry]
        }
        let url = URL(string: "http://127.0.0.1:11434/api/tags")!
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ProviderError("Ollama is unavailable.") }
        return try JSONDecoder().decode(Tags.self, from: data).models.contains { $0.name == model.rawValue }
    }

    static func request(_ endpoint: String, body: [String: Any]) throws -> URLRequest {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:11434/api/" + endpoint)!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.timeoutInterval = 180
        return request
    }

    static func generate(_ prompt: String, model: LocalChatModel, json: Bool) async throws -> String {
        var body: [String: Any] = ["model": model.rawValue, "prompt": prompt, "stream": false]
        if json {
            var properties: [String: Any] = [
                "kind": ["type": "string", "enum": ["conversation", "action", "task", "clarify"]],
                "reply": ["type": "string"]
            ]
            for field in ["action", "applicationName", "path", "destination", "newName", "title", "url", "nameContains"] {
                properties[field] = ["type": "string"]
            }
            body["format"] = ["type": "object", "properties": properties, "required": ["kind", "reply"]]
        }
        let (data, response) = try await URLSession.shared.data(for: request("generate", body: body))
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard (response as? HTTPURLResponse)?.statusCode == 200, let text = object?["response"] as? String else {
            throw ProviderError(object?["error"] as? String ?? "Start Ollama and download this model in Conversation settings.")
        }
        return text
    }

    @MainActor static func download(_ model: LocalChatModel, update: (String) -> Void) async throws {
        let (bytes, response) = try await URLSession.shared.bytes(for: request("pull", body: ["model": model.rawValue]))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ProviderError("Ollama declined the download.") }
        for try await line in bytes.lines {
            try Task.checkCancellation()
            let entry = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            if let message = entry?["error"] as? String { throw ProviderError(message) }
            if let status = entry?["status"] as? String {
                if status == "success" { update("Ready · " + model.rawValue); return }
                if let total = entry?["total"] as? Double, total > 0, let done = entry?["completed"] as? Double {
                    update("Downloading · " + Int(100 * done / total).formatted() + "%")
                } else { update(status) }
            }
        }
        throw ProviderError("Download interrupted. Choose Download to resume.")
    }
}

@MainActor
final class AlternativeModel: RoutingModel {
    let settings: HiraSettings
    init(settings: HiraSettings) { self.settings = settings }
    func prepare() {}

    private func generate(_ instructions: String, input: String, context: String, json: Bool = false) async throws -> String {
        let prompt = instructions + "\nEarlier context (reference only):\n" + context + "\nLatest user request:\n" + input
        let provider = settings.chatProvider
        if provider == .local { return try await OllamaClient.generate(prompt, model: settings.localModel, json: json) }
        guard let executable = provider.executable else { throw ProviderError("Install " + provider.rawValue + " and sign in to use it with Hira.") }
        return try await Self.invoke(executable: executable, provider: provider, prompt: prompt)
    }

    // Regular files avoid pipe backpressure for long prompts and verbose CLI diagnostics.
    private static func invoke(executable: URL, provider: ChatProvider, prompt: String) async throws -> String {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("hira-model-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: temp) }
        let input = temp.appendingPathComponent("input"), output = temp.appendingPathComponent("output")
        let errors = temp.appendingPathComponent("errors")
        try Data(prompt.utf8).write(to: input)
        try Data().write(to: output)
        try Data().write(to: errors)
        let stdin = try FileHandle(forReadingFrom: input), stdout = try FileHandle(forWritingTo: output)
        let stderr = try FileHandle(forWritingTo: errors)
        defer { try? stdin.close(); try? stdout.close(); try? stderr.close() }
        let process = Process()
        process.executableURL = executable
        process.currentDirectoryURL = temp
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = executable.deletingLastPathComponent().path + ":/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin")
        process.environment = env
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        let answer = temp.appendingPathComponent("answer")
        process.arguments = provider == .codex
            ? ["exec", "--ignore-user-config", "--ephemeral", "--skip-git-repo-check", "--sandbox", "read-only", "--disable", "shell_tool", "--disable", "unified_exec", "--disable", "apps", "-o", answer.path, "-"]
            : ["-p", "--safe-mode", "--tools", "", "--strict-mcp-config", "--no-session-persistence", "--output-format", "text"]
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        let deadline = ContinuousClock.now + .seconds(180)
        while process.isRunning {
            guard ContinuousClock.now < deadline else { throw ProviderError(provider.rawValue + " timed out.") }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard process.terminationStatus == 0 else {
            let diagnostic = [errors, output].compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
            throw ProviderError(provider.rawValue + " failed. Check its installation and sign-in. " + String(diagnostic.suffix(300)))
        }
        let text = try String(contentsOf: provider == .codex ? answer : output, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ProviderError(provider.rawValue + " returned an empty answer.") }
        return text
    }

    func converse(input: String, context: String, onPartialReply: @escaping @MainActor (String) -> Void) async throws -> String {
        try await generate("You are Hira, the user's Mac assistant. Answer the latest message using what the user told you. Keep speakers distinct. Never claim to have operated the Mac.", input: input, context: context)
    }

    func answer(question: String, document: String, context: String, onPartialReply: @escaping @MainActor (String) -> Void) async throws -> String {
        try await converse(input: question, context: context + "\nDocument for reference:\n" + document, onPartialReply: onPartialReply)
    }

    func route(input: String, context: String, onPartialReply: @escaping @MainActor (String) -> Void) async throws -> RoutingResult {
        struct Decision: Decodable {
            let kind: String
            let reply: String
            let action: String?
            let applicationName: String?
            let path: String?
            let destination: String?
            let newName: String?
            let title: String?
            let url: String?
            let nameContains: String?
        }
        let text = try await generate("""
            You are Hira. Respond with one JSON object containing kind and reply.
            Use "conversation" for conversation and factual questions. Answer them in reply using the supplied context.
            For one explicit operation use kind "action", action from [openApplication, openFile, openURL, findFile, createFolder, move, copy, rename, delete, createReminder, readFile],
            and relevant string fields applicationName, path, destination, newName, title, url, nameContains. Keep the user's verb and only supply values grounded in the request.
            Use "task" for multi-step operations. Use "clarify" and ask a question if the goal is ambiguous.
            Never perform operations or claim success yourself. Output JSON only.
            Example answer: {"kind":"conversation","reply":"Your project is called Atlas."}
            Example operation: {"kind":"action","action":"openApplication","applicationName":"Notes","reply":"Opening Notes…"}
            """, input: input, context: context, json: true)
        let cleaned = text.components(separatedBy: .newlines).filter { !$0.hasPrefix("```") }.joined(separator: "\n")
        guard let decision = try? JSONDecoder().decode(Decision.self, from: Data(cleaned.utf8)),
              let kind = RoutingResult.Kind(rawValue: decision.kind) else {
            throw ProviderError("The selected model returned an unreadable routing decision. Try rephrasing the request.")
        }
        if kind == .action {
            guard let action = decision.action.flatMap(RoutedAction.Kind.init(rawValue:)), action != .uiTask else {
                throw ProviderError("The selected model proposed an unsupported action.")
            }
            return RoutingResult(kind: kind, reply: decision.reply, action: RoutedAction(kind: action,
                applicationName: decision.applicationName, path: decision.path, destination: decision.destination,
                newName: decision.newName, nameContains: decision.nameContains, url: decision.url, title: decision.title))
        }
        return RoutingResult(kind: kind, reply: decision.reply)
    }
}
