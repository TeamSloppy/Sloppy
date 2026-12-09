import Foundation
import AgentRuntime
import Testing
@testable import sloppy
@testable import Protocols
@testable import PluginSDK

// MARK: - Helpers

private struct FakeSourceControlProvider: SourceControlProvider {
    let id = "fake-sc"
    let displayName = "Fake Source Control"
    let capabilities: Set<SourceControlCapability> = [.worktrees, .branchDiff, .merge]

    func inspectRepository(at path: String) async -> SourceControlRepositoryInfo {
        SourceControlRepositoryInfo(providerId: id, isRepository: true, rootPath: path, branch: "main")
    }

    func branchDiff(at path: String, branchName: String, baseBranch: String, maxBytes: Int) async throws -> SourceControlDiffResult {
        SourceControlDiffResult(providerId: id, baseRef: baseBranch, headRef: branchName, text: "fake diff")
    }

    func defaultBranch(at path: String) async throws -> String {
        "main"
    }

    func createWorktree(
        repoPath: String,
        taskId: String,
        baseBranch: String,
        worktreeRootPath: String?
    ) async throws -> SourceControlWorktreeResult {
        SourceControlWorktreeResult(
            worktreePath: worktreePath(repoPath: repoPath, taskId: taskId, worktreeRootPath: worktreeRootPath),
            branchName: "fake/\(taskId)"
        )
    }

    func removeWorktree(repoPath: String, worktreePath: String) async throws {}

    func mergeBranch(repoPath: String, branchName: String, targetBranch: String) async throws {}
}

private func makeProjectWithTask(
    service: CoreService,
    router: CoreRouter,
    repoPath: String? = nil,
    reviewSettings: ProjectReviewSettings = ProjectReviewSettings(),
    taskStatus: String = "needs_review",
    worktreeBranch: String? = nil
) async throws -> (projectID: String, taskID: String) {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601

    let projectID = "review-proj-\(UUID().uuidString)"
    let createBody = try JSONEncoder().encode(
        ProjectCreateRequest(
            id: projectID,
            name: "Review Test Project",
            description: "Test",
            channels: []
        )
    )
    let createResp = await router.handle(method: "POST", path: "/v1/projects", body: createBody)
    #expect(createResp.status == 201)

    if repoPath != nil || reviewSettings.enabled {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let updateBody = try encoder.encode(
            ProjectUpdateRequest(repoPath: repoPath, reviewSettings: reviewSettings)
        )
        let updateResp = await router.handle(
            method: "PATCH", path: "/v1/projects/\(projectID)", body: updateBody
        )
        #expect(updateResp.status == 200)
    }

    let taskBody = try JSONEncoder().encode(
        ProjectTaskCreateRequest(
            title: "Implement feature",
            description: "Write the feature",
            priority: "medium",
            status: taskStatus
        )
    )
    let taskResp = await router.handle(
        method: "POST", path: "/v1/projects/\(projectID)/tasks", body: taskBody
    )
    #expect(taskResp.status == 200)
    let projectWithTask = try decoder.decode(ProjectRecord.self, from: taskResp.body)
    let taskID = try #require(projectWithTask.tasks.first?.id)

    if worktreeBranch != nil || taskStatus == "needs_review" {
        let patchBody = try JSONEncoder().encode(
            ProjectTaskUpdateRequest(status: taskStatus)
        )
        _ = await router.handle(
            method: "PATCH",
            path: "/v1/projects/\(projectID)/tasks/\(taskID)",
            body: patchBody
        )
    }

    return (projectID, taskID)
}

private func createGeneralExecutor(router: CoreRouter, agentID: String = "builder") async throws {
    let actorID = "agent:\(agentID)"
    let agentBody = try JSONEncoder().encode(
        AgentCreateRequest(
            id: agentID,
            displayName: agentID.capitalized,
            role: "Execution"
        )
    )
    let agentResp = await router.handle(method: "POST", path: "/v1/agents", body: agentBody)
    #expect(agentResp.status == 201)

    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let boardBody = try encoder.encode(
        ActorBoardUpdateRequest(
            nodes: [
                ActorNode(
                    id: "human:dispatcher",
                    displayName: "Dispatcher",
                    kind: .human,
                    channelId: "general"
                ),
                ActorNode(
                    id: actorID,
                    displayName: agentID.capitalized,
                    kind: .agent,
                    linkedAgentId: agentID,
                    channelId: actorID
                )
            ],
            links: [
                ActorLink(
                    id: "dispatch-\(agentID)-task",
                    sourceActorId: "human:dispatcher",
                    targetActorId: actorID,
                    direction: .oneWay,
                    communicationType: .task
                )
            ],
            teams: []
        )
    )
    let boardResp = await router.handle(method: "PUT", path: "/v1/actors/board", body: boardBody)
    #expect(boardResp.status == 200)
}

// MARK: - Project Review Settings Tests

@Test
func projectUpdateRequestPersistsReviewSettings() async throws {
    let config = CoreConfig.test
    let service = CoreService(config: config, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let router = CoreRouter(service: service)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601

    let projectID = "review-settings-\(UUID().uuidString)"
    let createBody = try encoder.encode(
        ProjectCreateRequest(
            id: projectID,
            name: "Review Project",
            description: "",
            channels: []
        )
    )
    let createResp = await router.handle(method: "POST", path: "/v1/projects", body: createBody)
    #expect(createResp.status == 201)

    let repoURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: repoURL, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: repoURL) }
    let updateBody = try encoder.encode(
        ProjectUpdateRequest(
            repoPath: repoURL.path,
            reviewSettings: ProjectReviewSettings(enabled: true, approvalMode: .human)
        )
    )
    let updateResp = await router.handle(
        method: "PATCH", path: "/v1/projects/\(projectID)", body: updateBody
    )
    #expect(updateResp.status == 200)
    let updated = try decoder.decode(ProjectRecord.self, from: updateResp.body)
    #expect(updated.repoPath == repoURL.path)
    #expect(updated.reviewSettings.enabled == true)
    #expect(updated.reviewSettings.approvalMode == .human)
}

@Test
func projectDefaultReviewSettingsAreEnabled() async throws {
    let config = CoreConfig.test
    let service = CoreService(config: config, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let router = CoreRouter(service: service)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601

    let projectID = "review-default-\(UUID().uuidString)"
    let createBody = try JSONEncoder().encode(
        ProjectCreateRequest(
            id: projectID,
            name: "Default Project",
            description: "",
            channels: []
        )
    )
    let createResp = await router.handle(method: "POST", path: "/v1/projects", body: createBody)
    #expect(createResp.status == 201)
    let created = try decoder.decode(ProjectCreateResult.self, from: createResp.body).project
    #expect(created.reviewSettings.enabled == true)
    #expect(created.repoPath == nil)
}

// MARK: - Approve / Reject Endpoint Tests

@Test
func approveEndpointReturns404ForUnknownTask() async throws {
    let config = CoreConfig.test
    let service = CoreService(config: config, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let router = CoreRouter(service: service)

    let resp = await router.handle(
        method: "POST",
        path: "/v1/projects/nonexistent/tasks/nonexistent/approve",
        body: nil
    )
    #expect(resp.status == 404)
}

@Test
func rejectEndpointReturns404ForUnknownTask() async throws {
    let config = CoreConfig.test
    let service = CoreService(config: config, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let router = CoreRouter(service: service)

    let resp = await router.handle(
        method: "POST",
        path: "/v1/projects/nonexistent/tasks/nonexistent/reject",
        body: nil
    )
    #expect(resp.status == 404)
}

@Test
func approveTaskWithoutWorktreeSetsDoneStatus() async throws {
    let config = CoreConfig.test
    let service = CoreService(config: config, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let router = CoreRouter(service: service)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601

    let (projectID, taskID) = try await makeProjectWithTask(
        service: service,
        router: router,
        taskStatus: "needs_review"
    )

    _ = await service.addTaskComment(
        projectID: projectID,
        taskID: taskID,
        request: TaskCommentCreateRequest(content: "Human review complete. Looks good.", authorActorId: "user")
    )

    let approveResp = await router.handle(
        method: "POST",
        path: "/v1/projects/\(projectID)/tasks/\(taskID)/approve",
        body: nil
    )
    #expect(approveResp.status == 200)

    let getResp = await router.handle(method: "GET", path: "/v1/projects/\(projectID)", body: nil)
    #expect(getResp.status == 200)
    let project = try decoder.decode(ProjectRecord.self, from: getResp.body)
    let task = try #require(project.tasks.first(where: { $0.id == taskID }))
    #expect(task.status == ProjectTaskStatus.done.rawValue)
    #expect(task.worktreeBranch == nil)
}

@Test
func approveTaskRequiresReviewerTaskComment() async throws {
    let config = CoreConfig.test
    let service = CoreService(config: config, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let router = CoreRouter(service: service)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601

    let (projectID, taskID) = try await makeProjectWithTask(
        service: service,
        router: router,
        taskStatus: "needs_review"
    )

    let approveWithoutComment = await router.handle(
        method: "POST",
        path: "/v1/projects/\(projectID)/tasks/\(taskID)/approve",
        body: nil
    )
    #expect(approveWithoutComment.status == 400)

    let afterBlockedApprove = try await service.getProject(id: projectID)
    let blockedTask = try #require(afterBlockedApprove.tasks.first(where: { $0.id == taskID }))
    #expect(blockedTask.status == ProjectTaskStatus.needsReview.rawValue)

    _ = await service.addTaskComment(
        projectID: projectID,
        taskID: taskID,
        request: TaskCommentCreateRequest(
            content: "Review complete: implementation is acceptable.",
            authorActorId: "user"
        )
    )

    let approveWithComment = await router.handle(
        method: "POST",
        path: "/v1/projects/\(projectID)/tasks/\(taskID)/approve",
        body: nil
    )
    #expect(approveWithComment.status == 200)

    let getResp = await router.handle(method: "GET", path: "/v1/projects/\(projectID)", body: nil)
    #expect(getResp.status == 200)
    let project = try decoder.decode(ProjectRecord.self, from: getResp.body)
    let task = try #require(project.tasks.first(where: { $0.id == taskID }))
    #expect(task.status == ProjectTaskStatus.done.rawValue)
}

@Test
func approveTaskIgnoresExecutorCommentCreatedBeforeReview() async throws {
    let config = CoreConfig.test
    let service = CoreService(config: config, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let router = CoreRouter(service: service)

    let (projectID, taskID) = try await makeProjectWithTask(
        service: service,
        router: router,
        reviewSettings: ProjectReviewSettings(enabled: true, approvalMode: .human),
        taskStatus: "in_progress"
    )

    await service.appendExecutorCompletionComment(
        projectID: projectID,
        taskID: taskID,
        completionNote: "Executor says the feature is complete.",
        authorActorId: "agent:builder"
    )

    let project = try await service.getProject(id: projectID)
    let taskIndex = try #require(project.tasks.firstIndex(where: { $0.id == taskID }))
    let task = project.tasks[taskIndex]
    await service.handleReviewHandoff(
        project: project,
        task: task,
        taskIndex: taskIndex,
        handoffDelegate: CoreService.TeamRetryDelegate(actorID: "human:reviewer", agentID: nil),
        event: EventEnvelope(
            messageType: .workerCompleted,
            channelId: "review-channel",
            taskId: taskID,
            workerId: "worker-1",
            payload: .object([:])
        ),
        completionArtifactPath: nil
    )

    let approveWithExecutorCommentOnly = await router.handle(
        method: "POST",
        path: "/v1/projects/\(projectID)/tasks/\(taskID)/approve",
        body: nil
    )
    #expect(approveWithExecutorCommentOnly.status == 400)

    _ = await service.addTaskComment(
        projectID: projectID,
        taskID: taskID,
        request: TaskCommentCreateRequest(
            content: "Reviewer summary: acceptable.",
            authorActorId: "human:reviewer"
        )
    )

    let approveWithReviewerComment = await router.handle(
        method: "POST",
        path: "/v1/projects/\(projectID)/tasks/\(taskID)/approve",
        body: nil
    )
    #expect(approveWithReviewerComment.status == 200)
}

@Test
func autoReviewWritesSystemCommentBeforeApproval() async throws {
    let config = CoreConfig.test
    let service = CoreService(config: config, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let router = CoreRouter(service: service)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601

    let (projectID, taskID) = try await makeProjectWithTask(
        service: service,
        router: router,
        reviewSettings: ProjectReviewSettings(enabled: true, approvalMode: .auto),
        taskStatus: "in_progress"
    )
    let project = try await service.getProject(id: projectID)
    let taskIndex = try #require(project.tasks.firstIndex(where: { $0.id == taskID }))
    let task = project.tasks[taskIndex]

    await service.handleReviewHandoff(
        project: project,
        task: task,
        taskIndex: taskIndex,
        handoffDelegate: CoreService.TeamRetryDelegate(actorID: "system:auto-review", agentID: nil),
        event: EventEnvelope(
            messageType: .workerCompleted,
            channelId: "review-channel",
            taskId: taskID,
            workerId: "worker-1",
            payload: .object([:])
        ),
        completionArtifactPath: nil
    )

    let saved = try await service.getProject(id: projectID)
    let savedTask = try #require(saved.tasks.first(where: { $0.id == taskID }))
    #expect(savedTask.status == ProjectTaskStatus.done.rawValue)

    let comments = await service.listTaskComments(projectID: projectID, taskID: taskID)
    #expect(comments.contains {
        $0.authorActorId == "system" &&
            $0.content.contains("Auto-review complete") &&
            $0.content.contains(taskID)
    })
}

@Test
func reviewObjectiveRequiresTaskLevelReviewSummaryBeforeDecision() async throws {
    let service = CoreService(config: CoreConfig.test, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let task = ProjectTask(
        id: "task-review-objective",
        title: "Review objective",
        description: "Check the handoff prompt.",
        priority: "medium",
        status: ProjectTaskStatus.needsReview.rawValue
    )

    let objective = await service.buildReviewObjective(task: task, projectID: "project-review-objective", diff: "diff --git")

    #expect(objective.contains("task-level review summary comment"))
    #expect(objective.contains("project.task_update"))
    #expect(objective.contains("completionNote"))
    #expect(objective.contains("Before approving or rejecting"))
}

@Test
func rejectTaskAppendsRejectionReasonToDescription() async throws {
    let config = CoreConfig.test
    let service = CoreService(config: config, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let router = CoreRouter(service: service)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601

    let projectID = "reject-reason-\(UUID().uuidString)"
    let createBody = try JSONEncoder().encode(
        ProjectCreateRequest(id: projectID, name: "Reject Test", description: "", channels: [])
    )
    _ = await router.handle(method: "POST", path: "/v1/projects", body: createBody)

    let taskBody = try JSONEncoder().encode(
        ProjectTaskCreateRequest(
            title: "Review me",
            description: "Original description",
            priority: "medium",
            status: "needs_review"
        )
    )
    let taskResp = await router.handle(
        method: "POST", path: "/v1/projects/\(projectID)/tasks", body: taskBody
    )
    let projectWithTask = try decoder.decode(ProjectRecord.self, from: taskResp.body)
    let taskID = try #require(projectWithTask.tasks.first?.id)

    try await service.rejectTask(projectID: projectID, taskID: taskID, reason: "Missing tests")

    let saved = try await service.getProject(id: projectID)
    let task = try #require(saved.tasks.first(where: { $0.id == taskID }))
    #expect(task.description.contains("Missing tests"))
}

@Test
func rejectEndpointReturns200WithBody() async throws {
    let config = CoreConfig.test
    let service = CoreService(config: config, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let router = CoreRouter(service: service)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601

    let (projectID, taskID) = try await makeProjectWithTask(
        service: service,
        router: router,
        taskStatus: "needs_review"
    )

    let rejectBody = try JSONEncoder().encode(TaskRejectRequest(reason: "Not ready"))
    let rejectResp = await router.handle(
        method: "POST",
        path: "/v1/projects/\(projectID)/tasks/\(taskID)/reject",
        body: rejectBody
    )
    #expect(rejectResp.status == 200)
}

// MARK: - Task Diff Endpoint Tests

@Test
func kanbanWorktreeObjectiveDoesNotRequireCommit() async {
    let service = CoreService(config: .test, persistenceBuilder: InMemoryCorePersistenceBuilder())
    var task = ProjectTask(id: "PILOT-1", title: "Edit fixture", description: "", priority: "medium", status: "ready")
    task.worktreeBranch = "sloppy/task-pilot-1"
    let project = ProjectRecord(id: "pilot", name: "Pilot", description: "", channels: [], tasks: [task], repoPath: "/tmp/repo", autopilotSettings: .init(enabled: false))
    let objective = await service.buildWorkerObjective(task: task, project: project, worktreePath: "/tmp/pilot")
    #expect(objective.contains("All code changes MUST be made inside this worktree."))
    #expect(objective.contains("A commit is not required"))
    #expect(objective.contains("status=`needs_review`"))
    #expect(!objective.contains("Commit changes to the worktree branch before completing the task."))
    #expect(!objective.contains("break it into logical commits"))
    await service.store.saveProject(project)
    let rescue = await service.delegatedTaskFinalizationInstruction(taskID: task.id)
    #expect(rescue.contains("status=`needs_review`"))
    #expect(!rescue.contains("status=`done`"))
}

@discardableResult
private func runReviewGit(_ args: [String], at directory: URL) async throws -> String {
    let result = try await runForegroundProcess(
        command: "git", arguments: args, cwd: directory, timeoutMs: 10_000, maxOutputBytes: 65_536
    )
    let resultObject = try #require(result.asObject)
    let stdout = resultObject["stdout"]?.asString ?? ""
    let stderr = resultObject["stderr"]?.asString ?? ""
    try #require(resultObject["exitCode"]?.asInt == 0, "\(args): \(stderr)")
    return stdout.trimmingCharacters(in: .newlines)
}

@Test
func kanbanTaskReviewDiffIncludesUncommittedEditsAndNewFiles() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let repo = root.appendingPathComponent("repo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try await runReviewGit(["init", "-b", "main"], at: repo)
    try "original\n".write(to: repo.appendingPathComponent("fixture.txt"), atomically: true, encoding: .utf8)
    try "ignored.txt\n".write(to: repo.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
    try await runReviewGit(["add", "."], at: repo)
    try await runReviewGit(["-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "-m", "Fixture"], at: repo)
    let head = try await runReviewGit(["rev-parse", "HEAD"], at: repo)

    let projectID = "pilot-\(UUID().uuidString.lowercased())"
    let service = CoreService(config: .test, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let taskID = "PILOT-1"
    let coreWorktreeRoot = await service.defaultWorktreeRootPath(projectID: projectID)
    defer { try? FileManager.default.removeItem(atPath: coreWorktreeRoot) }
    let checkout = try await GitWorktreeService().createWorktree(
        repoPath: repo.path, taskId: taskID, worktreeRootPath: coreWorktreeRoot
    )
    let worktree = URL(fileURLWithPath: checkout.worktreePath)
    try "staged\n".write(to: worktree.appendingPathComponent("fixture.txt"), atomically: true, encoding: .utf8)
    try await runReviewGit(["add", "fixture.txt"], at: worktree)
    try "verified edit\n".write(to: worktree.appendingPathComponent("fixture.txt"), atomically: true, encoding: .utf8)
    try "new evidence\n".write(to: worktree.appendingPathComponent("new file.txt"), atomically: true, encoding: .utf8)
    try "ignored private data\n".write(to: worktree.appendingPathComponent("ignored.txt"), atomically: true, encoding: .utf8)
    try "unrelated checkout edit\n".write(to: repo.appendingPathComponent("fixture.txt"), atomically: true, encoding: .utf8)

    var task = ProjectTask(id: taskID, title: "Edit fixture", description: "", priority: "medium", status: "needs_review")
    task.worktreeBranch = checkout.branchName
    let project = ProjectRecord(id: projectID, name: "Pilot", description: "", channels: [], tasks: [task], repoPath: repo.path)
    await service.store.saveProject(project)

    let router = CoreRouter(service: service)
    let response = await router.handle(method: "GET", path: "/v1/projects/\(projectID)/tasks/\(taskID)/diff", body: nil)
    #expect(response.status == 200)
    let diff = try JSONDecoder().decode(TaskDiffResponse.self, from: response.body)
    #expect(diff.branchName == checkout.branchName)
    #expect(diff.hasChanges)
    #expect(diff.diff.contains("+verified edit"))
    #expect(diff.diff.contains("+new evidence"))
    #expect(!diff.diff.contains("+staged"))
    #expect(!diff.diff.contains("ignored private data"))
    #expect(!diff.diff.contains("unrelated checkout edit"))
    #expect(try await runReviewGit(["rev-parse", "HEAD"], at: repo) == head)
    #expect(try await runReviewGit(["rev-parse", "HEAD"], at: worktree) == head)
    #expect(try await runReviewGit(["diff", "--cached", "--name-only"], at: worktree) == "fixture.txt")
    #expect(FileManager.default.fileExists(atPath: worktree.appendingPathComponent("new file.txt").path))

    await service.appendExecutorCompletionComment(projectID: projectID, taskID: taskID, completionNote: "Review recorded", authorActorId: "user")
    await #expect(throws: CoreService.ProjectError.conflict) {
        try await service.approveTask(projectID: projectID, taskID: taskID)
    }
    #expect(try await service.getProject(id: projectID).tasks.first?.status == "needs_review")
    #expect(try await runReviewGit(["rev-parse", "HEAD"], at: repo) == head)
    #expect(FileManager.default.fileExists(atPath: worktree.appendingPathComponent("new file.txt").path))
}

@Test
func kanbanReadyPilotHandsOffVerifiedChangesWithoutAutopilotOrCommit() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let repo = root.appendingPathComponent("repo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try await runReviewGit(["init", "-b", "main"], at: repo)
    try "original\n".write(to: repo.appendingPathComponent("fixture.txt"), atomically: true, encoding: .utf8)
    try await runReviewGit(["add", "."], at: repo)
    try await runReviewGit(["-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "-m", "Fixture"], at: repo)
    let head = try await runReviewGit(["rev-parse", "HEAD"], at: repo)

    var config = CoreConfig.test
    config.workspace = .init(name: "core", basePath: root.path)
    let service = CoreService(config: config, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let router = CoreRouter(service: service)
    try await createGeneralExecutor(router: router)
    let projectID = "pilot"
    let task = ProjectTask(id: "PILOT-1", title: "Edit fixture", description: "", priority: "medium", status: "backlog", actorId: "agent:builder")
    let project = ProjectRecord(id: projectID, name: "Pilot", description: "", channels: [.init(id: "general", title: "General", channelId: "general")], tasks: [task], repoPath: repo.path, autopilotSettings: .init(enabled: false))
    #expect(!project.autopilotSettings.enabled)
    await service.store.saveProject(project)

    // Exercise the real Ready dispatcher, worker runtime, and Git checkout using a
    // deterministic executor rather than network credentials or a model response.
    await service.runtime.updateWorkerExecutor(ToolExecutionWorkerExecutorAdapter(agentRunner: { [weak service] _, taskID, objective, directory, _, tools, _ in
        guard let service, let directory else { return nil }
        do {
            try #require(objective.contains("status=`needs_review`"))
            try #require(tools.contains("project_tasks"))
            let active = try await service.getProject(id: projectID)
            try #require(active.tasks.first?.status == "in_progress")
            let checkout = URL(fileURLWithPath: directory)
            try "verified edit\n".write(to: checkout.appendingPathComponent("fixture.txt"), atomically: true, encoding: .utf8)
            try "new evidence\n".write(to: checkout.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
            let result = try await runForegroundProcess(command: "/bin/sh", arguments: ["-c", "grep -qx 'verified edit' fixture.txt && grep -qx 'new evidence' new.txt"], cwd: checkout, timeoutMs: 10_000, maxOutputBytes: 4096)
            try #require(result.asObject?["exitCode"]?.asInt == 0)
            _ = try await service.updateProjectTask(projectID: projectID, taskID: taskID, request: .init(
                status: "needs_review", completionNote: "Verified fixture.txt and new.txt with grep.", changedBy: "agent:builder"
            ))
            return .init(summary: "Verified fixture.txt and new.txt with grep.", payload: [:])
        } catch is ExpectationFailedError {
            return nil // The failed requirement has already been recorded.
        } catch {
            Issue.record(error)
            return nil
        }
    }))
    _ = try await service.updateProjectTask(projectID: projectID, taskID: task.id, request: .init(status: "ready"))
    let deadline = ContinuousClock.now.advanced(by: .seconds(10))
    while ContinuousClock.now < deadline {
        let workers = await service.workerSnapshots()
        if workers.contains(where: { $0.taskId == task.id && ($0.status == .completed || $0.status == .failed) }) { break }
        try await Task.sleep(for: .milliseconds(50))
    }
    let workers = await service.workerSnapshots()
    try #require(workers.contains(where: { $0.taskId == task.id && $0.status == .completed }))
    let after = try await service.getProject(id: projectID)
    #expect(after.tasks.first?.status == "needs_review")
    let changes = await service.listTaskActivities(projectID: projectID, taskID: task.id).filter { $0.field == .status }
    try #require(changes.contains { $0.oldValue == "backlog" && $0.newValue == "ready" })
    try #require(changes.contains { $0.oldValue == "ready" && $0.newValue == "in_progress" })
    try #require(changes.contains { $0.oldValue == "in_progress" && $0.newValue == "needs_review" })
    let patch = try await service.getTaskDiff(projectID: projectID, taskID: task.id)
    #expect(patch.diff.contains("+verified edit"))
    #expect(patch.diff.contains("+new evidence"))
    #expect(try await runReviewGit(["rev-parse", "HEAD"], at: repo) == head)
    let checkoutPath = await service.defaultWorktreeRootPath(projectID: projectID)
    let checkout = URL(fileURLWithPath: checkoutPath).appendingPathComponent(task.id)
    #expect(try await runReviewGit(["rev-parse", "HEAD"], at: checkout) == head)
    print("Kanban pilot: ready -> in_progress -> needs_review; grep passed; both HEADs stayed \(head); tracked and untracked patches visible")
}

@Test
func kanbanReadyPreflightExplainsRouteDependenciesAndDeniedSubmission() async throws {
    let service = CoreService(config: .test, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let router = CoreRouter(service: service)
    try await createGeneralExecutor(router: router)
    let board = try await service.getActorBoard()
    _ = try await service.updateActorBoard(request: .init(nodes: board.nodes + [
        .init(id: "agent:unreachable", displayName: "Unreachable", kind: .agent, channelId: "agent:unreachable")
    ], links: board.links, teams: board.teams))
    _ = try await service.updateAgentToolsPolicy(agentID: "builder", request: .init(tools: ["project.task_update": false]))
    let projectID = "preflight"
    let route = ProjectTask(id: "PREFLIGHT-1", title: "No route", description: "", priority: "medium", status: "ready", actorId: "agent:unreachable")
    let permission = ProjectTask(id: "PREFLIGHT-2", title: "No permission", description: "", priority: "medium", status: "ready", actorId: "agent:builder")
    let dependency = ProjectTask(id: "PREFLIGHT-3", title: "Prerequisite", description: "", priority: "medium", status: "backlog")
    let waiting = ProjectTask(id: "PREFLIGHT-4", title: "Wait", description: "", priority: "medium", status: "ready", actorId: "agent:builder", dependsOnTaskIds: [dependency.id])
    let project = ProjectRecord(id: projectID, name: "Preflight", description: "", channels: [.init(id: "general", title: "General", channelId: "general")], tasks: [route, permission, dependency, waiting], repoPath: "/unused", autopilotSettings: .init(enabled: false))
    await service.store.saveProject(project)
    for id in [route.id, permission.id, waiting.id] {
        await service.handleTaskBecameReady(projectID: projectID, taskID: id)
    }
    let stored = try await service.getProject(id: projectID)
    #expect(stored.tasks.map(\.status) == ["ready", "blocked", "backlog", "backlog"])
    let routeComments = await service.listTaskComments(projectID: projectID, taskID: route.id)
    #expect(routeComments.contains { $0.content.contains("No task route from general") && $0.content.contains("agent:unreachable") })
    let permissionComments = await service.listTaskComments(projectID: projectID, taskID: permission.id)
    #expect(permissionComments.contains { $0.content.contains("builder is not allowed to use project.task_update") })
    let dependencyComments = await service.listTaskComments(projectID: projectID, taskID: waiting.id)
    #expect(dependencyComments.contains { $0.content.contains(dependency.id) })
    #expect(await service.workerSnapshots().isEmpty)
}


@Test
func taskDiffEndpointReturnsEmptyForTaskWithoutWorktree() async throws {
    let config = CoreConfig.test
    let service = CoreService(config: config, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let router = CoreRouter(service: service)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601

    let (projectID, taskID) = try await makeProjectWithTask(
        service: service,
        router: router,
        taskStatus: "needs_review"
    )

    let resp = await router.handle(method: "GET", path: "/v1/projects/\(projectID)/tasks/\(taskID)/diff", body: nil)
    #expect(resp.status == 200)
    let diffResp = try decoder.decode(TaskDiffResponse.self, from: resp.body)
    #expect(diffResp.diff == "")
    #expect(diffResp.branchName == "")
    #expect(diffResp.hasChanges == false)
}

@Test
func taskDiffHasChangesIsFalseWhenNoWorktreeBranch() async throws {
    let config = CoreConfig.test
    let service = CoreService(config: config, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let router = CoreRouter(service: service)

    let (projectID, taskID) = try await makeProjectWithTask(
        service: service,
        router: router,
        taskStatus: "needs_review"
    )

    let result = try await service.getTaskDiff(projectID: projectID, taskID: taskID)
    #expect(result.diff == "")
    #expect(result.branchName == "")
    #expect(result.hasChanges == false)
}

@Test
func worktreeCreationFailureBlocksTaskBeforeWorkerLaunch() async throws {
    let config = CoreConfig.test
    let service = CoreService(config: config, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let router = CoreRouter(service: service)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    try await createGeneralExecutor(router: router)

    let projectID = "worktree-fail-\(UUID().uuidString)"
    let createBody = try JSONEncoder().encode(
        ProjectCreateRequest(id: projectID, name: "Worktree Fail Test", description: "", channels: [])
    )
    let createResp = await router.handle(method: "POST", path: "/v1/projects", body: createBody)
    #expect(createResp.status == 201)

    let nonRepository = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: nonRepository, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: nonRepository) }
    let updateBody = try JSONEncoder().encode(
        ProjectUpdateRequest(
            repoPath: nonRepository.path,
            reviewSettings: ProjectReviewSettings(enabled: true, approvalMode: .human)
        )
    )
    let patchResponse = await router.handle(method: "PATCH", path: "/v1/projects/\(projectID)", body: updateBody)
    #expect(patchResponse.status == 200)

    let taskBody = try JSONEncoder().encode(
        ProjectTaskCreateRequest(title: "Do something", description: "", priority: "medium", status: "ready")
    )
    let taskResp = await router.handle(method: "POST", path: "/v1/projects/\(projectID)/tasks", body: taskBody)
    #expect(taskResp.status == 200)
    let projectWithTask = try decoder.decode(ProjectRecord.self, from: taskResp.body)
    let taskID = try #require(projectWithTask.tasks.first?.id)

    await service.handleTaskBecameReady(projectID: projectID, taskID: taskID)

    let getResp = await router.handle(method: "GET", path: "/v1/projects/\(projectID)", body: nil)
    #expect(getResp.status == 200)
    let project = try decoder.decode(ProjectRecord.self, from: getResp.body)
    let task = try #require(project.tasks.first(where: { $0.id == taskID }))
    #expect(task.status == ProjectTaskStatus.blocked.rawValue)
    #expect(task.worktreeBranch == nil)
    let workers = await service.workerSnapshots()
    #expect(!workers.contains { $0.taskId == taskID })
}

@Test
func projectSourceControlProviderCreatesTaskWorktreeAndIsStoredOnTask() async throws {
    let config = CoreConfig.test
    let service = CoreService(config: config, persistenceBuilder: InMemoryCorePersistenceBuilder())
    await service.registerSourceControlProvider(FakeSourceControlProvider())
    let router = CoreRouter(service: service)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    try await createGeneralExecutor(router: router)

    let repoURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("provider-route-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: repoURL, withIntermediateDirectories: true)

    let projectID = "provider-route-\(UUID().uuidString)"
    let createBody = try JSONEncoder().encode(
        ProjectCreateRequest(
            id: projectID,
            name: "Provider Route Test",
            repoPath: repoURL.path,
            sourceControlProviderId: "fake-sc"
        )
    )
    let createResp = await router.handle(method: "POST", path: "/v1/projects", body: createBody)
    #expect(createResp.status == 201)

    let taskBody = try JSONEncoder().encode(
        ProjectTaskCreateRequest(title: "Do something", description: "", priority: "medium", status: "ready")
    )
    let taskResp = await router.handle(method: "POST", path: "/v1/projects/\(projectID)/tasks", body: taskBody)
    #expect(taskResp.status == 200)
    let projectWithTask = try decoder.decode(ProjectRecord.self, from: taskResp.body)
    let taskID = try #require(projectWithTask.tasks.first?.id)

    await service.handleTaskBecameReady(projectID: projectID, taskID: taskID)

    let getResp = await router.handle(method: "GET", path: "/v1/projects/\(projectID)", body: nil)
    #expect(getResp.status == 200)
    let project = try decoder.decode(ProjectRecord.self, from: getResp.body)
    let task = try #require(project.tasks.first(where: { $0.id == taskID }))
    #expect(project.worktreeRootPath?.hasSuffix("/worktrees/\(projectID)") == true)
    #expect(task.worktreeBranch == "fake/\(taskID)")
    #expect(task.sourceControlProviderId == "fake-sc")

    let updateBody = try JSONEncoder().encode(ProjectUpdateRequest(sourceControlProviderId: "git-cli"))
    let updateResp = await router.handle(method: "PATCH", path: "/v1/projects/\(projectID)", body: updateBody)
    #expect(updateResp.status == 200)

    let diffResp = await router.handle(method: "GET", path: "/v1/projects/\(projectID)/tasks/\(taskID)/diff", body: nil)
    #expect(diffResp.status == 200)
    let diff = try decoder.decode(TaskDiffResponse.self, from: diffResp.body)
    #expect(diff.diff == "fake diff")
}

@Test
func taskDiffEndpointReturns404ForUnknownTask() async throws {
    let config = CoreConfig.test
    let service = CoreService(config: config, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let router = CoreRouter(service: service)

    let resp = await router.handle(method: "GET", path: "/v1/projects/nonexistent/tasks/nonexistent/diff", body: nil)
    #expect(resp.status == 404)
}

// MARK: - Review Comments Endpoint Tests

@Test
func reviewCommentsListEmptyForNewTask() async throws {
    let config = CoreConfig.test
    let service = CoreService(config: config, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let router = CoreRouter(service: service)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601

    let (projectID, taskID) = try await makeProjectWithTask(
        service: service,
        router: router,
        taskStatus: "needs_review"
    )

    let resp = await router.handle(method: "GET", path: "/v1/projects/\(projectID)/tasks/\(taskID)/review-comments", body: nil)
    #expect(resp.status == 200)
    let comments = try decoder.decode([ReviewComment].self, from: resp.body)
    #expect(comments.isEmpty)
}

@Test
func reviewCommentCreateAndList() async throws {
    let config = CoreConfig.test
    let service = CoreService(config: config, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let router = CoreRouter(service: service)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601

    let (projectID, taskID) = try await makeProjectWithTask(
        service: service,
        router: router,
        taskStatus: "needs_review"
    )

    let createBody = try encoder.encode(ReviewCommentCreateRequest(
        filePath: "Sources/Foo.swift",
        lineNumber: 42,
        side: "new",
        content: "This looks wrong",
        author: "user"
    ))
    let createResp = await router.handle(
        method: "POST",
        path: "/v1/projects/\(projectID)/tasks/\(taskID)/review-comments",
        body: createBody
    )
    #expect(createResp.status == 201)
    let created = try decoder.decode(ReviewComment.self, from: createResp.body)
    #expect(created.filePath == "Sources/Foo.swift")
    #expect(created.lineNumber == 42)
    #expect(created.content == "This looks wrong")
    #expect(created.resolved == false)

    let listResp = await router.handle(method: "GET", path: "/v1/projects/\(projectID)/tasks/\(taskID)/review-comments", body: nil)
    #expect(listResp.status == 200)
    let comments = try decoder.decode([ReviewComment].self, from: listResp.body)
    #expect(comments.count == 1)
    #expect(comments[0].id == created.id)
}

@Test
func reviewCommentResolve() async throws {
    let config = CoreConfig.test
    let service = CoreService(config: config, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let router = CoreRouter(service: service)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601

    let (projectID, taskID) = try await makeProjectWithTask(
        service: service,
        router: router,
        taskStatus: "needs_review"
    )

    let createBody = try encoder.encode(ReviewCommentCreateRequest(
        filePath: "main.swift",
        content: "Fix this",
        author: "user"
    ))
    let createResp = await router.handle(
        method: "POST",
        path: "/v1/projects/\(projectID)/tasks/\(taskID)/review-comments",
        body: createBody
    )
    let created = try decoder.decode(ReviewComment.self, from: createResp.body)

    let updateBody = try encoder.encode(ReviewCommentUpdateRequest(resolved: true))
    let updateResp = await router.handle(
        method: "PATCH",
        path: "/v1/projects/\(projectID)/tasks/\(taskID)/review-comments/\(created.id)",
        body: updateBody
    )
    #expect(updateResp.status == 200)
    let updated = try decoder.decode(ReviewComment.self, from: updateResp.body)
    #expect(updated.resolved == true)
}

@Test
func reviewCommentDelete() async throws {
    let config = CoreConfig.test
    let service = CoreService(config: config, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let router = CoreRouter(service: service)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601

    let (projectID, taskID) = try await makeProjectWithTask(
        service: service,
        router: router,
        taskStatus: "needs_review"
    )

    let createBody = try encoder.encode(ReviewCommentCreateRequest(
        filePath: "file.swift",
        content: "Delete me",
        author: "user"
    ))
    let createResp = await router.handle(
        method: "POST",
        path: "/v1/projects/\(projectID)/tasks/\(taskID)/review-comments",
        body: createBody
    )
    let created = try decoder.decode(ReviewComment.self, from: createResp.body)

    let deleteResp = await router.handle(
        method: "DELETE",
        path: "/v1/projects/\(projectID)/tasks/\(taskID)/review-comments/\(created.id)",
        body: nil
    )
    #expect(deleteResp.status == 200)

    let listResp = await router.handle(method: "GET", path: "/v1/projects/\(projectID)/tasks/\(taskID)/review-comments", body: nil)
    let comments = try decoder.decode([ReviewComment].self, from: listResp.body)
    #expect(comments.isEmpty)
}

// MARK: - ActorNode systemRole in ActorBoard

@Test
func actorBoardAdminNodeHasManagerSystemRole() async throws {
    let config = CoreConfig.test
    let service = CoreService(config: config, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let router = CoreRouter(service: service)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601

    let getBoardResp = await router.handle(method: "GET", path: "/v1/actors/board", body: nil)
    #expect(getBoardResp.status == 200)

    let board = try decoder.decode(ActorBoardSnapshot.self, from: getBoardResp.body)
    let adminNode = try #require(board.nodes.first(where: { $0.id == "human:admin" }))
    #expect(adminNode.systemRole == .manager)
}

@Test
func actorBoardNodeWithReviewerRolePersists() async throws {
    let config = CoreConfig.test
    let service = CoreService(config: config, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let router = CoreRouter(service: service)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601

    let getBoardResp = await router.handle(method: "GET", path: "/v1/actors/board", body: nil)
    #expect(getBoardResp.status == 200)
    let board = try decoder.decode(ActorBoardSnapshot.self, from: getBoardResp.body)

    let reviewerNode = ActorNode(
        id: "human:reviewer-1",
        displayName: "Code Reviewer",
        kind: .human,
        role: "Reviewer",
        systemRole: .reviewer,
        positionX: 300,
        positionY: 200
    )
    var updatedNodes = board.nodes
    updatedNodes.append(reviewerNode)

    let updateRequest = ActorBoardUpdateRequest(
        nodes: updatedNodes,
        links: board.links,
        teams: board.teams
    )
    let updateBody = try encoder.encode(updateRequest)
    let updateResp = await router.handle(method: "PUT", path: "/v1/actors/board", body: updateBody)
    #expect(updateResp.status == 200)

    let afterResp = await router.handle(method: "GET", path: "/v1/actors/board", body: nil)
    let afterBoard = try decoder.decode(ActorBoardSnapshot.self, from: afterResp.body)
    let savedNode = try #require(afterBoard.nodes.first(where: { $0.id == "human:reviewer-1" }))
    #expect(savedNode.systemRole == .reviewer)
    #expect(savedNode.displayName == "Code Reviewer")
}

@Test
func reviewedKanbanWorkerFinalizesThroughDelegateOnly() async throws {
    let service = CoreService(config: .test, persistenceBuilder: InMemoryCorePersistenceBuilder())
    let task = ProjectTask(id: "reviewed-pilot", title: "Edit fixture", description: "", priority: "medium", status: "in_progress")
    let project = ProjectRecord(id: "reviewed-pilot", name: "Pilot", description: "", channels: [], tasks: [task], autopilotSettings: .init(enabled: false))
    var run = KanbanQueueRun(projectId: project.id, taskId: task.id, intent: .execute)
    run.phase = .running
    run.reviewRequired = true
    run.currentTaskId = task.id
    try await service.saveKanbanQueueRun(run)
    await service.store.saveProject(project)

    let objective = await service.buildWorkerObjective(task: task, project: project, worktreePath: "/tmp/pilot")
    let rescue = await service.delegatedTaskFinalizationInstruction(taskID: task.id)
    for instruction in [objective, rescue] {
        #expect(instruction.contains("agent_delegate.finish"))
        #expect(!instruction.contains("status=`needs_review`"))
        #expect(!instruction.contains("status=`done`"))
    }
}
