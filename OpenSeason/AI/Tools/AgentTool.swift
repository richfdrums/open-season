import Foundation

struct ToolOutput: Sendable, Hashable {
    let content: String
    let isError: Bool

    static func ok(_ content: String) -> ToolOutput { ToolOutput(content: content, isError: false) }
    static func error(_ content: String) -> ToolOutput { ToolOutput(content: content, isError: true) }
}

/// A tool the model can call during an agent run.
protocol AgentTool: Sendable {
    var definition: LLMToolDefinition { get }
    func run(_ arguments: JSONValue) async -> ToolOutput
}

/// The set of tools for one run, looked up by name.
struct ToolBox: Sendable {
    private(set) var tools: [any AgentTool]

    init(_ tools: [any AgentTool]) { self.tools = tools }

    var definitions: [LLMToolDefinition] { tools.map(\.definition) }

    func run(_ call: LLMToolCall) async -> ToolOutput {
        guard let tool = tools.first(where: { $0.definition.name == call.name }) else {
            return .error("Unknown tool \"\(call.name)\". Available: \(tools.map(\.definition.name).joined(separator: ", ")).")
        }
        guard call.hasValidArguments else {
            return .error("INVALID_JSON: the arguments were not a valid JSON object. Send the call again with valid JSON.")
        }
        return await tool.run(call.arguments)
    }
}

/// JSON Schema helpers for tool parameters.
enum ToolSchema {
    static func object(_ properties: [String: JSONValue], required: [String]) -> JSONValue {
        [
            "type": "object",
            "properties": .object(properties),
            "required": .array(required.map { .string($0) }),
            "additionalProperties": false,
        ]
    }

    static func string(_ description: String) -> JSONValue {
        ["type": "string", "description": .string(description)]
    }

    static func nullableString(_ description: String) -> JSONValue {
        ["type": ["string", "null"], "description": .string(description)]
    }

    static func nullableNumber(_ description: String) -> JSONValue {
        ["type": ["number", "null"], "description": .string(description)]
    }

    static func integer(_ description: String) -> JSONValue {
        ["type": "integer", "description": .string(description)]
    }

    static func nullableInteger(_ description: String) -> JSONValue {
        ["type": ["integer", "null"], "description": .string(description)]
    }

    static func enumeration(_ values: [String], _ description: String) -> JSONValue {
        ["type": "string", "enum": .array(values.map { .string($0) }), "description": .string(description)]
    }
}
