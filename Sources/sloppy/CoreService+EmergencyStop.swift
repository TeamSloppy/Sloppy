import Foundation
import Protocols

extension CoreService {
    func registerProjectExecutionSession(
        sessionID: String, projectID: String, taskID: String, agentID: String,
        generation: Int? = nil, requiresAutomaticPickup: Bool = true
    ) {
        projectExecutionSessions[sessionID] = (
            projectID, taskID, agentID, generation ?? projectStopGenerations[projectID, default: 0], requiresAutomaticPickup
        )
    }

    /// Stops project task executions without dispatching queued work during startup.
    public func emergencyStopProject(projectID: String) async throws -> ProjectEmergencyStopResponse {
        guard let id = normalizedProjectID(projectID) else { throw ProjectError.invalidProjectID }
        guard var project = await store.project(id: id) else { throw ProjectError.notFound }
        projectStopGenerations[id, default: 0] += 1
        for cancel in projectPlanningCancellations[id]?.values ?? [:].values { cancel() }
        project.automaticTaskPickupEnabled = false
        project.updatedAt = Date()
        await store.saveProject(project)
        await waitForStartup(dispatchReadyTasks: false)

        project = await store.project(id: id) ?? project
        let reason = "Project emergency stop requested by user."
        let taskIDs = Set(project.tasks.map(\.id))
        let workers = await runtime.workerSnapshots().filter {
            taskIDs.contains($0.taskId) && ($0.status == .queued || $0.status == .running || $0.status == .waitingInput)
        }
        let sessions = projectExecutionSessions.filter { $0.value.projectID == id }
        let executingIDs = Set(workers.map(\.taskId)).union(sessions.values.map(\.taskID))
        let tasksToStop = project.tasks.filter {
            $0.status != ProjectTaskStatus.cancelled.rawValue && $0.status != ProjectTaskStatus.done.rawValue
                && (executingIDs.contains($0.id) || $0.status == ProjectTaskStatus.inProgress.rawValue
                    || $0.status == ProjectTaskStatus.waitingInput.rawValue)
        }
        var warnings: [String] = []
        let localNodeID = try? nodeConfigStore.load().identity.nodeId
        var cancelledTasks: [(previous: ProjectTask, current: ProjectTask)] = []
        for task in tasksToStop {
            if let nodeID = task.executionNodeId, nodeID != localNodeID {
                warnings.append("Task \(task.id): stop on remote node \(nodeID) is not confirmed.")
                continue
            }
            guard let index = project.tasks.firstIndex(where: { $0.id == task.id }) else { continue }
            var cancelled = task
            cancelled.status = ProjectTaskStatus.cancelled.rawValue
            cancelled.dispatch?.phase = .settled
            cancelled.claimedActorId = nil
            cancelled.claimedAgentId = nil
            cancelled.updatedAt = Date()
            cancelled.description += "\n\nCancelled: " + reason
            if cancelled.externalMetadata != nil {
                cancelled.externalMetadata?.origin = "sloppy"
                cancelled.externalMetadata?.syncState = "pending"
            }
            project.tasks[index] = cancelled
            cancelledTasks.append((task, cancelled))
        }
        project.updatedAt = Date()
        // Persist cancellation before worker events arrive, without waiting on external task sync.
        await store.saveProject(project)

        var interrupted = 0
        for (sessionID, execution) in sessions {
            if let warning = await interruptProjectSession(sessionID, agentID: execution.agentID, reason: reason) {
                warnings.append(warning)
            } else { interrupted += 1 }
        }
        var stopped = 0
        for worker in workers {
            if await runtime.cancelWorker(workerId: worker.workerId, reason: reason) { stopped += 1 }
        }
        warnings += await toolExecution.processRegistry.stopProjectCommands(projectID: id)
        for (previous, current) in cancelledTasks {
            await kanbanEventService.push(KanbanEvent(type: .taskUpdated, projectId: id, task: current))
            await recordSystemStatusChange(projectID: id, taskID: current.id, from: previous.status,
                                           to: current.status, source: "emergency_stop")
            _ = await finishLatestTaskRun(projectID: id, taskID: current.id, outcome: .reclaimed,
                                         summary: reason, metadata: ["source": "emergency_stop"])
        }
        guard let saved = await store.project(id: id) else { throw ProjectError.notFound }
        return ProjectEmergencyStopResponse(project: saved, stoppedWorkerCount: stopped,
                                            interruptedSessionCount: interrupted, warnings: warnings)
    }

    /// Reserve the same launch key as the dispatcher until the old worker has
    /// been retired. Its cancellation event cannot claim the replacement ticket.
    func replaceExecutingTask(
        _ task: ProjectTask, in project: ProjectRecord, replacing previous: ProjectRecord, workerID: String
    ) async throws {
        let key = ProjectTaskKey(projectID: project.id, taskID: task.id)
        guard pendingTaskLaunches.insert(key).inserted else { throw ProjectError.conflict }
        defer { pendingTaskLaunches.remove(key) }
        // A crash mid-cancellation must not leave a launchable replacement.
        var held = previous
        guard let index = held.tasks.firstIndex(where: { $0.id == task.id }) else { throw ProjectError.notFound }
        if task.statusValue == .cancelled {
            held = project
        } else {
            held.tasks[index].status = ProjectTaskStatus.blocked.rawValue
            held.tasks[index].dispatch?.phase = .settled
        }
        guard await store.replaceProject(held, ifUnchanged: previous) else { throw ProjectError.conflict }
        let reason = "The user changed the task status to \(task.status)."
        let sessions = projectExecutionSessions.filter { $0.value.projectID == project.id && $0.value.taskID == task.id }
        _ = await runtime.cancelWorker(workerId: workerID, reason: reason)
        var warnings: [String] = []
        for (sessionID, execution) in sessions {
            if let warning = await interruptProjectSession(sessionID, agentID: execution.agentID, reason: reason) {
                warnings.append(warning)
            }
        }
        warnings += await toolExecution.processRegistry.stopProjectCommands(projectID: project.id, taskID: task.id)
        if task.statusValue != .cancelled,
           await listTaskRuns(projectID: project.id, taskID: task.id).contains(where: { $0.workerId == workerID && $0.endedAt == nil }) {
            await finishLatestTaskRun(projectID: project.id, taskID: task.id, outcome: .reclaimed, summary: reason,
                                      metadata: ["source": "manual_requeue"], workerID: workerID)
        }
        if !warnings.isEmpty {
            await appendSystemTaskComment(projectID: project.id, taskID: task.id, content: warnings.joined(separator: "\n"),
                                          kind: .actionRequired)
        }
        guard task.statusValue != .cancelled else { return }
        guard warnings.isEmpty, await commitTask(task, in: held) != nil else {
            if let current = await store.project(id: project.id)?.tasks.first(where: { $0.id == task.id }) {
                await kanbanEventService.push(KanbanEvent(type: .taskUpdated, projectId: project.id, task: current))
            }
            requestProjectPass(project.id)
            throw ProjectError.conflict
        }
    }

    private func interruptProjectSession(_ sessionID: String, agentID: String, reason: String) async -> String? {
        var warning: String?
        do {
            let response = try await sessionOrchestrator.controlSession(
                agentID: agentID, sessionID: sessionID,
                request: AgentSessionControlRequest(action: .interruptTree, requestedBy: "user", reason: reason, interruptPendingInput: true)
            )
            for childID in Set(response.appendedEvents.map(\.sessionId)) where childID != sessionID {
                await toolExecution.cleanupSessionProcesses(childID)
            }
        } catch {
            warning = "Session \(sessionID): \(error.localizedDescription)"
        }
        await toolExecution.cleanupSessionProcesses(sessionID)
        return warning
    }
}
