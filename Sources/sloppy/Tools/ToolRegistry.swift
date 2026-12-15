import Foundation
import Protocols

// MARK: - ToolRegistry

/// Maps tool IDs to their CoreTool implementations.
/// Used by ToolExecutionService to dispatch invocations without a switch/case.
struct ToolRegistry: Sendable {
    private let tools: [String: any CoreTool]

    var allTools: [any CoreTool] {
        var seen = Set<String>()
        return tools.values.filter { seen.insert($0.toolID).inserted }
    }

    func tool(for id: String) -> (any CoreTool)? { tools[id] }

    init(tools: [any CoreTool]) {
        var map: [String: any CoreTool] = [:]
        for tool in tools {
            map[tool.toolID] = tool
            // Some tools handle multiple IDs (e.g. sessions.send + messages.send)
            for alias in tool.toolAliases {
                map[alias] = tool
            }
        }
        self.tools = map
    }

    func invoke(request: ToolInvocationRequest, context: ToolContext) async -> ToolInvocationResult? {
        let toolID = request.tool.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let tool = tools[toolID] else { return nil }
        let startedAt = Date()
        var arguments = request.arguments
        var repairs: [ToolArgumentNormalizer.Repair] = []
        if let schemaJSON = try? JSONEncoder().encode(tool.parameters) {
            let normalized = ToolArgumentNormalizer(schemaJSON: schemaJSON).normalize(arguments)
            arguments = normalized.arguments
            repairs = normalized.repairs
        }
        let result = await tool.invoke(arguments: arguments, context: context)
        let durationMs = max(0, Int(Date().timeIntervalSince(startedAt) * 1000))
        var data = result.data
        if !repairs.isEmpty, case .object(var object)? = data {
            // Tell the model what was fixed so the next call is correct the first time.
            object["argumentRepairs"] = .array(repairs.map {
                .object(["field": .string($0.field), "change": .string($0.change)])
            })
            data = .object(object)
        }
        return ToolInvocationResult(
            tool: result.tool,
            ok: result.ok,
            data: data,
            error: result.error,
            durationMs: durationMs
        )
    }

    var catalogEntries: [AgentToolCatalogEntry] {
        var seen = Set<String>()
        return tools.values.compactMap { tool in
            guard seen.insert(tool.toolID).inserted else { return nil }
            return AgentToolCatalogEntry(
                id: tool.toolID,
                domain: tool.domain,
                title: tool.title,
                status: tool.status,
                description: tool.description
            )
        }.sorted { $0.id < $1.id }
    }

    var knownToolIDs: Set<String> {
        Set(tools.keys)
    }

    /// Builds a ToolRegistry containing all built-in Sloppy tools.
    static func makeDefault(codeModeEnabled: Bool = false) -> ToolRegistry {
        ToolRegistry(tools: [
            UICatalogTool(),
            UIRenderTool(),
            FilesReadTool(),
            FilesInstructionsTool(),
            FilesListTool(),
            FilesGrepTool(),
            FilesEditTool(),
            FilesWriteTool(),
            ImagesGenerateTool(),
            ImagesInspectTool(),
            WidgetArtifactGenerateTool(),
            WebArtifactCreateTool(),
            TelegramWidgetSendTool(),
            TelegramWidgetUpdateTool(),
            PlannerTool(operation: .read),
            PlannerTool(operation: .create),
            SitesListTool(),
            SitesPublishTool(),
            SitesUpdateTool(),
            SitesDeleteTool(),
            WorkspacesListTool(),
            WorkspacesCreateTool(),
            WorkspaceGetTool(),
            WorkspaceUpdateTool(),
            WorkspaceElementsQueryTool(),
            WorkspaceTransactionApplyTool(),
            WorkspaceTemplateListTool(),
            WorkspaceTemplateApplyTool(),
            WorkspaceTemplateSaveTool(),
            WorkspaceArtifactPlaceTool(),
            LaunchConfigureTool(),
            RuntimeExecTool(),
            RuntimeProcessTool(advertisesWait: codeModeEnabled),
            ComputerClickTool(),
            ComputerOpenAppTool(),
            ComputerTypeTool(),
            ComputerKeyTool(),
            ComputerScreenshotTool(),
            BrowserOpenTool(),
            BrowserNavigateTool(),
            BrowserClickTool(),
            BrowserTypeTool(),
            BrowserEvaluateTool(),
            BrowserScreenshotTool(),
            BrowserStatusTool(),
            BrowserReadTool(),
            BrowserScrollTool(),
            BrowserCloseTool(),
            DevicePreviewTool(),
            BrowserTabsTool(),
            BrowserGroupsTool(),
            BrowserCreateNoteTool(),
            BrowserCreateTodoTool(),
            SleepTool(),
            SessionCompleteTool(),
            SessionWatchTool(),
            PlanningSelectRouteTool(),
            PlanningRequestInputTool(),
            PlanningProgressUpdateTool(),
            DebugReadLogsTool(),
            WebSearchTool(),
            WebFetchTool(),
            WebRequestTool(),
            BranchesSpawnTool(),
            WorkersSpawnTool(),
            AgentsDelegateTaskTool(),
            LongChatTool(action: "delegate"),
            LongChatTool(action: "status"),
            LongChatTool(action: "build_studio"),
            LongChatTool(action: "message"),
            LongChatTool(action: "cancel"),
            LongChatTool(action: "retry"),
            AgentDelegateFinishTool(),
            WorkersRouteTool(),
            SessionsSpawnTool(),
            SessionsListTool(),
            SessionsHistoryTool(),
            SessionsStatusTool(),
            CodeReviewLinkSessionTool(),
            SessionsSendTool(),
            MemoryGetTool(),
            MemorySaveTool(),
            MemoryImportTool(),
            MemorySourceTool(),
            MemorySearchTool(),
            MCPListServersTool(),
            MCPListSkillsTool(),
            MCPReadSkillTool(),
            MCPCancelTaskTool(),
            MCPListToolsTool(),
            MCPCallToolTool(),
            MCPListResourcesTool(),
            MCPReadResourceTool(),
            MCPListPromptsTool(),
            MCPGetPromptTool(),
            MCPSaveServerTool(),
            MCPRemoveServerTool(),
            MCPInstallServerTool(),
            MCPUninstallServerTool(),
            AgentsListTool(),
            ChannelHistoryTool(),
            SystemListToolsTool(),
            SystemSearchToolsTool(),
            CronTool(),
            HeartbeatReportTool(),
            ProjectListTool(),
            ProjectCurrentTool(),
            ProjectCreateTool(),
            ProjectUpdateTool(),
            ProjectChannelLinkTool(),
            ProjectDeleteTool(),
            ProjectTaskListTool(),
            ProjectTaskCreateTool(),
            ProjectTaskGetTool(),
            ProjectTaskUpdateTool(),
            ProjectTaskCancelTool(),
            ProjectTaskDeleteTool(),
            TaskClarificationCreateTool(),
            WorkflowTool(),
            ProjectEscalateTool(),
            ActorDiscussTool(),
            ActorConcludeDiscussionTool(),
            SkillsSearchTool(),
            SkillsListTool(),
            SkillsInstallTool(),
            SkillsManageTool(),
            SkillsUninstallTool(),
            LSPTool(),
            VisorStatusTool(),
            AgentDocumentsSetUserMarkdownTool(),
            AgentDocumentsSetMemoryMarkdownTool(),
            ProjectMetaMemoryTool(),
        ] + SafariBridgeToolFactory.makeTools() + (codeModeEnabled ? [ExecuteJavaScriptTool()] : []))
    }
}
