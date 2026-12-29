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
    _ service: CoreService, projectID: String = "pilot", taskID: String,
    timeout: Duration = .seconds(8), matches: (KanbanQueueRun) -> Bool
) async throws -> KanbanQueueRun {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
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

private actor ReviewFixtureProvider: ModelProvider {
    nonisolated let id = "kanban-review-fixture"
    nonisolated let supportedModels = ["mock:test-model"]
    let verdicts: [String]
    private var prompts: [String] = []

    init(_ verdicts: [String]) { self.verdicts = verdicts }

    func createLanguageModel(for modelName: String) async throws -> any LanguageModel {
        ReviewFixtureModel(provider: self)
    }

    func respond(prompt: String) throws -> String {
        let index = prompts.count
        prompts.append(prompt)
        guard verdicts.indices.contains(index) else { throw ProjectAutopilotPlanner.PlannerError.emptyOutput }
        if verdicts[index] == "unreachable" { throw URLError(.cannotConnectToHost) }
        return "{\"verdict\":\"\(verdicts[index])\",\"summary\":\"Fix fixture assertion\"}"
    }

    func requestPrompts() -> [String] { prompts }
}

private struct ReviewFixtureModel: LanguageModel {
    typealias UnavailableReason = Never
    let provider: ReviewFixtureProvider

    func respond<Content>(
        within session: LanguageModelSession, to prompt: Prompt, generating type: Content.Type,
        includeSchemaInPrompt: Bool, options: GenerationOptions
    ) async throws -> LanguageModelSession.Response<Content> where Content: Generable {
        let raw = try await provider.respond(prompt: prompt.description)
        guard let content = raw as? Content else { throw ProjectAutopilotPlanner.PlannerError.emptyOutput }
        return .init(content: content, rawContent: GeneratedContent(raw), transcriptEntries: [])
    }

    func streamResponse<Content>(
        within session: LanguageModelSession, to prompt: Prompt, generating type: Content.Type,
        includeSchemaInPrompt: Bool, options: GenerationOptions
    ) -> sending LanguageModelSession.ResponseStream<Content> where Content: Generable {
        .init(stream: AsyncThrowingStream { $0.finish() })
    }
}

private actor ReviewFixtureWorker: WorkerExecutor {
    enum Result { case submit, transient, ambiguous, unverified }
    let results: [Result]
    private var launches: [(String, WorkerTaskSpec)] = []

    init(_ results: [Result]) { self.results = results }

    func execute(workerId: String, spec: WorkerTaskSpec) async throws -> WorkerExecutionResult {
        let result = results[launches.count % results.count]
        launches.append((workerId, spec))
        if result == .transient || result == .ambiguous {
            throw AgentRunnerModelError(detail: "Provider unavailable", outcome: .init(state: .failed, category: .provider,
                code: "fixture", retryable: true, requiresReconciliation: result == .ambiguous),
                payload: ["kanbanNoToolsInvoked": .bool(result == .transient)])
        }
        let root = URL(fileURLWithPath: try #require(spec.workingDirectory))
        try "review-fixture-change-\(launches.count)\n".write(to: root.appendingPathComponent("note.txt"), atomically: true, encoding: .utf8)
        return .completed(summary: "Fixture complete", payload: [
            "delegateFinish": .object(["finished": .bool(true), "status": .string("completed"), "summary": .string("Fixture verified")]),
            "kanbanVerification": .array(result == .unverified ? [] : [.object([
                "verificationEvidence": .object(["kind": .string("test"), "command": .string("fixture-check"), "exitCode": .number(0)])
            ])])
        ])
    }

    func route(workerId: String, spec: WorkerTaskSpec, message: String) async throws -> WorkerRouteExecutionResult {
        .failed(error: "Unexpected route")
    }
    func cancel(workerId: String, spec: WorkerTaskSpec) async {}
    func calls() -> [(String, WorkerTaskSpec)] { launches }
}

private func setupKanbanReview(_ service: CoreService, repo: URL, provider: ReviewFixtureProvider, worker: ReviewFixtureWorker) async throws {
    _ = try await installQueueExecutor(in: service)
    _ = try await service.createAgent(.init(id: "reviewer", displayName: "Reviewer", role: "Independent fixture reviewer"))
    await service.runtime.updateWorkerExecutor(worker)
    await service.overrideModelProviderForTests(provider, defaultModel: nil)
    var project = queueProject(tasks: [queueCard("target")])
    project.repoPath = repo.path
    project.reviewSettings = .init(enabled: true, approvalMode: .human)
    project.autopilotSettings.reviewerAgentId = "reviewer"
    await service.store.saveProject(project)
}

private func reviewFixtureRepo(_ url: URL) async throws -> String {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    // The repo is private until initialization finishes. Avoid replacing a
    // freshly created file while Windows still has a handle open on it.
    try "original\n".write(to: url.appendingPathComponent("note.txt"), atomically: false, encoding: .utf8)
    for args in [["init", "-b", "main"], ["add", "note.txt"], ["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-m", "base"]] {
        let value = try await runForegroundProcess(command: "git", arguments: args, cwd: url, timeoutMs: 10_000, maxOutputBytes: 16_384)
        try #require(value.asObject?["exitCode"]?.asInt == 0, "Git fixture failed: \(value)")
    }
    return try await GitWorktreeService().resolveRevision(repoPath: url.path, reference: "HEAD")
}

@Test
func kanbanAutopilotReviewRetriesAndRepairsWithoutPublishing() async throws {
    let config = CoreConfig.test
    let service = CoreService(config: config, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let repo = await service.workspaceRootURL.appendingPathComponent("fixture-repo")
    let base = try await reviewFixtureRepo(repo)
    let provider = ReviewFixtureProvider(["unreachable", "changes_requested", "approved"])
    let worker = ReviewFixtureWorker([.transient, .submit, .submit])
    try await setupKanbanReview(service, repo: repo, provider: provider, worker: worker)
    let run = try await service.enqueueKanbanTask(projectID: "pilot", taskID: "target", request: .init(intent: .execute))
    // Multiple rounds of Git checkout, diff and repair launch real subprocesses.
    let finished = try await queueUntil(service, taskID: "target", timeout: .seconds(30)) { $0.isTerminal }
    #expect(finished.phase == .completed)
    #expect(finished.id == run.id)
    #expect(finished.executionAttempts?.map(\.state) == [.retry, .submitted, .submitted])
    #expect(finished.reviewAttempts?.map(\.verdict) == [nil, .changesRequested, .approved])
    let prompts = await provider.requestPrompts()
    #expect(prompts.count == 3 && prompts.allSatisfy { $0.contains("fixture-check") && $0.contains("independent review-only agent reviewer") })
    #expect(prompts.last?.contains("+review-fixture-change-3") == true)
    let calls = await worker.calls()
    #expect(calls.count == 3 && Set(calls.map(\.0)).count == 3)
    #expect(Set(calls.compactMap { $0.1.workingDirectory }).count == 1)
    #expect(calls.last?.1.objective.contains("Fix fixture assertion") == true)
    #expect(try await GitWorktreeService().resolveRevision(repoPath: repo.path, reference: "HEAD") == base)
    #expect(try String(contentsOf: repo.appendingPathComponent("note.txt"), encoding: .utf8) == "original\n")
    await #expect(throws: CoreService.ProjectError.conflict) { try await service.approveTask(projectID: "pilot", taskID: "target") }
    #expect(try await service.enqueueKanbanTask(projectID: "pilot", taskID: "target", request: .init(intent: .execute)).id == run.id)
    await service.stop()
}

@Test(arguments: ["ambiguous", "unverified", "review-limits", "worker-limit"])
func kanbanAutopilotReviewEscalatesInsteadOfReplaying(scenario: String) async throws {
    let service = CoreService(config: .test, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let repo = await service.workspaceRootURL.appendingPathComponent("fixture-repo")
    _ = try await reviewFixtureRepo(repo)
    let provider = ReviewFixtureProvider(scenario == "review-limits" ? ["changes_requested", "changes_requested"] : ["approved"])
    let result: ReviewFixtureWorker.Result = switch scenario {
    case "ambiguous": .ambiguous
    case "unverified": .unverified
    case "worker-limit": .transient
    default: .submit
    }
    let worker = ReviewFixtureWorker([result])
    try await setupKanbanReview(service, repo: repo, provider: provider, worker: worker)
    _ = try await service.enqueueKanbanTask(projectID: "pilot", taskID: "target", request: .init(intent: .execute))
    let finished = try await queueUntil(service, taskID: "target", timeout: .seconds(30)) { $0.isTerminal }
    #expect(finished.phase == .blocked)
    let reason: KanbanQueueRun.Reason = switch scenario {
    case "ambiguous": .reconciliationRequired
    case "worker-limit": .executionFailed
    default: .reviewFailed
    }
    #expect(finished.reason == reason)
    #expect(await worker.calls().count == (scenario == "review-limits" || scenario == "worker-limit" ? 2 : 1))
    #expect(await service.store.project(id: "pilot")?.tasks.first?.statusValue == .blocked)
    await service.stop()
}

@Test(arguments: [false, true])
func kanbanAutopilotRecoveryReconcilesReservedWorkerWithoutRelaunch(terminalEvent: Bool) async throws {
    let config = CoreConfig.test
    let original = CoreService(config: config, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let repo = await original.workspaceRootURL.appendingPathComponent("fixture-repo")
    let base = try await reviewFixtureRepo(repo)
    let worker = ReviewFixtureWorker([.submit])
    let firstProvider = ReviewFixtureProvider([])
    try await setupKanbanReview(original, repo: repo, provider: firstProvider, worker: worker)
    var project = try #require(await original.store.project(id: "pilot"))
    let root = await original.defaultWorktreeRootPath(projectID: "pilot")
    let checkout = try await GitWorktreeService().createWorktree(repoPath: repo.path, taskId: "target", baseBranch: base, worktreeRootPath: root)
    project.tasks[0].worktreeBranch = checkout.branchName
    project.tasks[0].status = "in_progress"
    project.tasks[0].claimedAgentId = "builder"
    try "resume-fixture\n".write(toFile: checkout.worktreePath + "/note.txt", atomically: true, encoding: .utf8)
    var run = KanbanQueueRun(projectId: "pilot", taskId: "target", intent: .execute)
    run.phase = .running
    run.reviewRequired = true
    run.currentTaskId = "target"
    run.executorAgentId = "builder"
    run.reviewerAgentId = "reviewer"
    let attempt = KanbanExecutionAttempt(taskId: "target", channelId: "pilot-channel", baseRevision: base)
    run.executionAttempts = [attempt]
    try await original.saveKanbanQueueRun(run)
    await original.stop()

    let recovered = CoreService(config: config, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let provider = ReviewFixtureProvider(["approved"])
    await recovered.waitForStartup(dispatchReadyTasks: false)
    await recovered.runtime.updateWorkerExecutor(worker)
    await recovered.overrideModelProviderForTests(provider, defaultModel: nil)
    if terminalEvent {
        await recovered.store.persist(event: .init(messageType: .workerCompleted, channelId: attempt.channelId,
            taskId: attempt.taskId, workerId: attempt.workerId, payload: .object([
                "delegateFinish": .object(["finished": .bool(true), "status": .string("completed"), "summary": .string("Fixture complete")]),
                "kanbanVerification": .array([.object(["verificationEvidence": .object(["kind": .string("test"), "command": .string("restart-fixture")])])])
            ])))
    }
    await recovered.store.saveProject(project)
    let result = try await queueUntil(recovered, taskID: "target") { $0.isTerminal }
    #expect(result.id == run.id)
    #expect(result.executionAttempts?.map(\.workerId) == [attempt.workerId])
    #expect(result.phase == (terminalEvent ? .completed : .blocked))
    #expect(result.reason == (terminalEvent ? nil : .reconciliationRequired))
    #expect(await worker.calls().isEmpty)
    #expect(await provider.requestPrompts().count == (terminalEvent ? 1 : 0))
    await recovered.stop()
}

@Test
func kanbanAutopilotReviewReadsActualUndecoratedVerificationResults() throws {
    let call = AgentSessionEvent(agentId: "builder", sessionId: "fixture", type: .toolCall,
        toolCall: .init(tool: "runtime.exec", arguments: ["command": .string("make"), "arguments": .array([.string("test")])]))
    let outcome = AgentSessionEvent(agentId: "builder", sessionId: "fixture", type: .toolResult,
        toolResult: .init(tool: "runtime.exec", ok: true, data: .object(["exitCode": .number(0)]), callEventId: call.id))
    let evidence = CoreService.kanbanWorkerEvidence([call, outcome])
    let check = try #require(evidence["kanbanVerification"]?.asArray?.first?.asObject?["verificationEvidence"]?.asObject)
    #expect(check["kind"]?.asString == "test")
    #expect(check["command"]?.asString == "make")
    #expect(check["exitCode"]?.asInt == 0)
    #expect(evidence["kanbanRequiresReconciliation"]?.asBool == false)
    #expect(CoreService.kanbanWorkerEvidence([call])["kanbanRequiresReconciliation"]?.asBool == true)
}
