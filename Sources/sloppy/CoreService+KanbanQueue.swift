import Foundation
import Logging
import Protocols

extension CoreService {
    enum KanbanQueueAdmissionError: String, Error {
        case occupied = "kanban_queue_occupied"
        case ineligible = "kanban_queue_ineligible"
        case incompatiblePolicy = "kanban_queue_incompatible_policy"

        var message: String {
            switch self {
            case .occupied: "An opt-in Kanban attempt already owns the pilot slot."
            case .ineligible: "Choose a non-archived backlog or Ready execution card, or a backlog root goal for decomposition."
            case .incompatiblePolicy: "Turn off legacy Autopilot, automatic review approval and external task sync before opting in."
            }
        }
    }

    public func enqueueKanbanTask(projectID: String, taskID: String, request: KanbanQueueRequest) async throws -> KanbanQueueRun {
        guard let projectID = normalizedProjectID(projectID) else { throw ProjectError.invalidProjectID }
        guard let taskID = normalizedEntityID(taskID) else { throw ProjectError.invalidTaskID }
        guard !kanbanQueueAdmissionInProgress else { throw KanbanQueueAdmissionError.occupied }
        kanbanQueueAdmissionInProgress = true
        defer { kanbanQueueAdmissionInProgress = false }

        guard let project = await store.project(id: projectID),
              let task = project.tasks.first(where: { $0.id.lowercased() == taskID.lowercased() }) else {
            throw ProjectError.notFound
        }
        let history = try readKanbanQueueHistory()
        if let prior = history.last(where: { $0.projectId == projectID && $0.taskId == task.id }) {
            guard prior.intent == request.intent else { throw KanbanQueueAdmissionError.occupied }
            return prior
        }
        guard !history.contains(where: { !$0.isTerminal }) else { throw KanbanQueueAdmissionError.occupied }
        guard kanbanQueuePolicyPermits(project) else { throw KanbanQueueAdmissionError.incompatiblePolicy }
        guard !project.isArchived, supportsKanbanQueue(task),
              [ProjectTaskStatus.backlog.rawValue, ProjectTaskStatus.ready.rawValue].contains(task.status),
              request.intent == .execute ? task.kind != .planning : (task.parentTaskId == nil && task.status == ProjectTaskStatus.backlog.rawValue) else {
            throw KanbanQueueAdmissionError.ineligible
        }
        // Do not race an ordinary Ready pickup already launching in this project.
        guard !pendingTaskLaunches.contains(where: { $0.projectID == projectID }) else { throw KanbanQueueAdmissionError.occupied }
        var run = KanbanQueueRun(projectId: projectID, taskId: task.id, intent: request.intent)
        run.reviewRequired = project.autopilotSettings.reviewerAgentId != nil
            || (project.repoPath != nil && project.reviewSettings.enabled)
        try saveKanbanQueueRun(run)
        kickKanbanQueue()
        return run
    }

    public func getKanbanQueueRun(projectID: String, taskID: String) throws -> KanbanQueueRun {
        guard let projectID = normalizedProjectID(projectID) else { throw ProjectError.invalidProjectID }
        guard let taskID = normalizedEntityID(taskID) else { throw ProjectError.invalidTaskID }
        guard let run = try readKanbanQueueHistory().last(where: {
            $0.projectId == projectID && $0.taskId.lowercased() == taskID.lowercased()
        }) else { throw ProjectError.notFound }
        return run
    }

    private var kanbanQueueURL: URL {
        workspaceRootURL.appendingPathComponent(".sloppy/kanban-queue.json")
    }

    func readKanbanQueueHistory() throws -> [KanbanQueueRun] {
        do {
            return try JSONDecoder().decode([KanbanQueueRun].self, from: Data(contentsOf: kanbanQueueURL))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        }
    }

    func saveKanbanQueueRun(_ run: KanbanQueueRun) throws {
        var history = try readKanbanQueueHistory()
        if let index = history.firstIndex(where: { $0.id == run.id }) {
            history[index] = run
        } else {
            history.append(run)
        }
        let url = kanbanQueueURL
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(history).write(to: url, options: .atomic)
    }

    func activeKanbanQueueRun(projectID: String? = nil) -> KanbanQueueRun? {
        try? readKanbanQueueHistory().first {
            !$0.isTerminal && (projectID == nil || $0.projectId == projectID)
        }
    }

    func pilotPermitsReadyPickup(project: ProjectRecord, taskID: String) -> Bool {
        do {
            let run = try readKanbanQueueHistory().first { $0.projectId == project.id && !$0.isTerminal }
            guard let run else { return try !isReviewOnlyKanbanCard(projectID: project.id, taskID: taskID) }
            if run.reviewRequired == true,
               let attempt = run.executionAttempts?.last(where: { $0.taskId == taskID }),
               attempt.state == .reserved || attempt.state == .blocked { return false }
            return run.phase == .running && run.currentTaskId == taskID && kanbanQueuePolicyPermits(project)
        } catch {
            logger.error("kanban.queue.pickup_state_unavailable", metadata: ["error": .string(error.localizedDescription)])
            return false
        }
    }

    func kickKanbanQueue() {
        if kanbanQueueTickInProgress {
            kanbanQueueTickRequested = true
        } else {
            Task { [weak self] in await self?.processKanbanQueue() }
        }
    }

    func processKanbanQueue() async {
        guard !kanbanQueueTickInProgress else { return }
        kanbanQueueTickInProgress = true
        defer {
            kanbanQueueTickInProgress = false
            if kanbanQueueTickRequested {
                kanbanQueueTickRequested = false
                kickKanbanQueue()
            }
        }
        do {
            guard var run = try readKanbanQueueHistory().first(where: { !$0.isTerminal }) else { return }
            try await advanceKanbanQueue(&run)
        } catch {
            logger.error("kanban.queue.tick_failed", metadata: ["error": .string(error.localizedDescription)])
        }
    }

    func updateKanbanQueueRun(
        _ run: inout KanbanQueueRun, _ phase: KanbanQueueRun.Phase,
        reason: KanbanQueueRun.Reason? = nil, message: String? = nil
    ) throws {
        run.phase = phase
        run.reason = reason
        run.message = message
        // Avoid rewriting persistent state on every maintenance pass while waiting.
        if try readKanbanQueueHistory().first(where: { $0.id == run.id }) == run { return }
        run.updatedAt = Date()
        try saveKanbanQueueRun(run)
    }

    func kanbanQueuePolicyPermits(_ project: ProjectRecord) -> Bool {
        !project.autopilotSettings.enabled && !project.taskSyncSettings.enabled
            && !(project.reviewSettings.enabled && project.reviewSettings.approvalMode == .auto)
    }

    private func supportsKanbanQueue(_ task: ProjectTask) -> Bool {
        !task.isArchived && task.swarmId == nil && task.stageAssignments == nil && task.teamId == nil
            && task.executionNodeId == nil && task.createdBy != "autopilot"
    }

    private func advanceKanbanQueue(_ run: inout KanbanQueueRun) async throws {
        let projectID = run.projectId
        guard var project = await store.project(id: projectID), !project.isArchived,
              let root = project.tasks.first(where: { $0.id == run.taskId }), supportsKanbanQueue(root),
              workflowTaskOwner(projectID: projectID, taskID: root.id) == nil,
              ![ProjectTaskStatus.cancelled.rawValue, ProjectTaskStatus.blocked.rawValue].contains(root.status) else {
            try updateKanbanQueueRun(&run, .blocked, reason: .projectPolicy, message: "The opted-in card is missing, cancelled, blocked, or no longer eligible.")
            return
        }
        guard project.automaticTaskPickupEnabled, kanbanQueuePolicyPermits(project) else {
            let reason: KanbanQueueRun.Reason = project.automaticTaskPickupEnabled ? .projectPolicy : .pickupPaused
            try updateKanbanQueueRun(&run, .waiting, reason: reason, message: "Enable Ready pickup, with legacy Autopilot, automatic approval and external task sync off, to continue.")
            return
        }
        guard pickupRulesPermit(project: project, task: root) else {
            try updateKanbanQueueRun(&run, .waiting, reason: .projectPolicy, message: "Project pickup rules exclude \(root.id).")
            return
        }

        if run.intent == .decompose && root.status == ProjectTaskStatus.waitingInput.rawValue,
           let clarification = await store.listClarifications(projectId: projectID, taskId: root.id).first(where: { $0.status == .pending }) {
            run.clarificationId = clarification.id
            try updateKanbanQueueRun(&run, .waiting, reason: .clarification, message: clarification.questionText)
            return
        }

        if run.intent == .decompose && run.childTaskIds.isEmpty {
            // Reuse the saved graph, including after a crash between saving tasks and saving the run.
            let existing = project.tasks.filter { $0.parentTaskId == root.id }
            run.childTaskIds = existing.map(\.id)
        }
        let tasksByID = Dictionary(project.tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let candidates = run.intent == .execute ? [root] : run.childTaskIds.compactMap { tasksByID[$0] }
        guard (run.intent == .execute || candidates.count == run.childTaskIds.count),
              candidates.allSatisfy({ supportsKanbanQueue($0) && workflowTaskOwner(projectID: projectID, taskID: $0.id) == nil
                  && (run.intent == .execute || ($0.kind != .planning && $0.parentTaskId == root.id)) }) else {
            try updateKanbanQueueRun(&run, .blocked, reason: .invalidGraph, message: "An opted-in child was removed, reassigned to another owner, or has an unsupported execution route.")
            return
        }
        var graph = tasksByID.filter { !$0.value.isArchived }.mapValues(\.dependsOnTaskIds)
        if run.intent == .decompose {
            // A child also depends logically on the root's gates, and the root on every child.
            graph[root.id, default: []].append(contentsOf: run.childTaskIds)
        }
        if let error = ProjectAutopilotPlanner.dependencyError(graph: graph, roots: [root.id]) {
            try updateKanbanQueueRun(&run, .blocked, reason: .invalidGraph, message: error)
            return
        }
        if let message = taskDependencyWaitingMessage(project: project, task: root) {
            try updateKanbanQueueRun(&run, .waiting, reason: .dependencies, message: message)
            return
        }

        // Keep the worker slot through clarification/review and through worker teardown.
        let workers = await runtime.workerSnapshots()
        let picked = workers.filter { $0.status == .running || $0.status == .queued || $0.status == .waitingInput }
        let candidateIDs = Set(candidates.map(\.id))
        if run.reviewRequired == true,
           let currentID = run.currentTaskId, let current = tasksByID[currentID], candidateIDs.contains(currentID),
           current.statusValue != .blocked, current.statusValue != .cancelled,
           try await reconcileKanbanReview(&run, project: &project, task: current) { return }
        if let currentID = run.currentTaskId, let current = tasksByID[currentID],
           current.status == ProjectTaskStatus.inProgress.rawValue || current.status == ProjectTaskStatus.waitingInput.rawValue,
           kanbanQueueLocalLaunch?.runID != run.id || kanbanQueueLocalLaunch?.taskID != currentID,
           !pendingTaskLaunches.contains(ProjectTaskKey(projectID: projectID, taskID: currentID)) {
            // Runtime recovery can replay a running snapshot, but that is not a live task.
            // Keep the worktree and do not dispatch a replacement worker after restart.
            guard let latest = await store.project(id: projectID), latest == project else { return }
            await setKanbanQueueTaskStatus(project: &project, taskID: currentID, status: .blocked)
            try updateKanbanQueueRun(&run, .blocked, reason: .executionFailed, message: "The worker for \(currentID) was interrupted. Check the preserved task worktree and logs.")
            for worker in picked where worker.taskId == currentID {
                _ = await runtime.cancelWorker(workerId: worker.workerId, reason: "Interrupted opt-in Kanban worker")
            }
            return
        }
        if let running = candidates.first(where: { $0.status == ProjectTaskStatus.waitingInput.rawValue }) {
            let clarification = await store.listClarifications(projectId: projectID, taskId: running.id).first { $0.status == .pending }
            run.clarificationId = clarification?.id
            try updateKanbanQueueRun(&run, .waiting, reason: .clarification, message: clarification?.questionText ?? "Waiting for input on \(running.id).")
            return
        }
        if picked.contains(where: { $0.taskId == run.currentTaskId && candidateIDs.contains($0.taskId) }) {
            run.clarificationId = nil
            try updateKanbanQueueRun(&run, .running)
            return
        }
        if let failed = candidates.first(where: {
            [ProjectTaskStatus.blocked.rawValue, ProjectTaskStatus.cancelled.rawValue].contains($0.status)
                || (run.currentTaskId == $0.id && $0.status == ProjectTaskStatus.inProgress.rawValue
                    && !pendingTaskLaunches.contains(ProjectTaskKey(projectID: projectID, taskID: $0.id))
                    && !workers.contains(where: { $0.taskId == run.currentTaskId && $0.status == .completed }))
        }) {
            if failed.status == ProjectTaskStatus.inProgress.rawValue {
                guard let latest = await store.project(id: projectID), latest == project else { return }
                await setKanbanQueueTaskStatus(project: &project, taskID: failed.id, status: .blocked)
            }
            try updateKanbanQueueRun(&run, .blocked, reason: .executionFailed, message: "Execution of \(failed.id) stopped without verified completion. Check the task logs.")
            return
        }
        if !candidates.isEmpty, candidates.allSatisfy({ $0.status == ProjectTaskStatus.done.rawValue }) {
            if run.intent == .decompose && root.status != ProjectTaskStatus.done.rawValue {
                guard let latest = await store.project(id: projectID), latest == project else { return }
                await setKanbanQueueTaskStatus(project: &project, taskID: root.id, status: .done)
            }
            try updateKanbanQueueRun(&run, .completed)
            return
        }
        if let reviewing = candidates.first(where: { $0.status == ProjectTaskStatus.needsReview.rawValue }) {
            try updateKanbanQueueRun(&run, run.intent == .execute ? .completed : .waiting,
                                     reason: .review, message: "\(reviewing.id) is ready for human review; the queue does not approve or merge.")
            return
        }
        if picked.contains(where: { tasksByID[$0.taskId] != nil }) || pendingTaskLaunches.contains(where: { $0.projectID == projectID }) {
            try updateKanbanQueueRun(&run, .waiting, reason: .workerCapacity, message: "Waiting for the project's worker slot.")
            return
        }

        guard let delegation = await resolveTaskDelegation(project: project, task: root),
              let agentID = delegation.agentID, (try? getAgent(id: agentID)) != nil,
              run.executorAgentId == nil || run.executorAgentId == agentID else {
            try updateKanbanQueueRun(&run, .waiting, reason: .executor, message: "\(root.id) needs a reachable actor linked to an existing executor. Check the project channel's Task links.")
            return
        }
        run.executorAgentId = agentID
        if run.reviewRequired == true {
            let reviewerID = project.autopilotSettings.reviewerAgentId
            guard project.repoPath != nil, project.reviewSettings.enabled,
                  (try? getAgent(id: agentID))?.runtime.type == .native,
                  let reviewerID, reviewerID != agentID, (try? getAgent(id: reviewerID))?.runtime.type == .native,
                  run.reviewerAgentId == nil || run.reviewerAgentId == reviewerID else {
                try updateKanbanQueueRun(&run, .waiting, reason: .reviewer, message: "Independent review needs a local Git worktree and a separate native reviewer agent. Check the project's reviewer and worktree settings.")
                return
            }
            run.reviewerAgentId = reviewerID
        }

        if candidates.isEmpty {
            try await decomposeKanbanQueueRoot(&run, project: project, root: root, actorID: delegation.actorID)
            return
        }

        let pending = candidates.filter { $0.status == ProjectTaskStatus.ready.rawValue || $0.status == ProjectTaskStatus.backlog.rawValue }
        guard let next = pending.sorted(by: sortAutopilotTasks).first(where: { taskDependenciesSatisfied(project: project, task: $0) }) else {
            let message = pending.compactMap { taskDependencyWaitingMessage(project: project, task: $0) }.first
            try updateKanbanQueueRun(&run, .waiting, reason: message == nil ? .workerCapacity : .dependencies,
                                     message: message ?? "Waiting for task lifecycle reconciliation.")
            return
        }
        for card in pending {
            guard pickupRulesPermit(project: project, task: card) else {
                try updateKanbanQueueRun(&run, .waiting, reason: .projectPolicy, message: "Project pickup rules exclude \(card.id).")
                return
            }
            guard let cardDelegation = await resolveTaskDelegation(project: project, task: card), cardDelegation.agentID == agentID else {
                try updateKanbanQueueRun(&run, .waiting, reason: .executor, message: "\(card.id) must route to the pilot executor \(agentID). Check its assignment and the project's Task links.")
                return
            }
        }
        // Preflight may suspend; do not overwrite intervening board edits or a project stop.
        guard let latest = await store.project(id: projectID), latest == project else { return }
        project = latest
        run.currentTaskId = next.id
        run.clarificationId = nil
        try updateKanbanQueueRun(&run, .running)
        if next.status != ProjectTaskStatus.ready.rawValue {
            await setKanbanQueueTaskStatus(project: &project, taskID: next.id, status: .ready)
        }
        await launchAutopilotReadyTasks(projectID: projectID, taskIDs: [next.id])
    }

    private func decomposeKanbanQueueRoot(
        _ run: inout KanbanQueueRun, project: ProjectRecord, root: ProjectTask, actorID: String?
    ) async throws {
        let answers = await store.listClarifications(projectId: project.id, taskId: root.id)
        if let pending = answers.first(where: { $0.status == .pending }) {
            run.clarificationId = pending.id
            try updateKanbanQueueRun(&run, .waiting, reason: .clarification, message: pending.questionText)
            return
        }
        let generation = projectStopGenerations[project.id, default: 0]
        run.clarificationId = nil
        try updateKanbanQueueRun(&run, .planning)
        let contextualPlanner = makeProjectAutopilotPlanner(project: project, rootTask: root, executorAgentID: run.executorAgentId)
        let planningID = UUID()
        let planningTask = Task { try await contextualPlanner.planner.planOptIn(project: project, rootTask: root, answers: answers) }
        projectPlanningCancellations[project.id, default: [:]][planningID] = { planningTask.cancel() }
        defer { projectPlanningCancellations[project.id]?.removeValue(forKey: planningID) }
        let result: ProjectAutopilotPlanner.OptInResult
        do {
            result = try await planningTask.value
        } catch {
            guard !planningTask.isCancelled, generation == projectStopGenerations[project.id, default: 0] else { return }
            try updateKanbanQueueRun(&run, .blocked, reason: .planningFailed, message: error.localizedDescription)
            return
        }
        guard !planningTask.isCancelled, var latest = await store.project(id: project.id),
              generation == projectStopGenerations[project.id, default: 0], latest.automaticTaskPickupEnabled,
              kanbanQueuePolicyPermits(latest),
              let index = latest.tasks.firstIndex(of: root),
              !latest.tasks.contains(where: { $0.parentTaskId == root.id }), taskDependenciesSatisfied(project: latest, task: root),
              pickupRulesPermit(project: latest, task: root) else { return }
        switch result {
        case .clarification(let question):
            let record = try await createTaskClarification(projectID: project.id, taskID: root.id, request: question)
            run.clarificationId = record.id
            try updateKanbanQueueRun(&run, .waiting, reason: .clarification, message: record.questionText)
        case .tasks(let plan):
            _ = createAutopilotChildTasks(plan, rootIndex: index, project: &latest, capacity: 0, queueActorID: actorID, explicitQueue: true)
            run.childTaskIds = latest.tasks.filter { $0.parentTaskId == root.id }.map(\.id)
            await store.saveProject(latest)
            try updateKanbanQueueRun(&run, .queued)
            kickKanbanQueue()
        }
    }

    func setKanbanQueueTaskStatus(project: inout ProjectRecord, taskID: String, status: ProjectTaskStatus) async {
        guard let index = project.tasks.firstIndex(where: { $0.id == taskID }) else { return }
        let prior = project.tasks[index].status
        project.tasks[index].status = status.rawValue
        project.tasks[index].updatedAt = Date()
        project.updatedAt = Date()
        let task = project.tasks[index]
        await store.saveProject(project)
        await kanbanEventService.push(KanbanEvent(type: .taskUpdated, projectId: project.id, task: task))
        await recordSystemStatusChange(projectID: project.id, taskID: taskID, from: prior, to: status.rawValue, source: "kanban_queue")
    }
}

extension CoreService {
    // This runs inside the existing worker turn, so the session, worktree and task-run ID
    // are retained. The durable answer is authoritative, including when it arrives early.
    func waitForKanbanWorkerAnswers(
        run: KanbanQueueRun, excluding seen: Set<String>, generation: Int?
    ) async throws -> [TaskClarificationRecord]? {
        guard let taskID = run.currentTaskId else { return nil }
        while true {
            let records = await store.listClarifications(projectId: run.projectId, taskId: taskID).filter { !seen.contains($0.id) }
            guard !records.isEmpty else { return nil }
            guard let project = await store.project(id: run.projectId), project.automaticTaskPickupEnabled,
                  kanbanQueuePolicyPermits(project), generation == projectStopGenerations[run.projectId, default: 0],
                  activeKanbanQueueRun(projectID: run.projectId)?.id == run.id,
                  project.tasks.contains(where: { $0.id == taskID && [.inProgress, .waitingInput].contains($0.statusValue) }) else {
                throw CancellationError()
            }
            let task = project.tasks.first { $0.id == taskID }
            if task?.statusValue == .waitingInput || records.contains(where: { $0.status == .pending }) {
                try await Task.sleep(for: .milliseconds(500))
            } else {
                let answers = records.filter { $0.status == .answered }
                return answers.isEmpty ? nil : answers
            }
        }
    }
}
