import AnyLanguageModel
import Foundation
import PluginSDK

/// Keeps native tool schemas within a share of the active model's context window.
///
/// Tool schemas are sent with every request. On models with small or unknown windows they can crowd out
/// the task itself, so lower-priority tools are withheld until the schemas fit. Selection depends only on
/// tool identifiers and measured schema size, never on conversation text.
public struct ToolSchemaBudget: Sendable {
    public struct Selection {
        public var tools: [any Tool]
        public var droppedNames: [String]
        public var schemaTokens: Int
    }

    /// Fraction of the model's input window that tool schemas may occupy.
    public static let defaultWindowFraction = 0.3

    /// Tools every coding turn needs; kept even when they alone exceed the budget.
    public static let essentialToolIDs: Set<String> = [
        "files.read", "files.instructions", "files.list", "files.grep", "files.edit", "files.write",
        "runtime.exec", "runtime.process", "tools.execute_js", "lsp.query",
        "session.complete", "session.watch", "agent_delegate.finish", "agents.delegate_finish",
        "planning.select_route", "planning.request_input", "system.list_tools",
    ]

    /// Useful but optional; kept in order while budget remains, before any other tool.
    public static let preferredToolIDs: Set<String> = [
        "memory.search", "memory.recall", "memory.save", "skills.list", "web.search", "web.fetch",
        "project.current", "project.task_list", "project.task_get", "project.task_update",
        "sessions.list", "sessions.history", "planning.progress_update", "workers.spawn", "workers.route",
        "mcp.call_tool", "mcp.list_tools",
    ]

    /// Keep control flow, handoffs and MCP discovery native even on small models.
    private static let directToolIDs = essentialToolIDs.union([
        "long_chat.delegate", "long_chat.build_studio", "long_chat.status", "long_chat.message",
        "long_chat.cancel", "long_chat.retry", "workspaces.create", "planning.progress_update",
        "mcp.call_tool", "mcp.list_tools",
    ])

    /// For Sloppy's catalog, reserve half the normal schema budget for results
    /// and on-demand schemas. Small catalogs and ample windows need no indirection.
    func toolsWithDeferredSchemas(_ tools: [any Tool], windowTokens: Int) -> [any Tool] {
        let budget = Int(Double(max(1, windowTokens)) * windowFraction / 2)
        let estimator = TokenPressureEstimator()
        var cost = 0
        for tool in tools {
            cost += Self.schemaTokens(of: tool, estimator: estimator)
            if cost > budget { break }
        }
        guard cost > budget else { return tools }
        let deferred = tools.filter { $0.includesSchemaInInstructions && !Self.directToolIDs.contains($0.name) }
        guard let index = DeferredModelTool.make(for: deferred) else { return tools }
        let reserved = Set(index.map { ModelToolNameSanitizer.sanitizeName($0.name) })
        guard !tools.contains(where: { reserved.contains(ModelToolNameSanitizer.sanitizeName($0.name)) }) else { return tools }
        let indexCost = index.reduce(0) { $0 + Self.schemaTokens(of: $1, estimator: estimator) }
        var deferredCost = 0
        for tool in deferred {
            deferredCost += Self.schemaTokens(of: tool, estimator: estimator)
            if deferredCost > indexCost { break }
        }
        guard deferredCost > indexCost else { return tools }
        let direct = tools.filter { !$0.includesSchemaInInstructions || Self.directToolIDs.contains($0.name) }
        return direct + index
    }

    public var windowFraction: Double

    public init(windowFraction: Double = ToolSchemaBudget.defaultWindowFraction) {
        self.windowFraction = windowFraction
    }

    public func select(
        from tools: [any Tool],
        windowTokens: Int,
        estimator: TokenPressureEstimator = TokenPressureEstimator()
    ) -> Selection {
        let budget = Int(Double(max(1, windowTokens)) * windowFraction)
        let costs = tools.map { Self.schemaTokens(of: $0, estimator: estimator) }
        let total = costs.reduce(0, +)
        guard total > budget else { return Selection(tools: tools, droppedNames: [], schemaTokens: total) }

        func tier(_ tool: any Tool) -> Int {
            if Self.essentialToolIDs.contains(tool.name) { return 0 }
            if Self.preferredToolIDs.contains(tool.name) { return 1 }
            return 2
        }
        var keep = Set<Int>()
        var used = 0
        for (index, tool) in tools.enumerated() where tier(tool) == 0 {
            keep.insert(index)
            used += costs[index]
        }
        for wanted in [1, 2] {
            for (index, tool) in tools.enumerated() where tier(tool) == wanted && used + costs[index] <= budget {
                keep.insert(index)
                used += costs[index]
            }
        }
        let kept = tools.indices.filter { keep.contains($0) }.map { tools[$0] }
        let dropped = tools.indices.filter { !keep.contains($0) }.map { tools[$0].name }
        return Selection(tools: kept, droppedNames: dropped, schemaTokens: used)
    }

    static func schemaTokens(of tool: any Tool, estimator: TokenPressureEstimator) -> Int {
        guard tool.includesSchemaInInstructions else { return 0 }
        let definition = Transcript.ToolDefinition(tool: tool)
        guard let data = try? JSONEncoder().encode([definition]),
              let text = String(data: data, encoding: .utf8)
        else { return 0 }
        return estimator.estimateTextTokens(text)
    }
}
