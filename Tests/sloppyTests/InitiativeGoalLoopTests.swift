import Foundation
import Testing
import AgentRuntime
#if canImport(CSQLite3)
import CSQLite3
#endif
@testable import Protocols
@testable import sloppy

@Suite
struct InitiativeGoalLoopTests {
    private func fixture(limit: Int = 3, withTask: Bool = false) async -> (CoreService, ProjectRecord, InitiativeRecord) {
        let service = CoreService(config: .test, persistenceBuilder: InMemoryCorePersistenceBuilder())
        await service.waitForStartup()
        let projectID = "goals-\(UUID().uuidString.lowercased())"
        let goal = InitiativeRecord(
            id: "goal", projectID: projectID, title: "Verify export", goal: "Export every record.",
            phase: .verifying, executionMode: .singleAgent, successMetrics: ["Two rows", "Valid JSON"],
            constraints: ["Use offline fixtures"], metadata: ["sloppy.goalMode": "enabled", "sloppy.goalStepLimit": String(limit)]
        )
        let task = ProjectTask(id: "export", title: goal.title, description: "", priority: "medium", status: "done",
                               initiativeID: goal.id, createdBy: "initiative")
        let project = ProjectRecord(id: projectID, name: "Goal", description: "", channels: [],
                                    tasks: withTask ? [task] : [],
                                    autopilotSettings: ProjectAutopilotSettings(defaultAgentId: "builder"))
        await service.store.saveProject(project)
        await service.store.saveInitiative(goal)
        return (service, project, goal)
    }

    private func evidence(_ service: CoreService, project: ProjectRecord) async -> String {
        let comment = await service.addTaskComment(
            projectID: project.id, taskID: "export",
            request: TaskCommentCreateRequest(content: "Parsed two rows of valid JSON.", authorActorId: "builder", kind: .result)
        )
        return comment.id
    }

    @Test
    func firstStepIsDurableScopedAndCreatedOnlyOnce() async throws {
        let (service, project, goal) = await fixture()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask { await service.advanceGoal(goal) { _ in Issue.record("No evidence to evaluate yet"); return nil } }
            }
        }
        let saved = try #require(await service.store.project(id: project.id))
        #expect(saved.tasks.count == 1)
        let first = try #require(saved.tasks.first)
        #expect(first.initiativeID == goal.id)
        #expect(first.description.contains("Use offline fixtures"))
        #expect(first.description.contains("Two rows"))
        #expect(first.statusValue == .backlog)
        #expect(await service.store.getInitiative(projectID: project.id, initiativeID: goal.id)?.goalStepsUsed == 1)
    }

    #if canImport(CSQLite3)
    @Test
    func onlyLinkedTaskDecisionsResolveAfterReopeningSQLite() async throws {
        let config = CoreConfig.test
        let service = CoreService(config: config)
        await service.waitForStartup()
        let goal = InitiativeRecord(id: "goal", projectID: "links", title: "Test", goal: "Export",
                                    phase: .needsUserDecision, executionMode: .singleAgent)
        await service.store.saveInitiative(goal)
        let task = ProjectTask(id: "T-1", title: "Export", description: "", priority: "medium",
                               status: "waiting_input", initiativeID: goal.id)
        let question = try #require(await service.ensureInitiativeDecisionPacket(
            projectID: goal.projectID, task: task, kind: .waitingInput, summary: "Missing input",
            rationale: "No rows", requestedAction: "Supply data", resumePoint: nil
        ))
        await service.store.saveDecisionPacket(.init(
            id: "global", projectID: goal.projectID, initiativeID: goal.id, summary: "Also review T-1",
            rationale: "Separate decision", requestedAction: "Verify", status: "open"
        ))

        let next = CoreService(config: config)
        await next.waitForStartup()
        let resolved = await next.resolveOpenDecisionPacketsForTask(projectID: goal.projectID, task: task)
        #expect(resolved.map(\.id) == [question.id])
        let reopened = DefaultCorePersistenceBuilder().makeStore(config: config)
        let packets = await reopened.listDecisionPackets(projectID: goal.projectID, initiativeID: goal.id)
        #expect(packets.first { $0.id == question.id }?.taskID == task.id)
        #expect(packets.first { $0.id == "global" }?.status == "open")
    }

    @Test
    func sqliteCommitsTheStepAndItsBudgetTogether() async throws {
        let config = CoreConfig.test
        let service = CoreService(config: config)
        await service.waitForStartup()
        let project = ProjectRecord(id: "transaction", name: "Goal", description: "", channels: [], tasks: [],
                                    autopilotSettings: ProjectAutopilotSettings(defaultAgentId: "builder"))
        let goal = InitiativeRecord(id: "export", projectID: project.id, title: "Verify export", goal: "Export every record.",
                                    phase: .intake, executionMode: .singleAgent, successMetrics: ["Two rows"],
                                    constraints: [], metadata: ["sloppy.goalMode": "enabled"])
        await service.store.saveProject(project)
        await service.store.saveInitiative(goal)
        let persisted = try #require(await service.store.getInitiative(projectID: project.id, initiativeID: goal.id))
        var db: OpaquePointer?
        try #require(sqlite3_open(config.sqlitePath, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 2_000)
        let fail = """
        CREATE TRIGGER reject_test_task BEFORE INSERT ON dashboard_project_tasks
        BEGIN SELECT RAISE(ABORT, 'simulated failure'); END;
        """
        try #require(sqlite3_exec(db, fail, nil, nil, nil) == SQLITE_OK)
        await service.advanceGoal(persisted) { _ in nil }
        #expect(await service.store.getInitiative(projectID: project.id, initiativeID: goal.id) == persisted)
        #expect(await service.store.project(id: project.id)?.tasks.isEmpty == true)
        try #require(sqlite3_exec(db, "DROP TRIGGER reject_test_task", nil, nil, nil) == SQLITE_OK)
        await service.advanceGoal(persisted) { _ in nil }
        await service.advanceGoal(persisted) { _ in nil }
        let reopened = DefaultCorePersistenceBuilder().makeStore(config: config)
        #expect(await reopened.project(id: project.id)?.tasks.count == 1)
        #expect(await reopened.getInitiative(projectID: project.id, initiativeID: goal.id)?.goalStepsUsed == 1)
    }
    #endif

    @Test
    func interruptedWorkerPausesGoalUntilItsTaskIsInspected() async throws {
        let (service, initial, goal) = await fixture(withTask: true)
        await service.runtime.updateWorkerExecutor(AutonomyWaitingExecutor())
        var project = initial
        project.channels = [ProjectChannel(id: "main", title: "Main", channelId: "channel")]
        project.tasks[0].status = ProjectTaskStatus.inProgress.rawValue
        project.tasks[0].dispatch = .init(workerID: "worker", phase: .executing)
        await service.store.saveProject(project)
        let interruption = ExecutionOutcome(state: .interrupted, category: .provider, code: "interrupted",
                                            retryable: true, requiresReconciliation: true)
        let event = EventEnvelope(messageType: .workerFailed, channelId: "channel", taskId: "export", workerId: "worker",
                                  payload: .object(["executionOutcome": try JSONValueCoder.encode(interruption)]))
        await service.handleVisorEvent(event)
        let deadline = ContinuousClock.now + .seconds(10)
        while await service.store.getInitiative(projectID: project.id, initiativeID: goal.id)?.phase != .blocked,
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let blocked = try #require(await service.store.getInitiative(projectID: project.id, initiativeID: goal.id))
        #expect(blocked.phase == .blocked)
        #expect(blocked.blockedGoalTaskID == "export")
        #expect(await service.runtime.workerSnapshots().isEmpty)

        _ = try await service.updateProjectTask(projectID: project.id, taskID: "export", request: .init(status: "ready"))
        let resumed = try #require(await service.store.getInitiative(projectID: project.id, initiativeID: goal.id))
        #expect(resumed.allowsGoalWork)
        #expect(resumed.blockedGoalTaskID == nil)
        #expect(resumed.goalStepsUsed == goal.goalStepsUsed)
        #expect(await service.runtime.workerSnapshots().map(\.taskId) == ["export"])
    }

    @Test
    func statusAloneCannotCloseAnAutonomousGoal() async throws {
        let (service, project, goal) = await fixture(withTask: true)
        await service.reconcileInitiativeCompletion(projectID: project.id, initiativeID: goal.id)
        #expect(await service.store.getInitiative(projectID: project.id, initiativeID: goal.id)?.phase == .verifying)
        await service.advanceGoal(goal) { _ in Issue.record("No model call without evidence"); return nil }
        let current = try #require(await service.store.getInitiative(projectID: project.id, initiativeID: goal.id))
        #expect(current.phase == .needsUserDecision)
        await service.advanceGoal(current) { _ in Issue.record("Paused goal"); return nil }
        #expect(await service.store.listDecisionPackets(projectID: project.id, initiativeID: goal.id).count == 1)
    }

    @Test
    func aVerifiedGoalMustCiteEveryMetric() async throws {
        let (service, project, goal) = await fixture(withTask: true)
        let id = await evidence(service, project: project)
        await service.advanceGoal(goal) { prompt in
            #expect(prompt.contains("Parsed two rows"))
            return """
            {"verdict":"achieved","reason":"Both checks passed.",
             "citations":[{"metric":0,"resultID":"\(id)"},{"metric":1,"resultID":"\(id)"}]}
            """
        }
        let current = try #require(await service.store.getInitiative(projectID: project.id, initiativeID: goal.id))
        #expect(current.phase == .done)
        #expect(current.metadata["sloppy.goalCitations"]?.contains(id) == true)
        #expect(current.metadata["sloppy.goalCitations"]?.contains(#""taskID":"export""#) == true)
        await service.advanceGoal(current) { _ in Issue.record("Finished goal"); return nil }
    }

    @Test(arguments: [
        #"{"verdict":"achieved","reason":"Done","citations":[{"metric":0,"resultID":"unknown"}]}"#,
        #"{"verdict":"next","reason":"Redo","title":"Verify export","objective":"Repeat"}"#,
        #"{"verdict":"needs_input","reason":"Choose a destination"}"#,
        "not a structured decision"
    ])
    func invalidOrUnverifiedDecisionsStopForInput(_ answer: String) async throws {
        let (service, project, goal) = await fixture(withTask: true)
        _ = await evidence(service, project: project)
        await service.advanceGoal(goal) { _ in answer }
        #expect(await service.store.getInitiative(projectID: project.id, initiativeID: goal.id)?.phase == .needsUserDecision)
        #expect(await service.store.project(id: project.id)?.tasks.count == 1)
    }

    @Test(arguments: [1, 2])
    func nextStepRespectsBudget(_ limit: Int) async throws {
        let (service, project, goal) = await fixture(limit: limit, withTask: true)
        _ = await evidence(service, project: project)
        await service.advanceGoal(goal) { _ in
            #"{"verdict":"next","reason":"Test a new case.","title":"Check encoding","objective":"Verify Unicode output."}"#
        }
        let current = try #require(await service.store.getInitiative(projectID: project.id, initiativeID: goal.id))
        let tasks = try #require(await service.store.project(id: project.id)?.tasks)
        #expect(tasks.count == limit)
        #expect(tasks.allSatisfy { $0.initiativeID == goal.id })
        #expect(current.phase == (limit == 1 ? .needsUserDecision : .executing))
    }

    @Test
    func userPauseWhileEvaluatingDiscardsLateDecision() async throws {
        let (service, project, goal) = await fixture(withTask: true)
        _ = await evidence(service, project: project)
        await service.advanceGoal(goal) { _ in
            var paused = goal
            paused.metadata["sloppy.goalMode"] = "paused"
            await service.store.saveInitiative(paused)
            return #"{"verdict":"next","reason":"Test next.","title":"Next","objective":"Execute new step."}"#
        }
        #expect(await service.store.project(id: project.id)?.tasks.count == 1)
        #expect(await service.store.getInitiative(projectID: project.id, initiativeID: goal.id)?.goalMode == .paused)
    }
}
