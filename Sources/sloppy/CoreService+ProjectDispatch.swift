import Foundation
import AgentRuntime
import Protocols

struct ProjectTaskKey: Hashable, Codable, Sendable {
    let projectID: String
    let taskID: String
}

extension CoreService {
    /// Merge a single state transition with concurrent changes to other tickets.
    /// An edit to the ticket itself invalidates the transition.
    func commitTask(_ task: ProjectTask, in snapshot: ProjectRecord) async -> ProjectRecord? {
        guard let original = snapshot.tasks.first(where: { $0.id == task.id }) else { return nil }
        var before = snapshot
        // At most one competing completion per sibling is expected in a single batch.
        for _ in 0..<max(4, snapshot.tasks.count) {
            guard let index = before.tasks.firstIndex(where: { $0.id == task.id }),
                  before.tasks[index] == original else { return nil }
            var next = before
            next.tasks[index] = task
            next.updatedAt = Date()
            if await store.replaceProject(next, ifUnchanged: before) {
                if task.initiativeID != nil, task.statusValue == .blocked, original.statusValue != .blocked {
                    requestProjectPass(next.id)
                }
                return next
            }
            guard let fresh = await store.project(id: before.id), fresh != before else { return nil }
            before = fresh
        }
        return nil
    }

    func queuedReviews(in project: ProjectRecord) -> [ProjectTask] {
        guard project.automaticTaskPickupEnabled, !project.isArchived,
              project.reviewSettings.approvalMode == .agent,
              activeKanbanQueueRun(projectID: project.id) == nil else { return [] }
        return project.tasks.filter {
            !$0.isArchived && $0.statusValue == .needsReview && $0.dispatch?.phase == .prepared
        }.sorted(by: sortAutopilotTasks)
    }

    func startQueuedReview(projectID: String, taskID: String) async {
        let key = ProjectTaskKey(projectID: projectID, taskID: taskID)
        guard pendingTaskLaunches.insert(key).inserted else { return }
        defer {
            pendingTaskLaunches.remove(key)
            reservedTaskAgents[key] = nil
        }
        let generation = projectStopGenerations[projectID, default: 0]
        guard let project = await store.project(id: projectID),
              let task = queuedReviews(in: project).first(where: { $0.id == taskID }),
              let reviewer = task.claimedAgentId, let workerID = task.dispatch?.workerID,
              await initiativePermitsPickup(project: project, task: task),
              pickupRulesPermit(project: project, task: task) else { return }
        let limit = project.autopilotSettings.agentTaskLimits[reviewer] ?? Int.max
        guard taskAgentLoads(in: project)[reviewer, default: 0] < limit else { return }
        reservedTaskAgents[key] = reviewer

        let diff = (try? await taskReviewDiff(project: project, task: task).diff) ?? "Diff unavailable."
        var directory = project.repoPath
        if let repoPath = project.repoPath, task.worktreeBranch != nil {
            directory = sourceControlProvider(for: project, task: task).worktreePath(
                repoPath: repoPath, taskId: task.id, worktreeRootPath: defaultWorktreeRootPath(projectID: project.id)
            )
        }
        guard await activateDispatch(project: project, task: task, generation: generation) else { return }
        _ = await runtime.createWorker(
            spec: WorkerTaskSpec(taskId: task.id, channelId: "agent:\(reviewer)", title: "Review: \(task.title)",
                                 objective: buildReviewObjective(task: task, projectID: project.id, diff: diff),
                                 agentID: reviewer, tools: ["project_tasks", "shell", "file"],
                                 mode: .fireAndForget, workingDirectory: directory),
            workerId: workerID
        )
    }

    /// Count a reservation only once, including while its worktree is being prepared.
    func taskAgentLoads(in project: ProjectRecord) -> [String: Int] {
        var assignments: [ProjectTaskKey: String] = [:]
        for task in project.tasks where !task.isArchived {
            let executing = task.statusValue == .inProgress
                || (task.dispatch?.phase == .executing && task.statusValue != .cancelled)
            guard executing, let agent = task.claimedAgentId else { continue }
            assignments[ProjectTaskKey(projectID: project.id, taskID: task.id)] = agent
        }
        for (key, agent) in reservedTaskAgents where key.projectID == project.id {
            assignments[key] = agent
        }
        return assignments.values.reduce(into: [:]) { $0[$1, default: 0] += 1 }
    }

    func orderedExecutors(_ nodes: [ActorNode], project: ProjectRecord) -> [ActorNode] {
        let loads = taskAgentLoads(in: project)
        func rank(_ node: ActorNode) -> (Int, Int) {
            guard let agent = node.linkedAgentId else { return (2, 0) }
            let load = loads[agent, default: 0]
            let limit = project.autopilotSettings.agentTaskLimits[agent] ?? Int.max
            return (load >= limit ? 1 : 0, load)
        }
        // Swift's stable sort preserves configured order when loads tie.
        return nodes.sorted { rank($0) < rank($1) }
    }

    func requestProjectPass(_ projectID: String) {
        guard requestedProjectPasses.insert(projectID).inserted, !activeProjectPasses.contains(projectID) else { return }
        let generation = projectStopGenerations[projectID, default: 0]
        Task { [weak self] in await self?.runRequestedProjectPass(projectID, generation: generation) }
    }

    private func runRequestedProjectPass(_ id: String, generation: Int) async {
        guard requestedProjectPasses.remove(id) != nil,
              let project = await store.project(id: id),
              generation == projectStopGenerations[id, default: 0],
              project.automaticTaskPickupEnabled, !project.isArchived else { return }
        if activeKanbanQueueRun(projectID: id) != nil {
            kickKanbanQueue()
            return
        }
        for review in queuedReviews(in: project) {
            await startQueuedReview(projectID: id, taskID: review.id)
        }
        for task in readyQueue(in: project) {
            await handleTaskBecameReady(projectID: id, taskID: task.id)
        }
        guard let latest = await store.project(id: id), latest.automaticTaskPickupEnabled,
              generation == projectStopGenerations[id, default: 0] else { return }
        if latest.autopilotSettings.enabled && hasAutopilotDefaultAgent(latest) {
            await processProjectAutopilot(latest)
        }
    }

    func readyQueue(in project: ProjectRecord) -> [ProjectTask] {
        guard project.automaticTaskPickupEnabled, !project.isArchived else { return [] }
        return project.tasks.filter {
            $0.status == ProjectTaskStatus.ready.rawValue && !$0.isArchived && pickupRulesPermit(project: project, task: $0)
        }.sorted(by: sortAutopilotTasks)
    }

    func activateDispatch(project: ProjectRecord, task: ProjectTask, generation: Int) async -> Bool {
        guard let dispatch = task.dispatch, dispatch.phase == .prepared else { return false }
        for _ in 0..<4 {
            guard let before = await store.project(id: project.id),
                  generation == projectStopGenerations[project.id, default: 0],
                  before.automaticTaskPickupEnabled, !before.isArchived,
                  pilotPermitsReadyPickup(project: before, taskID: task.id),
                  before.autopilotSettings == project.autopilotSettings, before.reviewSettings == project.reviewSettings,
                  before.repoPath == project.repoPath,
                  let index = before.tasks.firstIndex(where: { $0.id == task.id && $0.dispatch == dispatch }),
                  before.tasks[index].status == task.status,
                  !before.tasks[index].isArchived,
                  before.tasks[index].claimedAgentId == task.claimedAgentId,
                  before.tasks[index].claimedActorId == task.claimedActorId,
                  before.tasks[index].actorId == task.actorId, before.tasks[index].teamId == task.teamId,
                  before.tasks[index].stageAssignments == task.stageAssignments,
                  before.tasks[index].selectedModel == task.selectedModel,
                  before.tasks[index].worktreeBranch == task.worktreeBranch,
                  before.tasks[index].executionNodeId == task.executionNodeId,
                  before.tasks[index].initiativeID == task.initiativeID,
                  before.tasks[index].title == task.title, before.tasks[index].description == task.description,
                  let agent = task.claimedAgentId,
                  taskAgentLoads(in: before)[agent, default: 0] <= (before.autopilotSettings.agentTaskLimits[agent] ?? Int.max),
                  workflowTaskOwner(projectID: project.id, taskID: task.id) == nil,
                  await initiativePermitsPickup(project: before, task: before.tasks[index]),
                  pickupRulesPermit(project: before, task: before.tasks[index]),
                  taskDependenciesSatisfied(project: before, task: before.tasks[index]) else { return false }
            var next = before
            next.tasks[index].dispatch?.phase = .executing
            if await store.replaceProject(next, ifUnchanged: before) {
                return generation == projectStopGenerations[project.id, default: 0]
            }
        }
        return false
    }

    func releasePreparedDispatch(projectID: String, task: ProjectTask, original: ProjectTask) async {
        guard let before = await store.project(id: projectID),
              var pending = before.tasks.first(where: { $0.id == task.id && $0.dispatch == task.dispatch }),
              pending.dispatch?.phase == .prepared, pending.statusValue == .inProgress else { return }
        pending.status = ProjectTaskStatus.ready.rawValue
        pending.dispatch?.phase = .settled
        if pending.actorId == task.actorId { pending.actorId = original.actorId }
        pending.claimedActorId = original.claimedActorId
        pending.claimedAgentId = original.claimedAgentId
        pending.routeHistory = original.routeHistory
        pending.updatedAt = Date()
        guard await commitTask(pending, in: before) != nil else { return }
        await finishLatestTaskRun(projectID: projectID, taskID: task.id, outcome: .reclaimed,
                                  summary: "Pickup changed before the worker started.",
                                  metadata: ["source": "dispatch_cancelled"], workerID: task.dispatch?.workerID)
        await recordSystemStatusChange(projectID: projectID, taskID: task.id, from: task.status,
                                       to: pending.status, source: "system")
        await kanbanEventService.push(KanbanEvent(type: .taskUpdated, projectId: projectID, task: pending))
    }

    /// The persisted Ready rows are the queue. A prepared launch has not crossed
    /// the execution boundary. An executing one may have made external changes.
    func recoverTaskDispatches() async {
        let restored = await recoveryManager.restoredDispatchIDs
        guard !restored.isEmpty else { return }
        let projects = await store.listProjects()
        let outstanding = projects.flatMap { project in
            project.tasks.compactMap { task -> (String, ProjectTask, ProjectTaskDispatch)? in
                guard let dispatch = task.dispatch, dispatch.phase != .settled, restored.contains(dispatch.workerID) else { return nil }
                return (project.id, task, dispatch)
            }
        }
        guard !outstanding.isEmpty else { return }
        let workerIDs = Set(outstanding.map { $0.2.workerID })
        var terminal: [String: EventEnvelope] = [:]
        for event in await store.listPersistedEvents() {
            guard let workerID = event.workerId, workerIDs.contains(workerID),
                  event.messageType == .workerCompleted || event.messageType == .workerFailed else { continue }
            if terminal[workerID].map({ $0.ts >= event.ts }) != true { terminal[workerID] = event }
        }
        for (projectID, original, dispatch) in outstanding {
            let key = ProjectTaskKey(projectID: projectID, taskID: original.id)
            guard !Task.isCancelled, !pendingTaskLaunches.contains(key),
                  let previous = await store.project(id: projectID),
                  let index = previous.tasks.firstIndex(where: { $0.id == original.id && $0.dispatch == dispatch })
            else { continue }
            var project = previous
            var task = project.tasks[index]
            guard task.statusValue == .inProgress || task.statusValue == .needsReview || task.statusValue == .done
                    || task.statusValue == .waitingInput || task.statusValue == .blocked else { continue }
            if let event = terminal[dispatch.workerID], event.taskId == task.id {
                await handleKanbanRuntimeEvent(event)
                await handleVisorEvent(event)
                continue
            }
            let oldStatus = task.status
            let message: String
            if dispatch.phase == .prepared {
                if task.statusValue == .needsReview { continue }
                task.status = ProjectTaskStatus.ready.rawValue
                task.claimedActorId = nil
                task.claimedAgentId = nil
                message = "Recovered an unstarted worker reservation. Task returned to the queue."
            } else {
                task.status = ProjectTaskStatus.blocked.rawValue
                message = "Core restarted during execution. Check the worker session and any running commands before retrying."
            }
            task.dispatch?.phase = .settled
            task.updatedAt = Date()
            project.tasks[index] = task
            project.updatedAt = task.updatedAt
            guard await store.replaceProject(project, ifUnchanged: previous) else { continue }
            _ = await runtime.cancelWorker(workerId: dispatch.workerID, reason: message)
            await finishLatestTaskRun(projectID: projectID, taskID: task.id, outcome: .reclaimed, summary: message,
                                      metadata: ["source": "dispatch_recovery"], failureReason: message,
                                      actorID: original.claimedActorId, agentID: original.claimedAgentId,
                                      workerID: dispatch.workerID, channelID: resolveExecutionChannelID(project: project, task: task))
            await recordSystemStatusChange(projectID: projectID, taskID: task.id, from: oldStatus, to: task.status, source: "system")
            await appendSystemTaskComment(projectID: projectID, taskID: task.id, content: message)
            await kanbanEventService.push(KanbanEvent(type: .taskUpdated, projectId: projectID, task: task))
        }
    }

    func acceptsWorkerEvent(_ event: EventEnvelope, task: ProjectTask) -> Bool {
        guard let dispatch = task.dispatch else { return true }
        return dispatch.phase == .executing && dispatch.workerID == event.workerId
            && (task.statusValue == .inProgress || task.statusValue == .needsReview || task.statusValue == .waitingInput
                || task.statusValue == .blocked
                || (task.statusValue == .done && (event.messageType == .workerCompleted || event.messageType == .workerFailed)))
    }
}
