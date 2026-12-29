import Foundation
import AgentRuntime
import Protocols
import PluginSDK
import AnyLanguageModel
import Logging

// MARK: - Visor

extension CoreService {
    public func listArtifacts() async -> ArtifactListResponse {
        await waitForStartup()
        let records = await store.listPersistedArtifacts()
        return ArtifactListResponse(artifacts: records.map(Self.artifactRecord(from:)))
    }

    public func getArtifact(id: String) async -> ArtifactDetailResponse? {
        await waitForStartup()
        guard let record = await store.persistedArtifact(id: id) else {
            return nil
        }
        return ArtifactDetailResponse(artifact: Self.artifactRecord(from: record))
    }

    public func deleteArtifact(id: String) async -> Bool {
        await waitForStartup()
        let record = await store.persistedArtifact(id: id)
        let deleted = await store.deleteArtifact(id: id)
        if deleted, record?.kind == "image" {
            ImageArtifactService.deleteBundle(id: id, workspaceRootURL: workspaceRootURL)
        }
        if deleted, record?.kind == "widget" {
            WidgetArtifactService.deleteBundle(id: id, currentRootURL: workspaceRootURL)
        }
        return deleted
    }

    public func getImageArtifactFile(id: String) async -> (data: Data, mediaType: String)? {
        await waitForStartup()
        guard let record = await store.persistedArtifact(id: id) else {
            return nil
        }
        return ImageArtifactService.file(record: record, workspaceRootURL: workspaceRootURL)
    }

    public func generateWidgetArtifact(_ request: WidgetArtifactGenerateRequest) async throws -> WidgetArtifactGenerateResponse {
        await waitForStartup()

        let size = try WidgetArtifactService.size(named: request.size)
        let prompt = try WidgetArtifactService.normalizedPrompt(request.prompt)
        let requestedHTML = request.html?.trimmingCharacters(in: .whitespacesAndNewlines)
        let html: String
        if let requestedHTML, !requestedHTML.isEmpty {
            html = requestedHTML
        } else {
            html = try WidgetArtifactService.fallbackHTML(prompt: prompt, size: size)
        }
        try WidgetArtifactService.validate(html: html)
        let id = UUID().uuidString
        try WidgetArtifactService.writeBundle(
            id: id,
            prompt: prompt,
            html: html,
            size: size,
            currentRootURL: URL(fileURLWithPath: workspaceCurrentDirectory, isDirectory: true)
        )

        let record = PersistedArtifactRecord(
            id: id,
            title: String(prompt.prefix(48)),
            kind: "widget",
            mediaType: "text/html",
            content: html,
            previewText: String(prompt.prefix(160)),
            widgetSize: size.name,
            widgetWidth: size.width,
            widgetHeight: size.height,
            widgetEntry: WidgetArtifactService.entryFileName,
            bundlePath: WidgetArtifactService.bundlePath(id: id),
            createdAt: Date()
        )
        await store.persistArtifact(record: record)
        return WidgetArtifactGenerateResponse(artifact: Self.artifactRecord(from: record))
    }

    public func getBoardArtifact(id: String) async throws -> BoardArtifactResponse? {
        await waitForStartup()
        let rootURL = URL(fileURLWithPath: workspaceCurrentDirectory, isDirectory: true)
        guard let board = try BoardArtifactService.loadBoard(id: id, currentRootURL: rootURL) else {
            return nil
        }
        return BoardArtifactResponse(board: board)
    }

    public func saveBoardArtifact(id: String, board: BoardArtifactRecord) async throws -> BoardArtifactResponse {
        await waitForStartup()
        let rootURL = URL(fileURLWithPath: workspaceCurrentDirectory, isDirectory: true)
        let saved = try BoardArtifactService.saveBoard(
            BoardArtifactRecord(
                id: id,
                version: board.version,
                viewport: board.viewport,
                items: board.items,
                groups: board.groups
            ),
            currentRootURL: rootURL
        )
        await store.persistArtifact(record: PersistedArtifactRecord(
            id: id,
            title: id,
            kind: "board",
            mediaType: "application/json",
            content: "",
            previewText: "Start page canvas board",
            bundlePath: BoardArtifactService.bundlePath(id: id),
            createdAt: Date()
        ))
        return BoardArtifactResponse(board: saved)
    }

    public func uploadBoardAsset(boardId: String, request: BoardAssetUploadRequest) async throws -> BoardAssetUploadResponse {
        await waitForStartup()
        let rootURL = URL(fileURLWithPath: workspaceCurrentDirectory, isDirectory: true)
        return try BoardArtifactService.writeAsset(boardId: boardId, request: request, currentRootURL: rootURL)
    }

    public func getBulletins() async -> [MemoryBulletin] {
        await waitForStartup()
        let runtimeBulletins = await runtime.bulletins()
        if runtimeBulletins.isEmpty {
            return await store.listBulletins()
        }
        return runtimeBulletins
    }

    /// Creates worker instance from API request.
    public func postWorker(request: WorkerCreateRequest) async -> String {
        await waitForStartup()
        return await runtime.createWorker(spec: request.spec)
    }

    /// Reads artifact content from runtime or persistent storage.
    public func getArtifactContent(id: String) async -> ArtifactContentResponse? {
        await waitForStartup()
        if let runtimeArtifact = await runtime.artifactContent(id: id) {
            await store.persistArtifact(id: id, content: runtimeArtifact)
            return ArtifactContentResponse(id: id, content: runtimeArtifact)
        }

        if let storedArtifact = await store.artifactContent(id: id) {
            return ArtifactContentResponse(id: id, content: storedArtifact)
        }

        return nil
    }

    public func getWidgetArtifact(id: String) async -> WidgetArtifactContentResponse? {
        await waitForStartup()
        guard let record = await store.persistedArtifact(id: id),
              record.kind == "widget",
              let width = record.widgetWidth,
              let height = record.widgetHeight
        else {
            return nil
        }

        if let runtimeArtifact = await runtime.artifactContent(id: id) {
            guard (try? WidgetArtifactService.validate(html: runtimeArtifact)) != nil else {
                return nil
            }
            await store.persistArtifact(id: id, content: runtimeArtifact)
            try? WidgetArtifactService.updateBundleHTML(
                id: id,
                html: runtimeArtifact,
                currentRootURL: URL(fileURLWithPath: workspaceCurrentDirectory, isDirectory: true)
            )
            return WidgetArtifactContentResponse(
                id: id,
                html: runtimeArtifact,
                size: record.widgetSize ?? WidgetArtifactService.sizeName(width: width, height: height),
                width: width,
                height: height
            )
        }

        guard (try? WidgetArtifactService.validate(html: record.content)) != nil else {
            return nil
        }
        try? WidgetArtifactService.updateBundleHTML(
            id: id,
            html: record.content,
            currentRootURL: URL(fileURLWithPath: workspaceCurrentDirectory, isDirectory: true)
        )
        return WidgetArtifactContentResponse(
            id: id,
            html: record.content,
            size: record.widgetSize ?? WidgetArtifactService.sizeName(width: width, height: height),
            width: width,
            height: height
        )
    }

    /// Returns true after Visor has completed its first supervision tick.
    public func isVisorReady() async -> Bool {
        await runtime.isVisorReady()
    }

    /// Sends a question to Visor and returns its answer.
    public func postVisorChat(question: String) async -> String {
        await waitForStartup()
        return await runtime.askVisor(question: question)
    }

    /// Sends a question to Visor and returns a stream of text delta chunks.
    public func streamVisorChat(question: String) async -> AsyncStream<String> {
        await waitForStartup()
        return await runtime.streamVisorAnswer(question: question)
    }

    /// Forces immediate visor bulletin generation and stores it.
    public func triggerVisorBulletin() async -> MemoryBulletin {
        await waitForStartup()
        await processAutonomousExecution()
        let taskSummary = await buildProjectTaskSummary()
        let bulletin = await runtime.generateVisorBulletin(taskSummary: taskSummary)
        await store.persistBulletin(bulletin)
        return bulletin
    }

    private static func artifactRecord(from record: PersistedArtifactRecord) -> ArtifactRecord {
        let widget: ArtifactWidgetMetadata?
        if let size = record.widgetSize,
           let width = record.widgetWidth,
           let height = record.widgetHeight,
           let entry = record.widgetEntry {
            widget = ArtifactWidgetMetadata(size: size, width: width, height: height, entry: entry)
        } else {
            widget = nil
        }

        return ArtifactRecord(
            id: record.id,
            title: record.title,
            kind: record.kind,
            mediaType: record.mediaType,
            createdAt: record.createdAt,
            previewText: record.previewText,
            widget: widget,
            image: ImageArtifactService.metadata(from: record)
        )
    }

    /// Processes autonomous task execution for all projects.
    public func processAutonomousExecution() async {
        await processKanbanQueue()
        let projects = await store.listProjects()
        for project in projects {
            guard project.automaticTaskPickupEnabled, project.autopilotSettings.enabled,
                  activeKanbanQueueRun(projectID: project.id) == nil else { continue }
            await processProjectAutopilot(project)
        }
    }

    func processProjectAutopilot(_ initialProject: ProjectRecord) async {
        let projectID = initialProject.id
        guard activeProjectPasses.insert(projectID).inserted else {
            requestedProjectPasses.insert(projectID)
            return
        }
        defer {
            activeProjectPasses.remove(projectID)
            if requestedProjectPasses.remove(projectID) != nil { requestProjectPass(projectID) }
        }
        let generation = projectStopGenerations[projectID, default: 0]
        guard var project = await store.project(id: initialProject.id),
              activeKanbanQueueRun(projectID: projectID) == nil,
              !project.isArchived, project.automaticTaskPickupEnabled, project.autopilotSettings.enabled else {
            return
        }

        let previous = project
        let paused = await pausedInitiativeIDs(in: project)
        let reconciliation = reconcileAutopilotGraph(project: &project, paused: paused)
        var readyTaskIDs = reconciliation.readyTaskIDs
        if reconciliation.changed {
            guard await store.replaceProject(project, ifUnchanged: previous) else { return }
            await recordAutopilotEnqueue(projectID: project.id, taskIDs: readyTaskIDs, created: false)
        }
        for comment in reconciliation.comments {
            await appendSystemTaskComment(projectID: project.id, taskID: comment.taskID, content: comment.content)
        }

        await advanceAutonomousInitiatives(in: project)
        guard let current = await store.project(id: projectID),
              generation == projectStopGenerations[projectID, default: 0],
              current.automaticTaskPickupEnabled, current.autopilotSettings.enabled, !current.isArchived else { return }
        project = current
        let settings = project.autopilotSettings
        var activeCount = autopilotActiveCount(project: project, paused: paused)
        var capacity = autopilotCapacity(settings: settings, activeCount: activeCount)
        guard capacity > 0 else {
            await launchAutopilotReadyTasks(projectID: project.id, taskIDs: readyTaskIDs)
            return
        }

        let candidates = project.tasks
            .filter { isEligibleAutopilotBacklogRoot(project: project, task: $0) }
            .sorted(by: sortAutopilotTasks)

        for root in candidates {
            guard capacity > 0 else { break }
            guard await initiativePermitsPickup(project: project, task: root) else { continue }
            guard taskDependenciesSatisfied(project: project, task: root) else {
                continue
            }
            guard project.tasks.contains(where: { $0.id == root.id }) else {
                continue
            }
            let childTasks = project.tasks.filter { $0.parentTaskId == root.id }
            if childTasks.isEmpty {
                guard hasAutopilotDefaultAgent(project) else {
                    await blockAutopilotTask(
                        project: project,
                        taskID: root.id,
                        message: "Autopilot requires a default agent before it can execute task \(root.id)."
                    )
                    project = await store.project(id: project.id) ?? project
                    continue
                }

                if let retryAfter = await pendingAutopilotPlanningRetry(projectID: project.id, taskID: root.id, now: Date()) {
                    logger.info(
                        "project.autopilot.planning_retry_pending",
                        metadata: [
                            "project_id": .string(project.id),
                            "task_id": .string(root.id),
                            "retry_after": .string(Self.formatAutopilotRetryDate(retryAfter))
                        ]
                    )
                    continue
                }

                do {
                    let planner = makeProjectAutopilotPlanner(project: project, rootTask: root)
                    let planningProject = project
                    let planningID = UUID()
                    let planningTask = Task { try await planner.plan(project: planningProject, rootTask: root) }
                    projectPlanningCancellations[project.id, default: [:]][planningID] = { planningTask.cancel() }
                    defer { projectPlanningCancellations[project.id]?.removeValue(forKey: planningID) }
                    let planned = try await planningTask.value
                    guard !planningTask.isCancelled else { return }
                    // The user may pause pickup while the model is planning.
                    guard let latest = await store.project(id: project.id),
                          generation == projectStopGenerations[projectID, default: 0],
                          latest.automaticTaskPickupEnabled, !latest.isArchived,
                          latest.autopilotSettings == settings else { return }
                    guard let currentRootIndex = latest.tasks.firstIndex(where: { $0.id == root.id }),
                          latest.tasks[currentRootIndex] == root,
                          await initiativePermitsPickup(project: latest, task: root),
                          isEligibleAutopilotBacklogRoot(project: latest, task: latest.tasks[currentRootIndex]),
                          !latest.tasks.contains(where: { $0.parentTaskId == root.id }) else {
                        project = latest
                        continue
                    }
                    project = latest
                    activeCount = autopilotActiveCount(project: project, paused: paused)
                    capacity = autopilotCapacity(settings: settings, activeCount: activeCount)
                    guard capacity > 0 else { break }
                    let newReadyIDs = createAutopilotChildTasks(
                        planned,
                        rootIndex: currentRootIndex,
                        project: &project,
                        capacity: capacity
                    )
                    readyTaskIDs.append(contentsOf: newReadyIDs)
                    activeCount += newReadyIDs.count
                    capacity = autopilotCapacity(settings: settings, activeCount: activeCount)
                    logger.info(
                        "project.autopilot.decomposed",
                        metadata: [
                            "project_id": .string(project.id),
                            "task_id": .string(root.id),
                            "subtask_count": .stringConvertible(planned.count),
                            "agent_id": .string(planner.context.agentID ?? "(none)"),
                            "model_id": .string(planner.context.modelID ?? "(none)"),
                            "model_source": .string(planner.context.modelSource),
                            "provider_id": .string(planner.context.providerID ?? "(none)"),
                        ]
                    )
                    guard await store.replaceProject(project, ifUnchanged: latest) else { return }
                    await recordAutopilotEnqueue(projectID: project.id, taskIDs: newReadyIDs, created: true)
                } catch {
                    guard let latest = await store.project(id: project.id), latest.automaticTaskPickupEnabled,
                          latest.autopilotSettings == settings,
                          generation == projectStopGenerations[projectID, default: 0],
                          latest.tasks.first(where: { $0.id == root.id }) == root,
                          await initiativePermitsPickup(project: latest, task: root) else { return }
                    project = latest
                    if error is CancellationError { return }
                    if isTransientAutopilotPlanningError(error) {
                        let planner = makeProjectAutopilotPlanner(project: project, rootTask: root)
                        await deferAutopilotPlanningRetry(
                            project: project,
                            taskID: root.id,
                            error: error,
                            context: planner.context,
                            retryAfter: Date().addingTimeInterval(Self.autopilotPlanningRetryDelay)
                        )
                        project = await store.project(id: project.id) ?? project
                        break
                    } else {
                        await blockAutopilotTask(
                            project: project,
                            taskID: root.id,
                            message: "Autopilot planning failed: \(error.localizedDescription)"
                        )
                        project = await store.project(id: project.id) ?? project
                    }
                }
            } else {
                let before = project
                let releasable = Array(releasableAutopilotChildren(project: project, parentTaskID: root.id).prefix(capacity))
                for taskID in releasable {
                    if let index = project.tasks.firstIndex(where: { $0.id == taskID }) {
                        project.tasks[index].status = ProjectTaskStatus.ready.rawValue
                        project.tasks[index].updatedAt = Date()
                        readyTaskIDs.append(taskID)
                        capacity -= 1
                    }
                }
                if !releasable.isEmpty {
                    project.updatedAt = Date()
                    guard await store.replaceProject(project, ifUnchanged: before) else { return }
                    await recordAutopilotEnqueue(projectID: project.id, taskIDs: releasable, created: false)
                }
            }
        }

        await launchAutopilotReadyTasks(projectID: project.id, taskIDs: readyTaskIDs)
    }

    /// A worker may publish its result before exiting. Keep the slot until the terminal event.
    /// Include waiting tickets only when planning how much additional work to release.
    func autopilotActiveCount(project: ProjectRecord, paused: Set<String> = [], includeReady: Bool = true) -> Int {
        project.tasks.filter { task in
            guard !task.isArchived, task.statusValue != .cancelled,
                  isAutopilotExecutionTask(project: project, task: task) else { return false }
            if task.dispatch?.phase == .executing { return true }
            switch task.statusValue {
            case .inProgress, .needsReview, .waitingInput: return true
            case .ready: return includeReady && !paused.contains(task.initiativeID ?? "")
            default: return false
            }
        }.count
    }

    func autopilotCapacity(settings: ProjectAutopilotSettings, activeCount: Int) -> Int {
        switch settings.mode {
        case .parallel:
            return max(0, settings.maxParallelTasks - activeCount)
        case .assistive, .sequential:
            return activeCount == 0 ? 1 : 0
        }
    }

    func hasAutopilotDefaultAgent(_ project: ProjectRecord) -> Bool {
        !(project.autopilotSettings.defaultAgentId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    func isAutopilotManagedTask(project: ProjectRecord, task: ProjectTask) -> Bool {
        if normalizeWhitespace(task.createdBy ?? "") == "autopilot" {
            return true
        }
        return isEligibleAutopilotRoot(project: project, task: task)
    }

    func isAutopilotExecutionTask(project: ProjectRecord, task: ProjectTask) -> Bool {
        if normalizeWhitespace(task.createdBy ?? "") == "autopilot" {
            return true
        }
        return isEligibleAutopilotRoot(project: project, task: task)
            && !project.tasks.contains(where: { $0.parentTaskId == task.id })
    }

    func isEligibleAutopilotRoot(project: ProjectRecord, task: ProjectTask) -> Bool {
        guard task.parentTaskId == nil, !task.isArchived, !project.isArchived,
              workflowTaskOwner(projectID: project.id, taskID: task.id) == nil else { return false }
        let settings = project.autopilotSettings
        guard settings.enabled else { return false }
        guard pickupRulesPermit(project: project, task: task) else { return false }
        let included = Set(settings.includedTags.map { normalizeWhitespace($0).lowercased() }.filter { !$0.isEmpty })
        let ignored = Set(settings.ignoredTags.map { normalizeWhitespace($0).lowercased() }.filter { !$0.isEmpty })
        let taskTags = Set(task.tags.map { normalizeWhitespace($0).lowercased() }.filter { !$0.isEmpty })
        guard ignored.isDisjoint(with: taskTags) else {
            return false
        }
        if !included.isEmpty {
            guard !included.isDisjoint(with: taskTags) else {
                return false
            }
        }
        let trustedAuthors = Set(settings.trustedAuthors.map { normalizeWhitespace($0).lowercased() }.filter { !$0.isEmpty })
        if !trustedAuthors.isEmpty {
            let authors = Set(task.pickupValues(for: .author).map { normalizeWhitespace($0).lowercased() })
            guard !trustedAuthors.isDisjoint(with: authors) else { return false }
        }
        return true
    }

    func isEligibleAutopilotBacklogRoot(project: ProjectRecord, task: ProjectTask) -> Bool {
        task.status == ProjectTaskStatus.backlog.rawValue
            && isEligibleAutopilotRoot(project: project, task: task)
            && unmetProjectTaskDependencies(project: project, task: task).isEmpty
    }

    func sortAutopilotTasks(_ lhs: ProjectTask, _ rhs: ProjectTask) -> Bool {
        if lhs.priority != rhs.priority {
            let priorities = ["high": 3, "medium": 2, "low": 1]
            return (priorities[lhs.priority] ?? 0) > (priorities[rhs.priority] ?? 0)
        }
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
        return lhs.id < rhs.id
    }

    struct ProjectTaskDependencyWait: Sendable, Equatable {
        var id: String
        var title: String?
        var status: String
    }

    func unmetProjectTaskDependencies(project: ProjectRecord, task: ProjectTask) -> [ProjectTaskDependencyWait] {
        guard !task.dependsOnTaskIds.isEmpty else {
            return []
        }
        return task.dependsOnTaskIds.compactMap { dependencyID in
            guard let dependency = project.tasks.first(where: { $0.id == dependencyID }) else {
                return ProjectTaskDependencyWait(id: dependencyID, title: nil, status: "missing")
            }
            guard dependency.status == ProjectTaskStatus.done.rawValue, dependency.dispatch?.phase != .executing else {
                return ProjectTaskDependencyWait(id: dependency.id, title: dependency.title, status: dependency.status)
            }
            return nil
        }
    }

    func dependencyWaitMessage(task: ProjectTask, unmetDependencies: [ProjectTaskDependencyWait]) -> String {
        let dependencyList = unmetDependencies.map { dependency in
            if let title = dependency.title, !title.isEmpty {
                return "\(dependency.id) (\(title)) [\(dependency.status)]"
            }
            return "\(dependency.id) [\(dependency.status)]"
        }.joined(separator: ", ")
        return "Task is waiting for dependencies before it can run: \(dependencyList)."
    }

    struct AutopilotGraphReconciliation {
        var readyTaskIDs: [String] = []
        var comments: [(taskID: String, content: String)] = []
        var changed: Bool = false
    }

    func reconcileAutopilotGraph(project: inout ProjectRecord, paused: Set<String> = []) -> AutopilotGraphReconciliation {
        var reconciliation = AutopilotGraphReconciliation()
        var readyTaskIDs: [String] = []
        let now = Date()
        let rootIDs = project.tasks
            .filter { isEligibleAutopilotRoot(project: project, task: $0) }
            .filter { !paused.contains($0.initiativeID ?? "") }
            .sorted(by: sortAutopilotTasks)
            .map(\.id)
        for rootID in rootIDs {
            let children = project.tasks.filter { $0.parentTaskId == rootID }
            guard !children.isEmpty else { continue }
            if let blockedChild = children.first(where: { $0.status == ProjectTaskStatus.blocked.rawValue }),
               let rootIndex = project.tasks.firstIndex(where: { $0.id == rootID }),
               project.tasks[rootIndex].createdBy != "initiative",
               project.tasks[rootIndex].status != ProjectTaskStatus.blocked.rawValue {
                project.tasks[rootIndex].status = ProjectTaskStatus.blocked.rawValue
                project.tasks[rootIndex].updatedAt = now
                reconciliation.changed = true
                reconciliation.comments.append((rootID, "Autopilot blocked because child task \(blockedChild.id) is blocked."))
            } else if children.allSatisfy({ $0.status == ProjectTaskStatus.done.rawValue && $0.dispatch?.phase != .executing }),
                      let rootIndex = project.tasks.firstIndex(where: { $0.id == rootID }),
                      project.tasks[rootIndex].status != ProjectTaskStatus.done.rawValue {
                project.tasks[rootIndex].status = ProjectTaskStatus.done.rawValue
                project.tasks[rootIndex].updatedAt = now
                reconciliation.changed = true
                reconciliation.comments.append((rootID, "Autopilot completed all child tasks."))
            }
        }

        var capacity = autopilotCapacity(
            settings: project.autopilotSettings,
            activeCount: autopilotActiveCount(project: project, paused: paused)
        )
        for rootID in rootIDs where capacity > 0 {
            for taskID in releasableAutopilotChildren(project: project, parentTaskID: rootID).prefix(capacity) {
                if let index = project.tasks.firstIndex(where: { $0.id == taskID }) {
                    project.tasks[index].status = ProjectTaskStatus.ready.rawValue
                    project.tasks[index].updatedAt = now
                    readyTaskIDs.append(taskID)
                    reconciliation.changed = true
                    capacity -= 1
                }
            }
        }
        if reconciliation.changed {
            project.updatedAt = now
        }
        reconciliation.readyTaskIDs = readyTaskIDs
        return reconciliation
    }

    func releasableAutopilotChildren(project: ProjectRecord, parentTaskID: String) -> [String] {
        guard let parent = project.tasks.first(where: { $0.id == parentTaskID }),
              !parent.isArchived, parent.statusValue == .inProgress || parent.statusValue == .backlog else { return [] }
        return project.tasks
            .filter { !$0.isArchived }
            .filter { $0.parentTaskId == parentTaskID && $0.status == ProjectTaskStatus.backlog.rawValue }
            .filter { task in unmetProjectTaskDependencies(project: project, task: task).isEmpty }
            .sorted(by: sortAutopilotTasks)
            .map(\.id)
    }

    func createAutopilotChildTasks(
        _ planned: [ProjectAutopilotPlanner.PlannedTask],
        rootIndex: Int,
        project: inout ProjectRecord,
        capacity: Int,
        queueActorID: String? = nil,
        explicitQueue: Bool = false
    ) -> [String] {
        let root = project.tasks[rootIndex]
        let settings = project.autopilotSettings
        var tempToTaskID: [String: String] = [:]
        for plannedTask in planned {
            tempToTaskID[plannedTask.temporaryID] = nextProjectTaskID(for: project)
            project.tasks.append(
                ProjectTask(
                    id: tempToTaskID[plannedTask.temporaryID] ?? UUID().uuidString,
                    title: plannedTask.title,
                    description: "",
                    priority: root.priority,
                    status: ProjectTaskStatus.backlog.rawValue
                )
            )
        }

        let now = Date()
        var readyIDs: [String] = []
        for plannedTask in planned {
            guard let taskID = tempToTaskID[plannedTask.temporaryID],
                  let taskIndex = project.tasks.firstIndex(where: { $0.id == taskID })
            else {
                continue
            }
            let dependsOnTaskIds = plannedTask.dependsOnTemporaryIds.compactMap { tempToTaskID[$0] }
            let status: String
            if dependsOnTaskIds.isEmpty && readyIDs.count < capacity {
                status = ProjectTaskStatus.ready.rawValue
                readyIDs.append(taskID)
            } else {
                status = ProjectTaskStatus.backlog.rawValue
            }
            project.tasks[taskIndex] = ProjectTask(
                id: taskID,
                title: plannedTask.title,
                description: autopilotChildDescription(root: root, plannedTask: plannedTask, settings: explicitQueue ? nil : settings),
                priority: root.priority,
                status: status,
                initiativeID: root.initiativeID,
                kind: plannedTask.kind,
                actorId: explicitQueue ? queueActorID : nil,
                parentTaskId: root.id,
                createdBy: explicitQueue ? "kanban_queue" : "autopilot",
                dependsOnTaskIds: dependsOnTaskIds,
                selectedModel: root.selectedModel,
                tags: normalizeTaskTags(root.tags + plannedTask.tags + (explicitQueue ? [] : settings.includedTags)),
                createdAt: now,
                updatedAt: now
            )
        }

        if !explicitQueue {
            project.tasks[rootIndex].status = ProjectTaskStatus.inProgress.rawValue
            project.tasks[rootIndex].updatedAt = now
        }
        project.updatedAt = now
        return readyIDs
    }

    func autopilotChildDescription(
        root: ProjectTask,
        plannedTask: ProjectAutopilotPlanner.PlannedTask,
        settings: ProjectAutopilotSettings?
    ) -> String {
        var lines = [
            plannedTask.description,
            "",
            settings == nil ? "[Kanban context]" : "[Autopilot context]",
            "Parent objective: \(root.title)",
            root.description.isEmpty ? "Parent details: (none)" : "Parent details: \(root.description)",
            ""
        ]
        if let settings {
            lines += [
                "[Allowed permissions]",
                "- Web/search: \(settings.canUseWeb ? "allowed" : "not allowed")",
                "- Edit files: \(settings.canEditFiles ? "allowed" : "not allowed")",
                "- Run commands: \(settings.canRunCommands ? "allowed" : "not allowed")",
                "- Start localhost: \(settings.canStartLocalhost ? "allowed" : "not allowed")",
                "- Commit: \(settings.canCommit ? "allowed" : "not allowed")",
                "- Push: \(settings.canPush ? "allowed" : "not allowed")",
                ""
            ]
        }
        lines += ["[Verification requirement]", "Report concrete completion evidence before closing this task."]
        if settings?.canStartLocalhost == true {
            lines.append("If you start a local server, report the localhost URL.")
        }
        if !plannedTask.verificationHints.isEmpty {
            lines.append(contentsOf: ["", "Verification hints:"])
            lines.append(contentsOf: plannedTask.verificationHints.map { "- \($0)" })
        }
        return normalizeTaskDescription(lines.joined(separator: "\n"))
    }


    private static let autopilotPlanningRetryDelay: TimeInterval = 5 * 60
    private static let autopilotPlanningRetryCommentPrefix = "[Autopilot planning retry scheduled]"
    private static func formatAutopilotRetryDate(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    private static func parseAutopilotRetryDate(_ raw: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: raw) ?? ISO8601DateFormatter().date(from: raw)
    }

    func isTransientAutopilotPlanningError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            return true
        }

        let typeName = String(describing: type(of: error)).lowercased()
        let description = String(describing: error).lowercased()
        let localized = error.localizedDescription.lowercased()
        return typeName.contains("urlsessionerror")
            || description.contains("urlsessionerror")
            || localized.contains("urlsessionerror")
            || localized.contains("timed out")
            || localized.contains("timeout")
            || localized.contains("temporarily unavailable")
            || localized.contains("network connection")
            || localized.contains("cannot connect")
            || localized.contains("connection lost")
    }

    func pendingAutopilotPlanningRetry(projectID: String, taskID: String, now: Date) async -> Date? {
        let comments = await listTaskComments(projectID: projectID, taskID: taskID)
        for comment in comments.reversed() {
            guard comment.authorActorId == "system",
                  comment.content.contains(Self.autopilotPlanningRetryCommentPrefix)
            else {
                continue
            }
            guard let retryLine = comment.content
                .components(separatedBy: .newlines)
                .first(where: { $0.hasPrefix("Retry after: ") })
            else {
                continue
            }
            let rawDate = retryLine.replacingOccurrences(of: "Retry after: ", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let retryAfter = Self.parseAutopilotRetryDate(rawDate), retryAfter > now {
                return retryAfter
            }
        }
        return nil
    }

    func deferAutopilotPlanningRetry(project: ProjectRecord, taskID: String, error: Error, retryAfter: Date) async {
        await deferAutopilotPlanningRetry(
            project: project,
            taskID: taskID,
            error: error,
            context: makeProjectAutopilotPlanner(project: project, rootTaskID: taskID).context,
            retryAfter: retryAfter
        )
    }

    func deferAutopilotPlanningRetry(
        project: ProjectRecord,
        taskID: String,
        error: Error,
        context: AutopilotPlanningContext,
        retryAfter: Date
    ) async {
        let retryAfterText = Self.formatAutopilotRetryDate(retryAfter)
        let note = """
        \(Self.autopilotPlanningRetryCommentPrefix)
        Autopilot planning hit a transient model/network error and will retry automatically instead of blocking the task.
        Error: \(error.localizedDescription)
        Agent: \(context.agentID ?? "(none)")
        Model: \(context.modelID ?? "(none)")
        Retry after: \(retryAfterText)
        """
        await appendSystemTaskComment(projectID: project.id, taskID: taskID, content: note)
        var metadata = context.metadata(projectID: project.id, taskID: taskID)
        metadata["retry_after"] = .string(retryAfterText)
        metadata.merge(Self.autopilotPlanningErrorMetadata(error), uniquingKeysWith: { _, new in new })
        logger.warning(
            "project.autopilot.planning_deferred",
            metadata: metadata
        )
    }

    func blockAutopilotTask(project: ProjectRecord, taskID: String, message: String) async {
        guard var latest = await store.project(id: project.id),
              let index = latest.tasks.firstIndex(where: { $0.id == taskID }),
              latest.tasks[index] == project.tasks.first(where: { $0.id == taskID }),
              await initiativePermitsPickup(project: latest, task: latest.tasks[index])
        else {
            return
        }
        let before = latest
        let previousStatus = latest.tasks[index].status
        latest.tasks[index].status = ProjectTaskStatus.blocked.rawValue
        latest.tasks[index].updatedAt = Date()
        let note = "Autopilot blocked: \(message)"
        if !latest.tasks[index].description.contains(note) {
            latest.tasks[index].description = normalizeTaskDescription([latest.tasks[index].description, note].filter { !$0.isEmpty }.joined(separator: "\n\n"))
        }
        latest.updatedAt = Date()
        guard await store.replaceProject(latest, ifUnchanged: before) else { return }
        if latest.tasks[index].initiativeID != nil { requestProjectPass(latest.id) }
        await kanbanEventService.push(KanbanEvent(type: .taskUpdated, projectId: latest.id, task: latest.tasks[index]))
        await recordSystemStatusChange(projectID: latest.id, taskID: taskID, from: previousStatus, to: ProjectTaskStatus.blocked.rawValue, source: "autopilot")
        await appendSystemTaskComment(
            projectID: latest.id, taskID: taskID,
            content: "\(note)\nAction required: resolve the planning blocker, then return the task to ready.",
            kind: .actionRequired
        )
    }

    private func recordAutopilotEnqueue(projectID: String, taskIDs: [String], created: Bool) async {
        for taskID in taskIDs {
            await recordTaskActivity(projectID: projectID, taskID: taskID, field: .status,
                                     oldValue: created ? nil : ProjectTaskStatus.backlog.rawValue,
                                     newValue: ProjectTaskStatus.ready.rawValue, actorId: "autopilot")
        }
    }

    func launchAutopilotReadyTasks(projectID: String, taskIDs: [String]) async {
        var launched = Set<String>()
        for taskID in taskIDs where launched.insert(taskID).inserted {
            guard let latest = await store.project(id: projectID),
                  latest.tasks.contains(where: { task in
                      task.id == taskID && task.status == ProjectTaskStatus.ready.rawValue
                  })
            else {
                continue
            }
            await handleTaskBecameReady(projectID: projectID, taskID: taskID)
        }
    }

    struct AutopilotPlanningContext: Sendable {
        var agentID: String?
        var agentRuntimeType: String
        var modelID: String?
        var modelSource: String
        var providerID: String?
        var maxTokens: Int
        var reasoningEffort: String
        var agentConfigError: String?

        func metadata(projectID: String, taskID: String) -> Logger.Metadata {
            var result: Logger.Metadata = [
                "project_id": .string(projectID),
                "task_id": .string(taskID),
                "agent_id": .string(agentID ?? "(none)"),
                "agent_runtime_type": .string(agentRuntimeType),
                "model_id": .string(modelID ?? "(none)"),
                "model_source": .string(modelSource),
                "provider_id": .string(providerID ?? "(none)"),
                "max_tokens": .stringConvertible(maxTokens),
                "reasoning_effort": .string(reasoningEffort),
            ]
            if let agentConfigError {
                result["agent_config_error"] = .string(agentConfigError)
            }
            return result
        }
    }

    struct ContextualProjectAutopilotPlanner: Sendable {
        var planner: ProjectAutopilotPlanner
        var context: AutopilotPlanningContext

        func plan(project: ProjectRecord, rootTask: ProjectTask) async throws -> [ProjectAutopilotPlanner.PlannedTask] {
            try await planner.plan(project: project, rootTask: rootTask)
        }
    }

    static func autopilotPlanningErrorMetadata(_ error: Error) -> Logger.Metadata {
        let nsError = error as NSError
        var metadata: Logger.Metadata = [
            "error": .string(error.localizedDescription),
            "error_type": .string(String(describing: type(of: error))),
            "error_domain": .string(nsError.domain),
            "error_code": .stringConvertible(nsError.code),
            "error_description": .string(String(describing: error)),
        ]
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            let underlyingNSError = underlying as NSError
            metadata["underlying_error"] = .string(underlying.localizedDescription)
            metadata["underlying_error_type"] = .string(String(describing: type(of: underlying)))
            metadata["underlying_error_domain"] = .string(underlyingNSError.domain)
            metadata["underlying_error_code"] = .stringConvertible(underlyingNSError.code)
        }
        return metadata
    }

    func makeProjectAutopilotPlanner(project: ProjectRecord, rootTask: ProjectTask, executorAgentID: String? = nil) -> ContextualProjectAutopilotPlanner {
        makeProjectAutopilotPlanner(project: project, rootTaskID: rootTask.id, executorAgentID: executorAgentID)
    }

    func makeProjectAutopilotPlanner(project: ProjectRecord, rootTaskID: String, executorAgentID: String? = nil) -> ContextualProjectAutopilotPlanner {
        let modelProvider = self.modelProvider
        let context = autopilotPlanningContext(project: project, modelProvider: modelProvider, executorAgentID: executorAgentID)
        let logger = self.logger
        let planner = ProjectAutopilotPlanner { prompt in
            guard let modelProvider else {
                return nil
            }
            guard let modelID = context.modelID else {
                return nil
            }
            var requestMetadata = context.metadata(projectID: project.id, taskID: rootTaskID)
            requestMetadata["prompt_chars"] = .stringConvertible(prompt.count)
            logger.info("project.autopilot.planning_request", metadata: requestMetadata)
            do {
                let languageModel = try await modelProvider.createLanguageModel(for: modelID)
                let session = LanguageModelSession(model: languageModel, tools: [])
                let options = modelProvider.generationOptions(for: modelID, maxTokens: context.maxTokens, reasoningEffort: nil)
                let response = try await session.respond(to: prompt, options: options).content
                var responseMetadata = context.metadata(projectID: project.id, taskID: rootTaskID)
                responseMetadata["response_chars"] = .stringConvertible(response.count)
                logger.info("project.autopilot.planning_response", metadata: responseMetadata)
                return response
            } catch {
                var failureMetadata = context.metadata(projectID: project.id, taskID: rootTaskID)
                failureMetadata.merge(Self.autopilotPlanningErrorMetadata(error), uniquingKeysWith: { _, new in new })
                logger.warning("project.autopilot.planning_request_failed", metadata: failureMetadata)
                throw error
            }
        }
        return ContextualProjectAutopilotPlanner(planner: planner, context: context)
    }

    func autopilotPlanningContext(
        project: ProjectRecord,
        modelProvider: (any ModelProvider)?,
        executorAgentID: String? = nil
    ) -> AutopilotPlanningContext {
        let agentID = normalizeWhitespace(executorAgentID ?? project.autopilotSettings.defaultAgentId ?? "")
        var agentRuntimeType = "(unknown)"
        var selectedModel: String?
        var agentConfigError: String?
        if !agentID.isEmpty {
            do {
                let config = try agentCatalogStore.getAgentConfig(
                    agentID: agentID,
                    availableModels: availableAgentModels(),
                    persistedModelAllowed: makePersistedModelAllowance()
                )
                agentRuntimeType = config.runtime.type.rawValue
                let rawModel = config.selectedModel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if config.runtime.type == .native, !rawModel.isEmpty {
                    selectedModel = rawModel
                }
            } catch {
                agentConfigError = error.localizedDescription
            }
        }

        let modelID: String?
        let modelSource: String
        if let selectedModel, modelProvider?.supports(modelName: selectedModel) == true {
            modelID = selectedModel
            modelSource = "default_agent"
        } else if let fallback = modelProvider?.supportedModels.first {
            modelID = fallback
            modelSource = selectedModel == nil ? "provider_default" : "provider_default_selected_unavailable"
        } else {
            modelID = nil
            modelSource = "none"
        }

        return AutopilotPlanningContext(
            agentID: agentID.isEmpty ? nil : agentID,
            agentRuntimeType: agentRuntimeType,
            modelID: modelID,
            modelSource: modelSource,
            providerID: modelProvider?.id,
            maxTokens: 4_096,
            reasoningEffort: "none",
            agentConfigError: agentConfigError
        )
    }

    func visorSchedulerRunning() async -> Bool {
        await visorScheduler?.running() ?? false
    }

    func kanbanSchedulerRunning() async -> Bool {
        await kanbanScheduler?.running() ?? false
    }

    func buildProjectTaskSummary() async -> String? {
        let projects = await store.listProjects()
        var lines: [String] = []
        for project in projects {
            let active = project.tasks.filter { activeProjectTaskStatuses.contains($0.status) }
            guard !active.isEmpty else { continue }
            let taskEntries = active.prefix(20).map { task in
                let actor = task.claimedActorId ?? task.actorId ?? ""
                let actorSuffix = actor.isEmpty ? "" : " @\(actor)"
                return "[\(task.id)] \(task.title) (\(task.status))\(actorSuffix)"
            }
            lines.append("Project \(project.name): \(taskEntries.joined(separator: ", "))")
        }
        return lines.isEmpty ? nil : "Active tasks: " + lines.joined(separator: "; ")
    }

    func buildVisorSchedulerConfig() -> VisorSchedulerConfig {
        let scheduler = currentConfig.visor.scheduler
        return VisorSchedulerConfig(
            interval: .seconds(max(1, scheduler.intervalSeconds)),
            jitter: .seconds(max(0, scheduler.jitterSeconds))
        )
    }

    func buildKanbanSchedulerConfig() -> KanbanMaintenanceSchedulerConfig {
        let scheduler = currentConfig.kanban.scheduler
        return KanbanMaintenanceSchedulerConfig(
            interval: .seconds(max(1, scheduler.intervalSeconds)),
            jitter: .seconds(max(0, scheduler.jitterSeconds))
        )
    }

    func buildAutodreamRunnerConfig() -> AutodreamRunnerConfig {
        let autodream = currentConfig.visor.autodream
        return AutodreamRunnerConfig(
            interval: .seconds(max(1, autodream.intervalSeconds)),
            jitter: .seconds(max(0, autodream.jitterSeconds))
        )
    }

    func autodreamRunnerRunning() async -> Bool {
        await autodreamRunner?.running() ?? false
    }

    /// Builds a completion closure for Visor bulletin synthesis.
    /// Uses `visorModel` when specified (e.g. a cheaper model), otherwise falls back to the default model.
    static func buildVisorCompletionProvider(
        modelProvider: (any ModelProvider)?,
        visorModel: String?,
        resolvedModels: [String]
    ) -> (@Sendable (String, Int) async -> String?)? {
        guard let modelProvider else {
            return nil
        }

        let activeModel: String
        if let visorModel, !visorModel.isEmpty, modelProvider.supports(modelName: visorModel) {
            activeModel = visorModel
        } else if let fallback = modelProvider.supportedModels.first ?? resolvedModels.first {
            activeModel = fallback
        } else {
            return nil
        }

        return { @Sendable prompt, maxTokens in
            guard let languageModel = try? await modelProvider.createLanguageModel(for: activeModel) else {
                return nil
            }
            let session = LanguageModelSession(model: languageModel, tools: [])
            let options = modelProvider.generationOptions(for: activeModel, maxTokens: maxTokens, reasoningEffort: nil)
            return try? await session.respond(to: prompt, options: options).content
        }
    }

    static func buildVisorStreamingProvider(
        modelProvider: (any ModelProvider)?,
        visorModel: String?,
        resolvedModels: [String]
    ) -> (@Sendable (String, Int) -> AsyncStream<String>)? {
        guard let modelProvider else {
            return nil
        }

        let activeModel: String
        if let visorModel, !visorModel.isEmpty, modelProvider.supports(modelName: visorModel) {
            activeModel = visorModel
        } else if let fallback = modelProvider.supportedModels.first ?? resolvedModels.first {
            activeModel = fallback
        } else {
            return nil
        }

        return { @Sendable prompt, maxTokens in
            AsyncStream<String> { continuation in
                Task {
                    guard let languageModel = try? await modelProvider.createLanguageModel(for: activeModel) else {
                        continuation.finish()
                        return
                    }
                    let session = LanguageModelSession(model: languageModel, tools: [])
                    let options = modelProvider.generationOptions(for: activeModel, maxTokens: maxTokens, reasoningEffort: nil)
                    var previousLength = 0
                    do {
                        let stream = session.streamResponse(
                            to: Prompt(prompt),
                            generating: GeneratedContent.self,
                            includeSchemaInPrompt: false,
                            options: options
                        )
                        for try await snapshot in stream {
                            let full: String
                            if case .string(let value) = snapshot.rawContent.kind {
                                full = value
                            } else {
                                full = snapshot.rawContent.jsonString
                            }
                            guard full.count > previousLength else { continue }
                            let startIndex = full.index(full.startIndex, offsetBy: previousLength)
                            let delta = String(full[startIndex...])
                            continuation.yield(delta)
                            previousLength = full.count
                        }
                    } catch {
                        // stream ends gracefully on error
                    }
                    continuation.finish()
                }
            }
        }
    }

    func enrichMessageWithTaskReferences(_ content: String) async -> String {
        let references = extractTaskReferences(from: content)
        guard !references.isEmpty else {
            return content
        }

        var lines: [String] = [content, "", "[task_reference_context_v1]"]
        for reference in references {
            if let record = try? await getProjectTask(taskReference: reference) {
                let description = record.task.description.trimmingCharacters(in: .whitespacesAndNewlines)
                let compactDescription = description.isEmpty ? "(no description)" : String(description.prefix(320))
                lines.append(
                    "#\(reference) -> project=\(record.projectId), title=\(record.task.title), status=\(record.task.status), priority=\(record.task.priority)"
                )
                lines.append("details: \(compactDescription)")
            } else {
                lines.append("#\(reference) -> task_not_found")
            }
        }
        lines.append("Use this task context when answering the user.")
        return lines.joined(separator: "\n")
    }

    /// Exposes worker snapshots for observability endpoints.
    public func workerSnapshots() async -> [WorkerSnapshot] {
        await waitForStartup()
        return await runtime.workerSnapshots()
    }

    /// Cancels a worker by identifier for dashboard/operator controls.
    public func cancelWorker(workerId: String, reason: String? = nil) async -> Bool {
        await waitForStartup()
        return await runtime.cancelWorker(workerId: workerId, reason: reason)
    }

    /// Lists dashboard projects with channels and task board data.
}
