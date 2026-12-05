import Foundation
import SwiftData

/// A configured MCP server, started as a local process (stdio transport).
@Model
final class MCPServer {
    var name: String
    /// Shell command line, e.g. "uvx duckduckgo-mcp-server". Run through the login shell so PATH matches Terminal.
    var command: String
    var isEnabled: Bool
    var createdAt: Date

    init(name: String, command: String, isEnabled: Bool = true, createdAt: Date = .now) {
        self.name = name
        self.command = command
        self.isEnabled = isEnabled
        self.createdAt = createdAt
    }

    var config: MCPServerConfig { MCPServerConfig(name: name, command: command) }
}

struct MCPServerConfig: Sendable, Hashable {
    let name: String
    let command: String

    struct Preset: Identifiable, Sendable {
        let id: String
        let name: String
        let command: String
        let note: String
    }

    static let presets: [Preset] = [
        Preset(id: "duckduckgo", name: "DuckDuckGo search", command: "uvx duckduckgo-mcp-server",
               note: "Free, no key. Reads DuckDuckGo's web results (unofficial), so it can be rate-limited. Needs uv (brew install uv)."),
        Preset(id: "custom", name: "Custom", command: "", note: "Any MCP server that runs over stdio."),
    ]
}

struct MCPToolInfo: Sendable, Hashable {
    let name: String
    let description: String
    let inputSchema: JSONValue
}

enum MCPError: LocalizedError {
    case notRunning
    case launchFailed(String)
    case timeout(String)
    case server(String)
    case exited(String)

    var errorDescription: String? {
        switch self {
        case .notRunning: "The MCP server is not running."
        case .launchFailed(let detail): "Could not start the MCP server: \(detail)"
        case .timeout(let method): "The MCP server did not answer \(method) in time."
        case .server(let message): "MCP server error: \(message)"
        case .exited(let detail): "The MCP server stopped. \(detail)"
        }
    }
}

/// A minimal MCP client over stdio: newline-delimited JSON-RPC 2.0.
actor MCPStdioClient {
    static let protocolVersion = "2025-06-18"

    let config: MCPServerConfig
    private var process: Process?
    private var stdin: FileHandle?
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var buffer = Data()
    private var stderrTail = ""

    init(config: MCPServerConfig) { self.config = config }

    /// Starts the process and performs the MCP handshake.
    func start() async throws {
        guard process == nil else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-l", "-c", "exec \(config.command)"]
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors

        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self else { return }
            Task { await self.receive(data) }
        }
        errors.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self, !data.isEmpty else { return }
            Task { await self.receiveError(data) }
        }
        process.terminationHandler = { [weak self] _ in
            guard let self else { return }
            Task { await self.processEnded() }
        }
        do {
            try process.run()
        } catch {
            throw MCPError.launchFailed(error.localizedDescription)
        }
        self.process = process
        self.stdin = input.fileHandleForWriting

        // First launch may download the package (uvx/npx), so allow extra time.
        _ = try await request("initialize", params: [
            "protocolVersion": .string(Self.protocolVersion),
            "capabilities": [:],
            "clientInfo": ["name": "OpenSeason", "version": "0.1"],
        ], timeout: 180)
        try send(["jsonrpc": "2.0", "method": "notifications/initialized"])
    }

    func listTools() async throws -> [MCPToolInfo] {
        let result = try await request("tools/list", params: [:], timeout: 60)
        return (result["tools"]?.arrayValue ?? []).compactMap { tool in
            guard let name = tool["name"]?.stringValue else { return nil }
            return MCPToolInfo(
                name: name,
                description: tool["description"]?.stringValue ?? "",
                inputSchema: tool["inputSchema"] ?? ["type": "object", "properties": [:]]
            )
        }
    }

    /// Calls a tool and returns its text content.
    func callTool(_ name: String, arguments: JSONValue) async throws -> (text: String, isError: Bool) {
        let result = try await request("tools/call", params: ["name": .string(name), "arguments": arguments], timeout: 90)
        let text = (result["content"]?.arrayValue ?? []).compactMap { block -> String? in
            block["type"]?.stringValue == "text" ? block["text"]?.stringValue : nil
        }.joined(separator: "\n")
        return (text.isEmpty ? result.jsonString : text, result["isError"]?.boolValue ?? false)
    }

    func stop() {
        process?.terminate()
        process = nil
        stdin = nil
        failAll(MCPError.notRunning)
    }

    // MARK: - JSON-RPC

    private func request(_ method: String, params: JSONValue, timeout: Double) async throws -> JSONValue {
        guard process != nil else { throw MCPError.notRunning }
        let id = nextID
        nextID += 1
        let message: JSONValue = ["jsonrpc": "2.0", "id": .number(Double(id)), "method": .string(method), "params": params]

        return try await withThrowingTaskGroup(of: JSONValue.self) { group in
            group.addTask {
                try await withCheckedThrowingContinuation { continuation in
                    Task { await self.register(id: id, continuation: continuation, message: message) }
                }
            }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout))
                await self.cancel(id: id, error: MCPError.timeout(method))
                throw MCPError.timeout(method)
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw MCPError.timeout(method) }
            return result
        }
    }

    private func register(id: Int, continuation: CheckedContinuation<JSONValue, Error>, message: JSONValue) {
        pending[id] = continuation
        do {
            try send(message)
        } catch {
            pending[id] = nil
            continuation.resume(throwing: error)
        }
    }

    private func cancel(id: Int, error: Error) {
        pending.removeValue(forKey: id)?.resume(throwing: error)
    }

    private func send(_ message: JSONValue) throws {
        guard let stdin else { throw MCPError.notRunning }
        var data = try message.jsonData()
        data.append(0x0A)
        try stdin.write(contentsOf: data)
    }

    private func receive(_ data: Data) {
        guard !data.isEmpty else { return }
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            guard !line.isEmpty, let message = try? JSONValue.parse(Data(line)) else { continue }
            handle(message)
        }
    }

    /// Exposed for tests: handles one decoded JSON-RPC message.
    func handle(_ message: JSONValue) {
        guard let idNumber = message["id"]?.numberValue else { return } // notifications are ignored
        let id = Int(idNumber)
        if message["method"] != nil {
            // A request from the server (e.g. ping): answer with an empty result.
            try? send(["jsonrpc": "2.0", "id": .number(idNumber), "result": [:]])
            return
        }
        guard let continuation = pending.removeValue(forKey: id) else { return }
        if let error = message["error"] {
            continuation.resume(throwing: MCPError.server(error["message"]?.stringValue ?? error.jsonString))
        } else {
            continuation.resume(returning: message["result"] ?? .null)
        }
    }

    private func receiveError(_ data: Data) {
        stderrTail = String((stderrTail + String(decoding: data, as: UTF8.self)).suffix(600))
    }

    private func processEnded() {
        process = nil
        stdin = nil
        let detail = stderrTail.trimmingCharacters(in: .whitespacesAndNewlines)
        failAll(MCPError.exited(detail.isEmpty ? "" : "Last output: \(detail)"))
    }

    private func failAll(_ error: Error) {
        let waiting = pending
        pending = [:]
        for continuation in waiting.values { continuation.resume(throwing: error) }
    }
}

/// Exposes one MCP server tool to the model as an agent tool.
struct MCPBridgedTool: AgentTool {
    let client: MCPStdioClient
    let serverName: String
    let tool: MCPToolInfo
    var maxCharacters = 8_000

    /// Tool names must be short and use only letters, digits, "_" and "-".
    static func exposedName(server: String, tool: String) -> String {
        let clean: (String) -> String = { text in
            String(text.lowercased().map { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" ? $0 : "_" })
        }
        return String("\(clean(server))__\(clean(tool))".prefix(64))
    }

    var definition: LLMToolDefinition {
        LLMToolDefinition(
            name: Self.exposedName(server: serverName, tool: tool.name),
            description: "[\(serverName)] \(tool.description)",
            parameters: tool.inputSchema
        )
    }

    func run(_ arguments: JSONValue) async -> ToolOutput {
        do {
            let result = try await client.callTool(tool.name, arguments: arguments)
            let text = result.text.count > maxCharacters ? String(result.text.prefix(maxCharacters)) + "\n[truncated]" : result.text
            return ToolOutput(content: text, isError: result.isError)
        } catch {
            return .error(error.localizedDescription)
        }
    }
}

/// Starts the enabled MCP servers for a run and collects their tools.
enum MCPToolLoader {
    struct Loaded: Sendable {
        let clients: [MCPStdioClient]
        let tools: [MCPBridgedTool]
        let problems: [String]
    }

    static func load(_ servers: [MCPServerConfig]) async -> Loaded {
        var clients: [MCPStdioClient] = []
        var tools: [MCPBridgedTool] = []
        var problems: [String] = []
        for server in servers {
            let client = MCPStdioClient(config: server)
            do {
                try await client.start()
                let serverTools = try await client.listTools()
                clients.append(client)
                tools += serverTools.map { MCPBridgedTool(client: client, serverName: server.name, tool: $0) }
            } catch {
                await client.stop()
                problems.append("\(server.name): \(error.localizedDescription)")
            }
        }
        return Loaded(clients: clients, tools: tools, problems: problems)
    }

    static func stop(_ loaded: Loaded) async {
        for client in loaded.clients { await client.stop() }
    }
}
