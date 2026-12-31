import Foundation
import AnyLanguageModel
import Protocols

/// A session-local index over tools already selected by the runtime's access policy.
/// Providers freeze the list of functions for an entire response, so a second
/// function accepts arguments for the selected schema within the same turn.
package struct DeferredModelTool: Tool {
    package typealias Arguments = GeneratedContent
    package typealias Output = String

    enum Operation: String {
        case describe = "tools.describe"
        case invoke = "tools.invoke"
    }

    let operation: Operation
    let catalog: [String: any Tool]
    package var name: String { operation.rawValue }
    package let description: String
    package let parameters: GenerationSchema

    package static func make(for tools: [any Tool]) -> [DeferredModelTool]? {
        let catalog = Dictionary(tools.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        guard !tools.isEmpty, catalog.count == tools.count else { return nil }
        let id = DynamicGenerationSchema.Property(name: "id", description: "Exact dotted ID from the deferred list",
            schema: DynamicGenerationSchema(type: String.self))
        let arguments = DynamicGenerationSchema.Property(name: "arguments", description: "JSON object encoded as a string, including {} for no arguments",
            schema: DynamicGenerationSchema(type: String.self))
        guard let describe = try? GenerationSchema(root: .init(name: "Arguments", properties: [id]), dependencies: []),
              let invoke = try? GenerationSchema(root: .init(name: "Arguments", properties: [id, arguments]), dependencies: [])
        else { return nil }
        let ids = catalog.keys.sorted().joined(separator: ", ")
        return [
            .init(operation: .describe, catalog: catalog,
                  description: "Get the full schema for a deferred tool before calling tools_invoke. Deferred IDs: " + ids,
                  parameters: describe),
            .init(operation: .invoke, catalog: catalog,
                  description: "Run one deferred tool with its exact ID and arguments matching the schema from tools_describe.",
                  parameters: invoke),
        ]
    }

    /// The delegate owns execution, including the original tool's authorization and approval path.
    package func call(arguments: GeneratedContent) async throws -> String {
        throw InvocationError.missingDelegate
    }

    private enum InvocationError: Error { case missingDelegate }

    func resolve(_ request: ToolInvocationRequest,
                 handler: @Sendable (ToolInvocationRequest) async -> ToolInvocationResult) async -> ToolInvocationResult {
        func failure(_ message: String) -> ToolInvocationResult {
            .init(tool: name, ok: false, error: .init(code: "invalid_arguments", message: message, retryable: true))
        }
        guard case .string(let id) = request.arguments["id"], let tool = catalog[id] else {
            return failure("Use an exact ID from the deferred list.")
        }
        switch operation {
        case .describe:
            guard let data = try? JSONEncoder().encode(Transcript.ToolDefinition(tool: tool)),
                  let schema = try? JSONDecoder().decode(JSONValue.self, from: data) else {
                return failure("Unable to encode tool schema.")
            }
            return .init(tool: name, ok: true, data: schema)
        case .invoke:
            guard request.arguments.count == 2, case .string(let json) = request.arguments["arguments"],
                  let arguments = try? JSONDecoder().decode([String: JSONValue].self, from: Data(json.utf8)) else {
                return failure("Supply id and arguments as a JSON object encoded in a string.")
            }
            var actual = request
            actual.tool = id
            actual.arguments = arguments
            actual.argumentDiagnostics?.originalToolName = id
            actual.argumentDiagnostics?.decodedArgumentCount = arguments.count
            return await handler(actual)
        }
    }
}
