import Foundation
import Testing
import AgentRuntime
@testable import Protocols
@testable import sloppy

@Suite
struct ProjectDispatchTests {
    private func task(_ id: String, _ status: ProjectTaskStatus = .ready) -> ProjectTask {
        ProjectTask(id: id, title: id, description: "", priority: "medium", status: status.rawValue)
    }

    private func board(_ tasks: [ProjectTask]) -> ProjectRecord {
        ProjectRecord(
            id: "dispatch-\(UUID().uuidString.lowercased())", name: "Dispatch", description: "",
            channels: [ProjectChannel(id: "main", title: "Main", channelId: "channel")], tasks: tasks,
            autopilotSettings: ProjectAutopilotSettings(enabled: true, defaultAgentId: "builder")
        )
    }

    private func core() async -> CoreService {
        let service = CoreService(config: .test, persistenceBuilder: InMemoryCorePersistenceBuilder())
        await service.waitForStartup()
        await service.runtime.updateWorkerExecutor(AutonomyWaitingExecutor())
        return service
    }

    @Test
    func emergencyStopReleasesAutopilotCapacity() async throws {
        let service = await core()
        let project = board([task("one")])
        await service.store.saveProject(project)
        await service.handleTaskBecameReady(projectID: project.id, taskID: "one")
        let active = try #require(await service.store.project(id: project.id))
        #expect(await service.autopilotActiveCount(project: active) == 1)
        let stopped = try await service.emergencyStopProject(projectID: project.id).project
        #expect(stopped.tasks.first?.statusValue == .cancelled)
        #expect(stopped.tasks.first?.dispatch?.phase == .settled)
        #expect(await service.autopilotActiveCount(project: stopped) == 0)
    }

    @Test
    func disabledAutopilotHoldsOnlyAutonomousInitiativeWork() async throws {
        let service = await core()
        var goalTask = task("goal-task")
        goalTask.initiativeID = "goal"
        var project = board([goalTask, task("other")])
        project.autopilotSettings.enabled = false
        await service.store.saveProject(project)
        await service.store.saveInitiative(.init(
            id: "goal", projectID: project.id, title: "Test", goal: "Verify",
            phase: .executing, executionMode: .singleAgent, metadata: ["sloppy.goalMode": "enabled"]
        ))
        #expect(await service.initiativePermitsPickup(project: project, task: goalTask) == false)
        #expect(await service.initiativePermitsPickup(project: project, task: project.tasks[1]))
        project.autopilotSettings.enabled = true
        #expect(await service.initiativePermitsPickup(project: project, task: goalTask))
    }

    @Test
    func manualRequeueRetiresTheOldWorkerBeforeReplacement() async throws {
        let service = await core()
        let project = board([task("one")])
        await service.store.saveProject(project)
        await service.handleTaskBecameReady(projectID: project.id, taskID: "one")
        let first = try #require(await service.runtime.workerSnapshots().first)
        _ = try await service.updateProjectTask(projectID: project.id, taskID: "one", request: .init(status: "ready"))
        let workers = await service.runtime.workerSnapshots()
        #expect(workers.first { $0.workerId == first.workerId }?.status == .failed)
        #expect(workers.filter { $0.status != .failed }.count == 1)
        let current = try #require(await service.store.project(id: project.id)?.tasks.first)
        #expect(current.dispatch?.workerID != first.workerId)
        #expect(current.dispatch?.phase == .executing)
    }

    @Test
    func thirtyTwoNotificationsProduceOneRunAndOneWorker() async throws {
        let service = await core()
        let project = board([task("one")])
        await service.store.saveProject(project)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<32 {
                group.addTask { await service.handleTaskBecameReady(projectID: project.id, taskID: "one") }
            }
        }
        let workers = await service.runtime.workerSnapshots().filter { $0.taskId == "one" }
        let runs = await service.listTaskRuns(projectID: project.id, taskID: "one")
        let current = try #require(await service.store.project(id: project.id)?.tasks.first)
        #expect(workers.count == 1)
        #expect(runs.count == 1)
        #expect(current.dispatch?.workerID == workers.first?.workerId)
        #expect(current.dispatch?.phase == .executing)
        #expect(runs.first?.workerId == current.dispatch?.workerID)
    }

    @Test
    func pickupHonorsPriorityAndDoesNotCountQueuedTicketsAsActive() async throws {
        let service = await core()
        var urgent = task("urgent")
        urgent.priority = "high"
        let project = board([task("normal"), urgent])
        await service.store.saveProject(project)
        let result = await service.runKanbanMaintenanceNow()
        #expect(result.dispatchAttemptedTaskIds.first == "urgent")
        let workers = await service.runtime.workerSnapshots()
        #expect(workers.map(\.taskId) == ["urgent"])
        #expect(await service.store.project(id: project.id)?.tasks.first?.statusValue == .ready)
    }

    @Test
    func readyRootsWaitForTheProjectSlotWithoutReplanning() async throws {
        let service = await core()
        var urgent = task("urgent")
        urgent.priority = "high"
        var project = board([task("active", .inProgress), task("normal"), urgent])
        project.autopilotSettings = .init(enabled: true, mode: .parallel, defaultAgentId: "builder", maxParallelTasks: 1)
        await service.store.saveProject(project)
        for id in ["normal", "urgent"] {
            await service.handleTaskBecameReady(projectID: project.id, taskID: id)
        }
        let full = try #require(await service.store.project(id: project.id))
        #expect(full.tasks.map(\.statusValue) == [.inProgress, .ready, .ready])
        #expect(await service.runtime.workerSnapshots().isEmpty)

        _ = try await service.updateProjectTask(projectID: project.id, taskID: "active",
                                                request: ProjectTaskUpdateRequest(status: "done"))
        let deadline = ContinuousClock.now + .seconds(10)
        while await service.runtime.workerSnapshots().isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let worker = try #require(await service.runtime.workerSnapshots().first)
        #expect(worker.taskId == "urgent")
        let occupied = try #require(await service.store.project(id: project.id))
        #expect(occupied.tasks.first { $0.id == "normal" }?.statusValue == .ready)
        let terminal = EventEnvelope(messageType: .workerFailed, channelId: "channel", taskId: "urgent",
                                     workerId: worker.workerId, payload: .object(["error": .string("Interrupted")]))
        await service.handleVisorEvent(terminal)
        let nextDeadline = ContinuousClock.now + .seconds(10)
        while await service.runtime.workerSnapshots().count < 2, ContinuousClock.now < nextDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let final = try #require(await service.store.project(id: project.id))
        #expect(final.tasks.count == 3)
        #expect(final.tasks.first { $0.id == "normal" }?.statusValue == .inProgress)
        #expect(await service.listTaskRuns(projectID: project.id, taskID: "normal").count == 1)
        #expect(await service.listTaskRuns(projectID: project.id, taskID: "urgent").count == 1)
    }

    @Test
    func freeSlotWakesOnlyOneWaitingTaskAcrossThreeAgents() async throws {
        let service = await core()
        let agents = ["builder", "writer", "tester"]
        for id in agents {
            _ = try await service.createAgent(.init(id: id, displayName: id, role: "Test", isSystem: false))
        }
        var project = board((1...7).map { task("job-\($0)") })
        project.actors = agents.map { "agent:\($0)" }
        let limits = ["builder": 1, "writer": 2, "tester": 3]
        project.autopilotSettings = .init(enabled: true, mode: .parallel, defaultAgentId: "builder",
                                          maxParallelTasks: 7, agentTaskLimits: limits)
        await service.store.saveProject(project)
        _ = await service.runKanbanMaintenanceNow()
        let full = try #require(await service.store.project(id: project.id))
        #expect(await service.taskAgentLoads(in: full) == limits)
        #expect(await service.runtime.workerSnapshots().count == 6)
        let queued = try #require(full.tasks.first { $0.statusValue == .ready })
        let running = try #require(full.tasks.first { $0.claimedAgentId == "writer" })
        let workerID = try #require(running.dispatch?.workerID)
        let event = EventEnvelope(messageType: .workerFailed, channelId: "channel", taskId: running.id, workerId: workerID,
                                  payload: .object(["error": .string("Interrupted")]))
        await service.handleVisorEvent(event)
        await service.handleVisorEvent(event)
        let deadline = ContinuousClock.now + .seconds(10)
        while await service.runtime.workerSnapshots().count < 7, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let resumed = try #require(await service.store.project(id: project.id))
        #expect(resumed.tasks.first { $0.id == queued.id }?.claimedAgentId == "writer")
        #expect(resumed.tasks.first { $0.id == running.id }?.statusValue == .blocked)
        #expect(await service.taskAgentLoads(in: resumed) == limits)
        #expect(await service.runtime.workerSnapshots().filter { $0.taskId == queued.id }.count == 1)
        #expect(await service.listTaskRuns(projectID: project.id, taskID: queued.id).count == 1)
    }

    @Test
    func unrelatedWorkspaceAgentCannotBypassTheProjectDefaultOrItsLimit() async throws {
        let service = await core()
        _ = try await service.createAgent(.init(id: "other", displayName: "Unrelated", role: "Test"))
        _ = try await service.createAgent(.init(id: "builder", displayName: "Builder", role: "Test"))
        var queued = task("queued")
        queued.createdBy = "autopilot"
        var project = board([queued])
        project.autopilotSettings.agentTaskLimits = ["builder": 0]
        await service.store.saveProject(project)
        await service.handleTaskBecameReady(projectID: project.id, taskID: queued.id)
        #expect(await service.runtime.workerSnapshots().isEmpty)
        #expect(await service.store.project(id: project.id)?.tasks.first?.statusValue == .ready)
        project.autopilotSettings.agentTaskLimits = ["builder": 1]
        await service.store.saveProject(project)
        await service.handleTaskBecameReady(projectID: project.id, taskID: queued.id)
        #expect(await service.store.project(id: project.id)?.tasks.first?.claimedAgentId == "builder")
    }

    @Test
    func saturatedAgentLeavesTaskQueuedAndArchivedWorkNeverLaunches() async throws {
        let service = await core()
        var hidden = task("archived")
        hidden.isArchived = true
        var project = board([task("queued"), hidden])
        project.autopilotSettings.agentTaskLimits = ["builder": 0]
        await service.store.saveProject(project)
        _ = await service.runKanbanMaintenanceNow()
        #expect(await service.runtime.workerSnapshots().isEmpty)
        #expect(await service.store.project(id: project.id)?.tasks.first?.statusValue == .ready)
        project.autopilotSettings.agentTaskLimits = ["builder": 1]
        await service.store.saveProject(project)
        _ = await service.runKanbanMaintenanceNow()
        #expect(await service.runtime.workerSnapshots().map(\.taskId) == ["queued"])
    }

    @Test
    func dependencyCompletionWakesDispatcherWithoutMaintenanceOrBulletin() async throws {
        let service = await core()
        var next = task("next", .backlog)
        next.dependsOnTaskIds = ["first"]
        let project = board([task("first", .inProgress), next])
        await service.store.saveProject(project)
        _ = try await service.updateProjectTask(projectID: project.id, taskID: "first",
                                                request: ProjectTaskUpdateRequest(status: "done"))
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while await service.runtime.workerSnapshots().isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await service.runtime.workerSnapshots().map(\.taskId) == ["next"])
        #expect(await service.runtime.bulletins().isEmpty)
    }

    @Test
    func lateCompletionCannotChangeNewClaim() async throws {
        let service = await core()
        var running = task("job", .inProgress)
        running.dispatch = .init(workerID: "current", phase: .executing)
        let project = board([running])
        await service.store.saveProject(project)
        let event = EventEnvelope(messageType: .workerCompleted, channelId: "channel", taskId: running.id,
                                  workerId: "old", payload: .object(["summary": .string("old response")]))
        await service.handleVisorEvent(event)
        #expect(await service.store.project(id: project.id) == project)
        #expect(await service.listTaskRuns(projectID: project.id, taskID: running.id).isEmpty)
    }

    @Test
    func sqliteColdStartRecoversOnlyUnstartedWorkAndQuarantinesUnknownResults() async throws {
        let config = CoreConfig.test
        var pending = task("prepared", .inProgress)
        pending.dispatch = .init(workerID: "pending", phase: .prepared)
        pending.routeHistory = [.init(actorId: "owner", agentId: "builder", reason: "delegate")]
        var uncertain = task("unknown", .inProgress)
        uncertain.dispatch = .init(workerID: "started", phase: .executing)
        var completed = task("completed", .inProgress)
        completed.dispatch = .init(workerID: "completed", phase: .executing)
        var project = board([pending, uncertain, completed, task("ready")])
        project.automaticTaskPickupEnabled = false
        project.autopilotSettings.agentTaskLimits = ["builder": 2]
        let store = DefaultCorePersistenceBuilder().makeStore(config: config)
        await store.saveProject(project)
        let result = EventEnvelope(
            messageType: .workerCompleted, channelId: "channel", taskId: "completed", workerId: "completed",
            payload: .object(["delegateFinish": .object(["finished": .bool(true), "status": .string("completed"),
                                                       "summary": .string("Evidence recorded")])])
        )
        await store.persist(event: result)
        let reopened = CoreService(config: config)
        await reopened.waitForStartup()
        let restored = try #require(await reopened.store.project(id: project.id))
        let tasks = Dictionary(uniqueKeysWithValues: restored.tasks.map { ($0.id, $0) })
        #expect(tasks["prepared"]?.statusValue == .ready)
        #expect(tasks["prepared"]?.routeHistory.count == 1)
        #expect(tasks["unknown"]?.statusValue == .blocked)
        #expect(tasks["unknown"]?.dispatch?.phase == .settled)
        #expect(tasks["completed"]?.statusValue == .needsReview)
        #expect(tasks["completed"]?.dispatch?.phase == .settled)
        #expect(tasks["ready"]?.statusValue == .ready)
        #expect(restored.autopilotSettings.agentTaskLimits["builder"] == 2)
        #expect(await reopened.runtime.workerSnapshots().allSatisfy { $0.status != .running && $0.status != .queued })
        let again = CoreService(config: config)
        await again.waitForStartup()
        #expect(await again.store.project(id: project.id) == restored)
    }

    @Test
    func sqliteRejectsStaleSnapshotsAndRollsBackPartialReplacement() async throws {
        let config = CoreConfig.test
        let store = DefaultCorePersistenceBuilder().makeStore(config: config)
        let original = board([task("a"), task("b")])
        await store.saveProject(original)
        let first = try #require(await store.project(id: original.id))
        var changed = first
        changed.tasks[0].title = "User edit"
        #expect(await store.replaceProject(changed, ifUnchanged: first))
        #expect(await !store.replaceProject(first, ifUnchanged: first))
        let saved = try #require(await store.project(id: original.id))
        var invalid = saved
        invalid.tasks.append(invalid.tasks[0])
        #expect(await !store.replaceProject(invalid, ifUnchanged: saved))
        let reopened = DefaultCorePersistenceBuilder().makeStore(config: config)
        #expect(await reopened.project(id: original.id) == saved)
    }

    @Test
    func reviewWaitsForItsOwnAgentAndSurvivesRestart() async throws {
        let config = CoreConfig.test
        let store = DefaultCorePersistenceBuilder().makeStore(config: config)
        var review = task("review", .needsReview)
        review.dispatch = .init(workerID: "review-id", phase: .prepared)
        review.claimedAgentId = "reviewer"
        var project = board([review])
        project.reviewSettings = .init(enabled: true, approvalMode: .agent)
        project.autopilotSettings.agentTaskLimits = ["reviewer": 0]
        await store.saveProject(project)
        let service = CoreService(config: config)
        await service.waitForStartup()
        await service.runtime.updateWorkerExecutor(AutonomyWaitingExecutor())
        #expect(await service.runtime.workerSnapshots().isEmpty)
        let saved = try #require(await service.store.project(id: project.id))
        #expect(saved.tasks.first?.dispatch == review.dispatch)
        var settings = saved.autopilotSettings
        settings.agentTaskLimits["reviewer"] = 1
        _ = try await service.updateProject(projectID: project.id, request: ProjectUpdateRequest(autopilotSettings: settings))
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while await service.runtime.workerSnapshots().first?.status != .waitingInput, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let workers = await service.runtime.workerSnapshots()
        #expect(workers.map(\.workerId) == ["review-id"])
        #expect(workers.first?.status == .waitingInput)
        #expect(workers.first?.channelId == "agent:reviewer")
        #expect(await service.store.project(id: project.id)?.tasks.first?.dispatch?.phase == .executing)
    }

    @Test
    func interruptedWorkerIsNotRecordedAsSpawnFailureOrRetried() async throws {
        let service = await core()
        var running = task("job", .inProgress)
        running.dispatch = .init(workerID: "current", phase: .executing)
        let project = board([running])
        await service.store.saveProject(project)
        let outcome = ExecutionOutcome(state: .interrupted, category: .provider, code: "interrupted",
                                       retryable: true, requiresReconciliation: true)
        let event = EventEnvelope(messageType: .workerFailed, channelId: "channel", taskId: running.id, workerId: "current",
                                  payload: .object(["error": .string("Model provider error: disconnected"),
                                                    "executionOutcome": try JSONValueCoder.encode(outcome)]))
        for _ in 0..<2 {
            await service.handleKanbanRuntimeEvent(event)
            await service.handleVisorEvent(event)
        }
        let current = try #require(await service.store.project(id: project.id)?.tasks.first)
        #expect(current.statusValue == .blocked)
        #expect(current.dispatch?.phase == .settled)
        #expect(await service.runtime.workerSnapshots().isEmpty)
        let runs = await service.listTaskRuns(projectID: project.id, taskID: running.id)
        #expect(runs.count == 1)
        #expect(runs.first?.metadata["reason"] == "interrupted")
    }

    @Test
    func completingWorkerKeepsItsSlotUntilTheTerminalEvent() async throws {
        let service = await core()
        var finishing = task("finishing", .done)
        finishing.dispatch = .init(workerID: "finalizing", phase: .executing)
        finishing.claimedAgentId = "builder"
        var project = board([finishing, task("next")])
        project.autopilotSettings.agentTaskLimits = ["builder": 1]
        await service.store.saveProject(project)
        #expect(await service.taskAgentLoads(in: project)["builder"] == 1)
        await service.handleTaskBecameReady(projectID: project.id, taskID: "next")
        #expect(await service.runtime.workerSnapshots().isEmpty)
        let outcome = ExecutionOutcome(state: .failed, category: .provider, code: "late_error", retryable: true)
        let failure = EventEnvelope(messageType: .workerFailed, channelId: "channel", taskId: finishing.id,
                                    workerId: "finalizing", payload: .object(["executionOutcome": try JSONValueCoder.encode(outcome)]))
        await service.handleVisorEvent(failure)
        let saved = try #require(await service.store.project(id: project.id)?.tasks.first)
        #expect(saved.statusValue == .blocked)
        #expect(saved.dispatch?.phase == .settled)
        #expect(await service.runtime.workerSnapshots().allSatisfy { $0.taskId != finishing.id })
    }

    @Test
    func providerRetryBudgetBlocksInsteadOfReplanningForever() async throws {
        let service = await core()
        var running = task("repeated", .inProgress)
        running.dispatch = .init(workerID: "fourth", phase: .executing)
        let project = board([running])
        await service.store.saveProject(project)
        for index in 1...3 {
            _ = await service.finishLatestTaskRun(projectID: project.id, taskID: running.id, outcome: .failed,
                                                  summary: "Unavailable", workerID: "previous-\(index)")
        }
        let outcome = ExecutionOutcome(state: .failed, category: .provider, code: "busy", retryable: true)
        let failure = EventEnvelope(messageType: .workerFailed, channelId: "channel", taskId: running.id, workerId: "fourth",
                                    payload: .object(["error": .string("Unavailable"),
                                                      "executionOutcome": try JSONValueCoder.encode(outcome)]))
        await service.handleVisorEvent(failure)
        await service.processAutonomousExecution()
        #expect(await service.store.project(id: project.id)?.tasks.first?.statusValue == .blocked)
        #expect(await service.runtime.workerSnapshots().isEmpty)
        #expect(await service.listTaskRuns(projectID: project.id, taskID: running.id).count == 4)
    }

    @Test
    func differentWorkersCanFinishWithoutOverwritingEachOther() async throws {
        let service = await core()
        let project = board((0..<12).map { index in
            var item = task("job-\(index)", .done)
            item.dispatch = .init(workerID: item.id, phase: .executing)
            return item
        })
        await service.store.saveProject(project)
        await withTaskGroup(of: Void.self) { group in
            for item in project.tasks {
                group.addTask {
                    await service.handleVisorEvent(
                        EventEnvelope(messageType: .workerCompleted, channelId: "channel",
                                      taskId: item.id, workerId: item.id, payload: .object([:]))
                    )
                }
            }
        }
        let saved = try #require(await service.store.project(id: project.id))
        #expect(saved.tasks.count == 12)
        #expect(saved.tasks.allSatisfy { $0.dispatch?.phase == .settled && $0.statusValue == .done })
    }

    @Test
    func staleFallbackCannotResurrectDeletedTaskInSQLite() async throws {
        let config = CoreConfig.test
        let first = DefaultCorePersistenceBuilder().makeStore(config: config)
        let project = board([task("kept"), task("deleted")])
        await first.saveProject(project)
        let before = try #require(await first.project(id: project.id))
        let second = DefaultCorePersistenceBuilder().makeStore(config: config)
        var updated = before
        updated.tasks.removeLast()
        await second.saveProject(updated)
        #expect(await first.project(id: project.id)?.tasks.map(\.id) == ["kept"])
        #expect(await !first.replaceProject(before, ifUnchanged: before))
    }

    @Test
    func plannerRejectsIndirectCycles() {
        let cycle = #"{"subtasks":[{"id":"a","title":"A","description":"A","dependsOn":["b"]},{"id":"b","title":"B","description":"B","dependsOn":["a"]}]}"#
        #expect(throws: ProjectAutopilotPlanner.PlannerError.self) { _ = try ProjectAutopilotPlanner.decode(cycle) }
    }
}
