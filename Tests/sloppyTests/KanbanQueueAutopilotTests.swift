import Foundation
import AgentRuntime
import AnyLanguageModel
import PluginSDK
import Protocols
import Testing
@testable import sloppy

private actor QueuePlannerProvider: ModelProvider {
    nonisolated let id = "kanban-fixture"
    nonisolated let supportedModels = ["mock:test-model"]
    private var count = 0

    func createLanguageModel(for modelName: String) async throws -> any LanguageModel {
        count += 1
        return QueuePlannerModel()
    }

    func calls() -> Int { count }
}

private struct QueuePlannerModel: LanguageModel {
    typealias UnavailableReason = Never

    func respond<Content>(
        within session: LanguageModelSession, to prompt: Prompt, generating type: Content.Type,
        includeSchemaInPrompt: Bool, options: GenerationOptions
    ) async throws -> LanguageModelSession.Response<Content> where Content: Generable {
        let output = prompt.description.contains("fixture-answer-731") ? """
        {"subtasks":[
          {"id":"second","title":"Verify outcome","description":"Check result","dependsOn":["first"]},
          {"id":"first","title":"Implement change","description":"Make change"}
        ]}
        """ : #"{"clarification":"Which fixture should we use?"}"#
        guard let content = output as? Content else { throw ProjectAutopilotPlanner.PlannerError.emptyOutput }
        return .init(content: content, rawContent: GeneratedContent(output), transcriptEntries: [])
    }

    func streamResponse<Content>(
        within session: LanguageModelSession, to prompt: Prompt, generating type: Content.Type,
        includeSchemaInPrompt: Bool, options: GenerationOptions
    ) -> sending LanguageModelSession.ResponseStream<Content> where Content: Generable {
        .init(stream: AsyncThrowingStream { $0.finish() })
    }
}

private actor QueueWorkerFixture: WorkerExecutor {
    private var taskIDs: [String] = []

    func execute(workerId: String, spec: WorkerTaskSpec) async throws -> WorkerExecutionResult {
        taskIDs.append(spec.taskId)
        return .completed(summary: "Fixture verified", payload: ["delegateFinish": .object([
            "finished": .bool(true), "status": .string("completed"), "summary": .string("Fixture verified")
        ])])
    }

    func route(workerId: String, spec: WorkerTaskSpec, message: String) async throws -> WorkerRouteExecutionResult {
        .failed(error: "Unexpected route")
    }

    func cancel(workerId: String, spec: WorkerTaskSpec) async {}

    func calls() -> [String] { taskIDs }
}

private func queueCard(_ id: String, dependencies: [String] = [], parent: String? = nil, actorID: String = "agent:builder") -> ProjectTask {
    ProjectTask(id: id, title: id, description: "Fixture card", priority: "medium",
                status: ProjectTaskStatus.backlog.rawValue, kind: .execution, actorId: actorID, parentTaskId: parent,
                dependsOnTaskIds: dependencies)
}

private func queueProject(_ id: String = "pilot", tasks: [ProjectTask]) -> ProjectRecord {
    ProjectRecord(
        id: id, name: id, description: "",
        channels: [ProjectChannel(id: "pilot-channel", title: "Pilot", channelId: "pilot-channel")],
        tasks: tasks, autopilotSettings: .init(enabled: false)
    )
}

private func installQueueExecutor(in service: CoreService) async throws -> QueueWorkerFixture {
    await service.waitForStartup(dispatchReadyTasks: false)
    _ = try await service.createAgent(.init(id: "builder", displayName: "Builder", role: "Test executor"))
    _ = try await service.updateActorBoard(request: .init(nodes: [
        .init(id: "human:pilot", displayName: "Pilot", kind: .human, channelId: "pilot-channel"),
        .init(id: "agent:builder", displayName: "Builder", kind: .agent, linkedAgentId: "builder", channelId: "agent:builder")
    ], links: [
        .init(id: "pilot-task-link", sourceActorId: "human:pilot", targetActorId: "agent:builder", direction: .oneWay, communicationType: .task)
    ], teams: []))
    let worker = QueueWorkerFixture()
    await service.runtime.updateWorkerExecutor(worker)
    return worker
}

private func queueUntil(
    _ service: CoreService, projectID: String = "pilot", taskID: String, matches: (KanbanQueueRun) -> Bool
) async throws -> KanbanQueueRun {
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(8)
    repeat {
        await service.processKanbanQueue()
        let run = try await service.getKanbanQueueRun(projectID: projectID, taskID: taskID)
        if matches(run) { return run }
        try await Task.sleep(for: .milliseconds(30))
    } while clock.now < deadline
    let run = try await service.getKanbanQueueRun(projectID: projectID, taskID: taskID)
    try #require(matches(run), "Unexpected queue state: \(run)")
    return run
}

@Test
func kanbanAutopilotExecuteWaitsForDependenciesAndDoesNotDecompose() async throws {
    let service = CoreService(config: .test, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let worker = try await installQueueExecutor(in: service)
    let provider = QueuePlannerProvider()
    await service.overrideModelProviderForTests(provider, defaultModel: nil)
    let project = queueProject(tasks: [queueCard("gate"), queueCard("target", dependencies: ["gate"]), queueCard("unrelated")])
    await service.store.saveProject(project)

    let optIn = try await service.enqueueKanbanTask(projectID: project.id, taskID: "target", request: .init(intent: .execute))
    let waiting = try await queueUntil(service, taskID: "target") { $0.reason == .dependencies }
    #expect(waiting.message?.contains("gate") == true)
    #expect(await worker.calls().isEmpty)

    _ = try await service.updateProjectTask(projectID: project.id, taskID: "gate", request: .init(status: "done"))
    let done = try await queueUntil(service, taskID: "target") { $0.phase == .completed }
    #expect(done.id == optIn.id)
    #expect(done.childTaskIds.isEmpty)
    #expect(await worker.calls() == ["target"])
    #expect(await provider.calls() == 0)
    #expect(await service.store.project(id: project.id)?.tasks.first { $0.id == "unrelated" }?.status == "backlog")
    await service.stop()
}

@Test
func kanbanAutopilotClarificationResumesSamePlanAndRunsDAGOnce() async throws {
    let service = CoreService(config: .test, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let worker = try await installQueueExecutor(in: service)
    let provider = QueuePlannerProvider()
    await service.overrideModelProviderForTests(provider, defaultModel: nil)
    let project = queueProject(tasks: [queueCard("goal"), queueCard("unrelated")])
    let otherProject = queueProject("other", tasks: [queueCard("other-card")])
    await service.store.saveProject(project)
    await service.store.saveProject(otherProject)

    let optIn = try await service.enqueueKanbanTask(projectID: project.id, taskID: "goal", request: .init(intent: .decompose))
    let waiting = try await queueUntil(service, taskID: "goal") { $0.reason == .clarification }
    let repeated = try await service.enqueueKanbanTask(projectID: project.id, taskID: "GOAL", request: .init(intent: .decompose))
    #expect(repeated.id == optIn.id && waiting.id == optIn.id)
    #expect(waiting.childTaskIds.isEmpty)
    #expect(await worker.calls().isEmpty)
    await #expect(throws: CoreService.KanbanQueueAdmissionError.occupied) {
        try await service.enqueueKanbanTask(projectID: otherProject.id, taskID: "other-card", request: .init(intent: .execute))
    }

    _ = try await service.answerTaskClarification(projectID: project.id, taskID: "goal", clarificationID: try #require(waiting.clarificationId), request: .init(note: "fixture-answer-731"))
    let firstReview = try await queueUntil(service, taskID: "goal") { $0.reason == .review }
    let saved = try #require(await service.store.project(id: project.id))
    let first = try #require(saved.tasks.first { $0.title == "Implement change" })
    let second = try #require(saved.tasks.first { $0.title == "Verify outcome" })
    #expect(firstReview.id == optIn.id)
    #expect(first.status == "needs_review")
    #expect(second.status == "backlog")
    #expect(second.dependsOnTaskIds == [first.id])
    #expect(await worker.calls() == [first.id])

    _ = try await service.updateProjectTask(projectID: project.id, taskID: first.id, request: .init(status: "done"))
    let secondReview = try await queueUntil(service, taskID: "goal") { $0.reason == .review && $0.currentTaskId == second.id }
    _ = try await service.updateProjectTask(projectID: project.id, taskID: second.id, request: .init(status: "done"))
    let done = try await queueUntil(service, taskID: "goal") { $0.phase == .completed }
    #expect(done.id == secondReview.id && done.id == optIn.id)
    #expect(await worker.calls() == [first.id, second.id])
    #expect(await provider.calls() == 2)
    #expect(await service.store.project(id: project.id)?.tasks.filter { $0.parentTaskId == "goal" }.count == 2)
    await service.stop()
}

@Test
func kanbanAutopilotReusesChildrenAndExplainsInvalidExecutor() async throws {
    let service = CoreService(config: .test, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let worker = try await installQueueExecutor(in: service)
    let provider = QueuePlannerProvider()
    await service.overrideModelProviderForTests(provider, defaultModel: nil)
    let project = queueProject(tasks: [queueCard("goal"), queueCard("existing", parent: "goal", actorID: "agent:missing")])
    await service.store.saveProject(project)

    let started = try await service.enqueueKanbanTask(projectID: project.id, taskID: "goal", request: .init(intent: .decompose))
    let waiting = try await queueUntil(service, taskID: "goal") { $0.reason == .executor }
    #expect(waiting.id == started.id && waiting.childTaskIds == ["existing"])
    #expect(waiting.message?.contains("existing") == true)
    #expect(await worker.calls().isEmpty)
    #expect(await provider.calls() == 0)
    await service.stop()
}

@Test(arguments: ["missing", "child"])
func kanbanAutopilotRejectsMissingOrCyclicDependencies(dependency: String) async throws {
    let service = CoreService(config: .test, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let project = queueProject(tasks: [queueCard("goal"), queueCard("child", dependencies: [dependency], parent: "goal")])
    await service.store.saveProject(project)
    _ = try await service.enqueueKanbanTask(projectID: project.id, taskID: "goal", request: .init(intent: .decompose))
    let blocked = try await queueUntil(service, taskID: "goal") { $0.phase == .blocked }
    #expect(blocked.reason == .invalidGraph)
    #expect(blocked.message?.contains(dependency) == true)
    #expect(await service.workerSnapshots().isEmpty)
    await service.stop()
}
