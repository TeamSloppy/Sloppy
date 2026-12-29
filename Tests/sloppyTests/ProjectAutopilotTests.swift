import Foundation
import AnyLanguageModel
import Testing
@testable import AgentRuntime
@testable import PluginSDK
@testable import sloppy
@testable import Protocols

private struct AutopilotFixedJSONModel: LanguageModel {
    typealias UnavailableReason = Never

    let output: String

    func respond<Content>(
        within session: LanguageModelSession,
        to prompt: Prompt,
        generating type: Content.Type,
        includeSchemaInPrompt: Bool,
        options: GenerationOptions
    ) async throws -> LanguageModelSession.Response<Content> where Content: Generable {
        guard type == String.self else {
            fatalError("AutopilotFixedJSONModel only supports String responses")
        }
        return LanguageModelSession.Response(
            content: output as! Content,
            rawContent: GeneratedContent(output),
            transcriptEntries: []
        )
    }

    func streamResponse<Content>(
        within session: LanguageModelSession,
        to prompt: Prompt,
        generating type: Content.Type,
        includeSchemaInPrompt: Bool,
        options: GenerationOptions
    ) -> sending LanguageModelSession.ResponseStream<Content> where Content: Generable {
        let stream = AsyncThrowingStream<LanguageModelSession.ResponseStream<Content>.Snapshot, any Error> { continuation in
            Task {
                guard let response = try? await respond(
                    within: session,
                    to: prompt,
                    generating: type,
                    includeSchemaInPrompt: includeSchemaInPrompt,
                    options: options
                ) else {
                    continuation.finish()
                    return
                }
                continuation.yield(.init(content: response.content.asPartiallyGenerated(), rawContent: response.rawContent))
                continuation.finish()
            }
        }
        return LanguageModelSession.ResponseStream(stream: stream)
    }
}

private actor AutopilotRecordingModelProvider: ModelProvider {
    nonisolated let id: String = "autopilot-recording"
    nonisolated let supportedModels: [String]

    private var requestedModels: [String] = []
    private let output: String

    init(models: [String], output: String) {
        self.supportedModels = models
        self.output = output
    }

    func createLanguageModel(for modelName: String) async throws -> any LanguageModel {
        requestedModels.append(modelName)
        return AutopilotFixedJSONModel(output: output)
    }

    func requestedModelsSnapshot() -> [String] {
        requestedModels
    }
}

private actor AutopilotFailingModelProvider: ModelProvider {
    nonisolated let id: String = "autopilot-failing"
    nonisolated let supportedModels: [String]

    private var requestCount = 0

    init(models: [String]) {
        self.supportedModels = models
    }

    func createLanguageModel(for modelName: String) async throws -> any LanguageModel {
        requestCount += 1
        throw URLError(.timedOut)
    }

    func requestedCountSnapshot() -> Int {
        requestCount
    }
}

@Test
func projectAutopilotDisabledDoesNothing() async throws {
    let service = CoreService(config: .test, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let project = ProjectRecord(
        id: "autopilot-disabled",
        name: "Autopilot Disabled",
        description: "",
        channels: [ProjectChannel(id: "channel-1", title: "Main", channelId: "chan")],
        tasks: [
            ProjectTask(
                id: "task-1",
                title: "Tagged",
                description: "",
                priority: "medium",
                status: ProjectTaskStatus.backlog.rawValue,
                tags: ["autopilot"]
            )
        ],
        autopilotSettings: ProjectAutopilotSettings(enabled: false, defaultAgentId: "builder")
    )
    await service.store.saveProject(project)

    await service.processAutonomousExecution()

    let saved = await service.store.project(id: project.id)
    #expect(saved?.tasks.first?.status == ProjectTaskStatus.backlog.rawValue)
}

@Test
func projectAutopilotIncludeTagsRestrictUntaggedBacklogTask() async throws {
    let service = CoreService(config: .test, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let project = ProjectRecord(
        id: "autopilot-included-tags-restrict-untagged",
        name: "Autopilot Include Tags Restrict Untagged",
        description: "",
        channels: [ProjectChannel(id: "channel-1", title: "Main", channelId: "chan")],
        tasks: [
            ProjectTask(
                id: "task-1",
                title: "Untagged",
                description: "",
                priority: "medium",
                status: ProjectTaskStatus.backlog.rawValue
            )
        ],
        autopilotSettings: ProjectAutopilotSettings(
            enabled: true,
            defaultAgentId: "builder",
            includedTags: ["autopilot"]
        )
    )
    await service.store.saveProject(project)

    await service.processAutonomousExecution()

    let saved = await service.store.project(id: project.id)
    #expect(saved?.tasks.first?.status == ProjectTaskStatus.backlog.rawValue)
}

@Test
func projectAutopilotDefaultAllowsUntaggedBacklogTask() async throws {
    let service = CoreService(config: .test, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let project = ProjectRecord(
        id: "autopilot-default-allows-untagged",
        name: "Autopilot Default Allows Untagged",
        description: "",
        channels: [ProjectChannel(id: "channel-1", title: "Main", channelId: "chan")],
        tasks: [
            ProjectTask(
                id: "task-1",
                title: "Untagged",
                description: "",
                priority: "medium",
                status: ProjectTaskStatus.backlog.rawValue
            )
        ],
        autopilotSettings: ProjectAutopilotSettings(enabled: true)
    )
    await service.store.saveProject(project)

    await service.processAutonomousExecution()

    let saved = await service.store.project(id: project.id)
    #expect(saved?.tasks.first?.status == ProjectTaskStatus.blocked.rawValue)
    #expect(saved?.tasks.first?.description.contains("Autopilot blocked") == true)
}

@Test
func projectAutopilotIgnoredTagsExcludeBacklogTask() async throws {
    let service = CoreService(config: .test, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let project = ProjectRecord(
        id: "autopilot-ignored-tags",
        name: "Autopilot Ignored Tags",
        description: "",
        channels: [ProjectChannel(id: "channel-1", title: "Main", channelId: "chan")],
        tasks: [
            ProjectTask(
                id: "task-1",
                title: "Ignored",
                description: "",
                priority: "medium",
                status: ProjectTaskStatus.backlog.rawValue,
                tags: ["autopilot", "manual"]
            )
        ],
        autopilotSettings: ProjectAutopilotSettings(
            enabled: true,
            includedTags: ["autopilot"],
            ignoredTags: ["manual"]
        )
    )
    await service.store.saveProject(project)

    await service.processAutonomousExecution()

    let saved = await service.store.project(id: project.id)
    #expect(saved?.tasks.first?.status == ProjectTaskStatus.backlog.rawValue)
}

@Test
func projectAutopilotBlocksTaggedTaskWithoutDefaultAgent() async throws {
    let service = CoreService(config: .test, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let project = ProjectRecord(
        id: "autopilot-missing-agent",
        name: "Autopilot Missing Agent",
        description: "",
        channels: [ProjectChannel(id: "channel-1", title: "Main", channelId: "chan")],
        tasks: [
            ProjectTask(
                id: "task-1",
                title: "Tagged",
                description: "",
                priority: "medium",
                status: ProjectTaskStatus.backlog.rawValue,
                tags: ["autopilot"]
            )
        ],
        autopilotSettings: ProjectAutopilotSettings(enabled: true)
    )
    await service.store.saveProject(project)

    await service.processAutonomousExecution()

    let saved = await service.store.project(id: project.id)
    #expect(saved?.tasks.first?.status == ProjectTaskStatus.blocked.rawValue)
    #expect(saved?.tasks.first?.description.contains("Autopilot blocked") == true)
}

@Test
func projectAutopilotWorkerToolsAlwaysIncludeTaskLifecycleTools() async throws {
    let service = CoreService(config: .test, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let task = ProjectTask(
        id: "task-1",
        title: "Plan file explorer",
        description: "",
        priority: "medium",
        status: ProjectTaskStatus.ready.rawValue,
        kind: .planning,
        tags: ["autopilot"]
    )
    let project = ProjectRecord(
        id: "autopilot-worker-tools",
        name: "Autopilot Worker Tools",
        description: "",
        channels: [ProjectChannel(id: "channel-1", title: "Main", channelId: "chan")],
        tasks: [task],
        autopilotSettings: ProjectAutopilotSettings(
            enabled: true,
            defaultAgentId: "builder",
            canUseWeb: true,
            canEditFiles: true,
            canRunCommands: true,
            canStartLocalhost: true
        )
    )

    let tools = await service.workerToolsForTask(task: task, project: project)

    #expect(tools.contains("project_tasks"))
    #expect(tools.contains("file"))
    #expect(tools.contains("shell"))
    #expect(tools.contains("browser"))
    #expect(tools.contains("web.search"))
}

@Test
func projectManualWorkerToolsAlwaysIncludeTaskLifecycleTools() async throws {
    let service = CoreService(config: .test, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let task = ProjectTask(
        id: "task-1",
        title: "Manual kanban worker",
        description: "",
        priority: "medium",
        status: ProjectTaskStatus.ready.rawValue
    )
    let project = ProjectRecord(
        id: "manual-worker-tools",
        name: "Manual Worker Tools",
        description: "",
        channels: [ProjectChannel(id: "channel-1", title: "Main", channelId: "chan")],
        tasks: [task],
        autopilotSettings: ProjectAutopilotSettings(enabled: false)
    )

    let tools = await service.workerToolsForTask(task: task, project: project)

    #expect(tools.contains("project_tasks"))
    #expect(tools.contains("file"))
    #expect(tools.contains("shell"))
    #expect(tools.contains("browser"))
}

@Test
func projectAutopilotCarriesAnInitiativeThroughPlanningAndEvidenceReview() async throws {
    var config = CoreConfig.test
    config.models = [.init(title: "Planner", apiKey: "", apiUrl: "", model: "mock:planner")]
    let service = CoreService(config: config)
    await service.waitForStartup()
    await service.runtime.updateWorkerExecutor(AutonomyWaitingExecutor())
    let planner = AutopilotRecordingModelProvider(
        models: ["mock:planner"],
        output: #"{"subtasks":[{"id":"test","title":"Test export","description":"Run export test","dependsOn":[]}]}"#
    )
    await service.overrideModelProviderForTests(planner, defaultModel: "mock:planner")
    let project = ProjectRecord(
        id: "goal-project", name: "Goal", description: "",
        channels: [ProjectChannel(id: "main", title: "Main", channelId: "channel")], tasks: [],
        autopilotSettings: ProjectAutopilotSettings(enabled: true, defaultAgentId: "builder", agentTaskLimits: ["builder": 0])
    )
    let goal = InitiativeRecord(id: "export", projectID: project.id, title: "Export", goal: "Export two records",
                                phase: .intake, executionMode: .singleAgent, successMetrics: ["Two rows"],
                                constraints: [], metadata: ["sloppy.goalMode": "enabled"])
    await service.store.saveProject(project)
    await service.store.saveInitiative(goal)
    await service.processAutonomousExecution()
    let planned = try #require(await service.store.project(id: project.id))
    #expect(await planner.requestedModelsSnapshot() == ["mock:planner"])
    #expect(planned.tasks.count == 2)
    #expect(planned.tasks.allSatisfy { $0.initiativeID == goal.id })
    let child = try #require(planned.tasks.firstIndex(where: { $0.parentTaskId != nil }))
    #expect(planned.tasks[child].statusValue == .ready)
    #expect(await service.runtime.workerSnapshots().isEmpty)

    var settings = planned.autopilotSettings
    settings.agentTaskLimits["builder"] = 1
    _ = try await service.updateProject(projectID: project.id, request: .init(autopilotSettings: settings))
    let startDeadline = ContinuousClock.now.advanced(by: .seconds(120))
    while await service.runtime.workerSnapshots().isEmpty, ContinuousClock.now < startDeadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    let worker = try #require(await service.runtime.workerSnapshots().first)
    #expect(worker.taskId == planned.tasks[child].id)
    _ = try await service.updateProjectTask(
        projectID: project.id, taskID: worker.taskId,
        request: .init(status: "done", completionConfidence: .done,
                       completionNote: "Export test parsed two rows.", changedBy: "agent:builder")
    )
    let comments = await service.listTaskComments(projectID: project.id, taskID: worker.taskId)
    let report = try #require(comments.last(where: { $0.kind == .result }))
    #expect(await service.store.getInitiative(projectID: project.id, initiativeID: goal.id)?.phase != .done)
    #expect(await planner.requestedModelsSnapshot() == ["mock:planner"])
    let evaluator = AutopilotRecordingModelProvider(
        models: ["mock:planner"],
        output: #"{"verdict":"achieved","reason":"Two records verified","citations":[{"metric":0,"resultID":"\#(report.id)"}]}"#
    )
    await service.overrideModelProviderForTests(evaluator, defaultModel: "mock:planner")
    _ = await service.runtime.workers.completeNow(workerId: worker.workerId, summary: "Export verified")
    let deadline = ContinuousClock.now.advanced(by: .seconds(120))
    while await service.store.getInitiative(projectID: project.id, initiativeID: goal.id)?.phase != .done,
          ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    let saved = try #require(await service.store.getInitiative(projectID: project.id, initiativeID: goal.id))
    #expect(saved.phase == .done)
    #expect(saved.metadata["sloppy.goalCitations"]?.contains(report.id) == true)
    await service.processAutonomousExecution()
    #expect(await evaluator.requestedModelsSnapshot() == ["mock:planner"])
}

@Test
func projectAutopilotPlannerUsesDefaultAgentSelectedModel() async throws {
    var config = CoreConfig.test
    config.models = [
        .init(title: "First", apiKey: "", apiUrl: "", model: "mock:first"),
        .init(title: "Selected", apiKey: "", apiUrl: "", model: "mock:selected"),
    ]
    let service = CoreService(config: config, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let output = """
    {
      "subtasks": [
        {
          "id": "build",
          "title": "Build the fix",
          "description": "Implement the requested change",
          "dependsOn": []
        }
      ]
    }
    """
    let provider = AutopilotRecordingModelProvider(models: ["mock:first", "mock:selected"], output: output)
    await service.overrideModelProviderForTests(provider, defaultModel: "mock:first")

    let agent = try await service.createAgent(
        AgentCreateRequest(id: "autopilot-builder", displayName: "Builder", role: "Developer")
    )
    let agentConfig = try await service.getAgentConfig(agentID: agent.id)
    _ = try await service.updateAgentConfig(
        agentID: agent.id,
        request: AgentConfigUpdateRequest(
            role: agentConfig.role,
            selectedModel: "mock:selected",
            documents: agentConfig.documents,
            heartbeat: agentConfig.heartbeat,
            channelSessions: agentConfig.channelSessions,
            runtime: agentConfig.runtime
        )
    )

    let project = ProjectRecord(
        id: "autopilot-selected-model",
        name: "Autopilot Selected Model",
        description: "",
        channels: [ProjectChannel(id: "channel-1", title: "Main", channelId: "chan")],
        tasks: [
            ProjectTask(
                id: "task-1",
                title: "Tagged",
                description: "",
                priority: "medium",
                status: ProjectTaskStatus.backlog.rawValue,
                tags: ["autopilot"]
            )
        ],
        autopilotSettings: ProjectAutopilotSettings(enabled: true, defaultAgentId: agent.id)
    )
    await service.store.saveProject(project)

    await service.processAutonomousExecution()

    #expect(await provider.requestedModelsSnapshot() == ["mock:selected"])
}

@Test
func projectAutopilotStopsPlanningTickAfterTransientPlannerFailure() async throws {
    var config = CoreConfig.test
    config.models = [
        .init(title: "Planner", apiKey: "", apiUrl: "", model: "mock:planner"),
    ]
    let service = CoreService(config: config, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let provider = AutopilotFailingModelProvider(models: ["mock:planner"])
    await service.overrideModelProviderForTests(provider, defaultModel: "mock:planner")

    let project = ProjectRecord(
        id: "autopilot-transient-once",
        name: "Autopilot Transient Once",
        description: "",
        channels: [ProjectChannel(id: "channel-1", title: "Main", channelId: "chan")],
        tasks: [
            ProjectTask(
                id: "task-1",
                title: "Tagged one",
                description: "",
                priority: "medium",
                status: ProjectTaskStatus.backlog.rawValue,
                tags: ["autopilot"]
            ),
            ProjectTask(
                id: "task-2",
                title: "Tagged two",
                description: "",
                priority: "medium",
                status: ProjectTaskStatus.backlog.rawValue,
                tags: ["autopilot"]
            ),
        ],
        autopilotSettings: ProjectAutopilotSettings(enabled: true, defaultAgentId: "builder")
    )
    await service.store.saveProject(project)

    await service.processAutonomousExecution()

    #expect(await provider.requestedCountSnapshot() == 1)
    let firstComments = await service.listTaskComments(projectID: project.id, taskID: "task-1")
    let secondComments = await service.listTaskComments(projectID: project.id, taskID: "task-2")
    #expect(firstComments.count == 1)
    #expect(secondComments.isEmpty)
}

@Test
func explicitWorkerRunsWithAutomaticPickupDisabled() async throws {
    var config = CoreConfig.test
    config.models = [.init(title: "Worker", apiKey: "", apiUrl: "", model: "mock:worker")]
    let service = CoreService(config: config, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let provider = AutopilotRecordingModelProvider(models: ["mock:worker"], output: "Worker response.")
    await service.overrideModelProviderForTests(provider, defaultModel: "mock:worker")
    let agent = try await service.createAgent(.init(id: "explicit-worker", displayName: "Worker", role: "Developer"))
    let parent = try await service.createAgentSession(agentID: agent.id, request: .init(separateChat: true))
    let task = ProjectTask(id: "explicit-task", title: "Explicit task", description: "", priority: "medium", status: "ready")
    await service.store.saveProject(.init(id: "manual-pickup", name: "Manual pickup", description: "", channels: [],
                                          tasks: [task], automaticTaskPickupEnabled: false))

    let automatic = await service.runAgentTaskResult(agentID: agent.id, taskID: task.id, objective: "Inspect the task.",
                                                     workingDirectory: nil, selectedModel: "mock:worker")
    #expect(automatic == nil)
    #expect(await provider.requestedModelsSnapshot().isEmpty)

    _ = await service.runAgentTaskResult(agentID: agent.id, taskID: task.id, objective: "Inspect the task.",
                                         workingDirectory: nil, selectedModel: "mock:worker", parentSessionID: parent.id)
    #expect(await !provider.requestedModelsSnapshot().isEmpty)
    let child = try #require(try await service.listAgentSessions(agentID: agent.id).first { $0.parentSessionId == parent.id })
    #expect(child.kind == .worker)
    let history = try await service.getAgentSession(agentID: agent.id, sessionID: child.id)
    #expect(history.events.contains { $0.message?.role == .user && $0.message?.userId == "system_task_worker" })
    #expect(await service.store.project(id: "manual-pickup")?.automaticTaskPickupEnabled == false)
}

@Test
func projectAutopilotBlocksTaskWhenDelegatedSubagentMissesFinishTool() async throws {
    var config = CoreConfig.test
    config.models = [
        .init(title: "Worker", apiKey: "", apiUrl: "", model: "mock:worker"),
    ]
    let service = CoreService(config: config, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let provider = AutopilotRecordingModelProvider(models: ["mock:worker"], output: "I investigated but did not finish structurally.")
    await service.overrideModelProviderForTests(provider, defaultModel: "mock:worker")

    let agent = try await service.createAgent(
        AgentCreateRequest(id: "autopilot-worker", displayName: "Worker", role: "Developer")
    )
    let task = ProjectTask(
        id: "task-1",
        title: "Implement delegated fix",
        description: "",
        priority: "medium",
        status: ProjectTaskStatus.inProgress.rawValue,
        parentTaskId: "root",
        createdBy: "autopilot",
        tags: ["autopilot"]
    )
    let project = ProjectRecord(
        id: "autopilot-delegated-failure",
        name: "Autopilot Delegated Failure",
        description: "",
        channels: [ProjectChannel(id: "channel-1", title: "Main", channelId: "chan")],
        tasks: [task],
        autopilotSettings: ProjectAutopilotSettings(enabled: true, defaultAgentId: agent.id)
    )
    await service.store.saveProject(project)

    let result = await service.runSubagentTask(
        agentID: agent.id,
        taskID: task.id,
        objective: "Finish the task.",
        workingDirectory: nil,
        toolsetNames: ["file"],
        selectedModel: "mock:worker"
    )

    let saved = try #require(await service.store.project(id: project.id))
    let savedTask = try #require(saved.tasks.first(where: { $0.id == task.id }))
    let comments = await service.listTaskComments(projectID: project.id, taskID: task.id)

    #expect(result?.contains("agent_delegate.finish") == true)
    #expect(savedTask.status == ProjectTaskStatus.blocked.rawValue)
    #expect(comments.contains { $0.content.contains(result ?? "") })
}

@Test
func projectAutopilotLauncherSkipsStaleBlockedReadyTaskID() async throws {
    let service = CoreService(config: .test, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let agent = try await service.createAgent(
        AgentCreateRequest(id: "autopilot-stale-worker", displayName: "Worker", role: "Developer")
    )
    let task = ProjectTask(
        id: "task-1",
        title: "Stale ready child",
        description: "",
        priority: "medium",
        status: ProjectTaskStatus.blocked.rawValue,
        parentTaskId: "root",
        createdBy: "autopilot",
        tags: ["autopilot"]
    )
    let project = ProjectRecord(
        id: "autopilot-stale-ready-id",
        name: "Autopilot Stale Ready ID",
        description: "",
        channels: [ProjectChannel(id: "channel-1", title: "Main", channelId: "chan")],
        tasks: [task],
        autopilotSettings: ProjectAutopilotSettings(enabled: true, defaultAgentId: agent.id)
    )
    await service.store.saveProject(project)

    await service.launchAutopilotReadyTasks(projectID: project.id, taskIDs: [task.id])

    let saved = try #require(await service.store.project(id: project.id))
    let savedTask = try #require(saved.tasks.first(where: { $0.id == task.id }))
    let sessions = try await service.listAgentSessions(agentID: agent.id, projectID: nil, limit: nil, offset: 0)

    #expect(savedTask.status == ProjectTaskStatus.blocked.rawValue)
    #expect(sessions.isEmpty)
}

@Test
func projectAutopilotSkipsBacklogRootWithBlockedDependency() async throws {
    var config = CoreConfig.test
    config.models = [
        .init(title: "Planner", apiKey: "", apiUrl: "", model: "mock:planner"),
    ]
    let service = CoreService(config: config, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let output = """
    {
      "subtasks": [
        {
          "id": "build",
          "title": "Build the fix",
          "description": "Implement the requested change",
          "dependsOn": []
        }
      ]
    }
    """
    let provider = AutopilotRecordingModelProvider(models: ["mock:planner"], output: output)
    await service.overrideModelProviderForTests(provider, defaultModel: "mock:planner")

    let dependency = ProjectTask(
        id: "task-1",
        title: "Blocked dependency",
        description: "",
        priority: "medium",
        status: ProjectTaskStatus.blocked.rawValue
    )
    let dependent = ProjectTask(
        id: "task-2",
        title: "Dependent autopilot root",
        description: "",
        priority: "medium",
        status: ProjectTaskStatus.backlog.rawValue,
        dependsOnTaskIds: [dependency.id],
        tags: ["autopilot"]
    )
    let project = ProjectRecord(
        id: "autopilot-blocked-root-dependency",
        name: "Autopilot Blocked Root Dependency",
        description: "",
        channels: [ProjectChannel(id: "channel-1", title: "Main", channelId: "chan")],
        tasks: [dependency, dependent],
        autopilotSettings: ProjectAutopilotSettings(enabled: true, defaultAgentId: "builder")
    )
    await service.store.saveProject(project)

    await service.processAutonomousExecution()

    let saved = try #require(await service.store.project(id: project.id))
    let savedDependent = try #require(saved.tasks.first(where: { $0.id == dependent.id }))
    #expect(savedDependent.status == ProjectTaskStatus.backlog.rawValue)
    #expect(saved.tasks.filter { $0.parentTaskId == dependent.id }.isEmpty)
    #expect(await provider.requestedModelsSnapshot().isEmpty)
}

@Test
func projectAutopilotPlansBacklogRootAfterDependencyDone() async throws {
    var config = CoreConfig.test
    config.models = [
        .init(title: "Planner", apiKey: "", apiUrl: "", model: "mock:planner"),
    ]
    let service = CoreService(config: config, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let output = """
    {
      "subtasks": [
        {
          "id": "build",
          "title": "Build the fix",
          "description": "Implement the requested change",
          "dependsOn": []
        }
      ]
    }
    """
    let provider = AutopilotRecordingModelProvider(models: ["mock:planner"], output: output)
    await service.overrideModelProviderForTests(provider, defaultModel: "mock:planner")

    let dependency = ProjectTask(
        id: "task-1",
        title: "Completed dependency",
        description: "",
        priority: "medium",
        status: ProjectTaskStatus.done.rawValue
    )
    let dependent = ProjectTask(
        id: "task-2",
        title: "Dependent autopilot root",
        description: "",
        priority: "medium",
        status: ProjectTaskStatus.backlog.rawValue,
        dependsOnTaskIds: [dependency.id],
        tags: ["autopilot"]
    )
    let project = ProjectRecord(
        id: "autopilot-done-root-dependency",
        name: "Autopilot Done Root Dependency",
        description: "",
        channels: [ProjectChannel(id: "channel-1", title: "Main", channelId: "chan")],
        tasks: [dependency, dependent],
        autopilotSettings: ProjectAutopilotSettings(enabled: true, defaultAgentId: "builder")
    )
    await service.store.saveProject(project)

    await service.processAutonomousExecution()

    let saved = try #require(await service.store.project(id: project.id))
    let savedDependent = try #require(saved.tasks.first(where: { $0.id == dependent.id }))
    #expect(savedDependent.status == ProjectTaskStatus.inProgress.rawValue)
    #expect(saved.tasks.contains { $0.parentTaskId == dependent.id })
    #expect(await provider.requestedModelsSnapshot() == ["mock:planner"])
}

@Test
func projectAutopilotKeepsChildBacklogWhenDependencyBlocked() async throws {
    let service = CoreService(config: .test, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let root = ProjectTask(
        id: "task-1",
        title: "Root",
        description: "",
        priority: "medium",
        status: ProjectTaskStatus.inProgress.rawValue,
        tags: ["autopilot"]
    )
    let blockedChild = ProjectTask(
        id: "task-2",
        title: "Blocked child",
        description: "",
        priority: "medium",
        status: ProjectTaskStatus.blocked.rawValue,
        parentTaskId: root.id,
        createdBy: "autopilot",
        tags: ["autopilot"]
    )
    let dependentChild = ProjectTask(
        id: "task-3",
        title: "Dependent child",
        description: "",
        priority: "medium",
        status: ProjectTaskStatus.backlog.rawValue,
        parentTaskId: root.id,
        createdBy: "autopilot",
        dependsOnTaskIds: [blockedChild.id],
        tags: ["autopilot"]
    )
    let project = ProjectRecord(
        id: "autopilot-blocked-child-dependency",
        name: "Autopilot Blocked Child Dependency",
        description: "",
        channels: [ProjectChannel(id: "channel-1", title: "Main", channelId: "chan")],
        tasks: [root, blockedChild, dependentChild],
        autopilotSettings: ProjectAutopilotSettings(enabled: true, defaultAgentId: "builder")
    )
    await service.store.saveProject(project)

    await service.processAutonomousExecution()

    let saved = try #require(await service.store.project(id: project.id))
    let savedDependentChild = try #require(saved.tasks.first(where: { $0.id == dependentChild.id }))
    #expect(savedDependentChild.status == ProjectTaskStatus.backlog.rawValue)
}

// MARK: - Sequential capacity gate tests

@Test
func projectAutopilotSequentialCapacityGatePreventsConcurrentLaunch() async throws {
    let service = CoreService(config: .test, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let root = ProjectTask(
        id: "root-1", title: "Root task", description: "", priority: "medium",
        status: ProjectTaskStatus.inProgress.rawValue, tags: ["autopilot"]
    )
    let activeChild = ProjectTask(
        id: "child-1", title: "Active child", description: "", priority: "medium",
        status: ProjectTaskStatus.inProgress.rawValue,
        parentTaskId: root.id, createdBy: "autopilot", tags: ["autopilot"]
    )
    let surplusChild = ProjectTask(
        id: "child-2", title: "Surplus child", description: "", priority: "medium",
        status: ProjectTaskStatus.ready.rawValue,
        parentTaskId: root.id, createdBy: "autopilot", tags: ["autopilot"]
    )
    let project = ProjectRecord(
        id: "autopilot-sequential-capacity-gate",
        name: "Sequential Capacity Gate", description: "",
        channels: [ProjectChannel(id: "channel-1", title: "Main", channelId: "chan")],
        tasks: [root, activeChild, surplusChild],
        autopilotSettings: ProjectAutopilotSettings(
            enabled: true, mode: .sequential, defaultAgentId: "builder"
        )
    )
    await service.store.saveProject(project)
    await service.handleTaskBecameReady(projectID: project.id, taskID: surplusChild.id)
    let saved = try #require(await service.store.project(id: project.id))
    let savedSurplus = try #require(saved.tasks.first(where: { $0.id == surplusChild.id }))
    #expect(
        savedSurplus.status == ProjectTaskStatus.backlog.rawValue,
        "Sequential mode must not launch a second autopilot task while one is already active"
    )
}

@Test
func projectAutopilotSequentialDependencyPromotionRespectsCapacity() async throws {
    let service = CoreService(config: .test, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let root = ProjectTask(
        id: "root-1", title: "Root", description: "", priority: "medium",
        status: ProjectTaskStatus.inProgress.rawValue, tags: ["autopilot"]
    )
    let activeChild = ProjectTask(
        id: "child-active", title: "Active child", description: "", priority: "medium",
        status: ProjectTaskStatus.inProgress.rawValue,
        parentTaskId: root.id, createdBy: "autopilot", tags: ["autopilot"]
    )
    let completedGate = ProjectTask(
        id: "child-gate", title: "Completed gate", description: "", priority: "medium",
        status: ProjectTaskStatus.done.rawValue,
        parentTaskId: root.id, createdBy: "autopilot", tags: ["autopilot"]
    )
    let waiting1 = ProjectTask(
        id: "child-waiting-1", title: "Waiting 1", description: "", priority: "medium",
        status: ProjectTaskStatus.backlog.rawValue,
        parentTaskId: root.id, createdBy: "autopilot",
        dependsOnTaskIds: [completedGate.id], tags: ["autopilot"]
    )
    let waiting2 = ProjectTask(
        id: "child-waiting-2", title: "Waiting 2", description: "", priority: "medium",
        status: ProjectTaskStatus.backlog.rawValue,
        parentTaskId: root.id, createdBy: "autopilot",
        dependsOnTaskIds: [completedGate.id], tags: ["autopilot"]
    )
    let project = ProjectRecord(
        id: "autopilot-sequential-dep-promotion",
        name: "Sequential Dep Promotion", description: "",
        channels: [ProjectChannel(id: "channel-1", title: "Main", channelId: "chan")],
        tasks: [root, activeChild, completedGate, waiting1, waiting2],
        autopilotSettings: ProjectAutopilotSettings(
            enabled: true, mode: .sequential, defaultAgentId: "builder"
        )
    )
    await service.store.saveProject(project)
    _ = await service.promoteTasksUnblockedByCompletedDependency(
        projectID: project.id, completedTaskID: completedGate.id
    )
    let saved = try #require(await service.store.project(id: project.id))
    let savedW1: ProjectTask = try #require(saved.tasks.first(where: { $0.id == waiting1.id }))
    let savedW2: ProjectTask = try #require(saved.tasks.first(where: { $0.id == waiting2.id }))
    let readyCount = [savedW1, savedW2].filter { $0.status == ProjectTaskStatus.ready.rawValue }.count
    let backlogCount = [savedW1, savedW2].filter { $0.status == ProjectTaskStatus.backlog.rawValue }.count
    #expect(readyCount <= 1, "Sequential mode must not promote more than 1 task when at capacity limit")
    #expect(backlogCount >= 1, "At least one surplus waiting task must stay in backlog in sequential mode")
}
