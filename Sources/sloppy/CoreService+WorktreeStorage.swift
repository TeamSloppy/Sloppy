import Foundation
import PluginSDK
import Protocols
#if os(Windows)
import WinSDK
#endif

enum WorktreeStorageError: LocalizedError {
    case invalidLimit
    case usageUnavailable
    case limitReached(Int)

    var errorDescription: String? {
        switch self {
        case .invalidLimit: "Enter a positive whole number of gigabytes."
        case .usageUnavailable: "Could not measure worktree disk usage."
        case .limitReached(let limit): "This checkout would exceed the \(limit) GB worktree limit. Clean up worktrees or raise the limit in Settings → Worktrees."
        }
    }
}

extension CoreService {
    private static let bytesPerGB: Int64 = 1_000_000_000

    var managedWorktreesURL: URL {
        workspaceRootURL.appendingPathComponent("worktrees", isDirectory: true)
    }

    private var worktreeStorageSettingsURL: URL {
        workspaceRootURL.appendingPathComponent("worktree-storage.json")
    }

    private func acquireWorktreeStorage() async {
        if worktreeStorageIsBusy {
            await withCheckedContinuation { worktreeStorageWaiters.append($0) }
        } else {
            worktreeStorageIsBusy = true
        }
    }

    private func releaseWorktreeStorage() {
        if worktreeStorageWaiters.isEmpty {
            worktreeStorageIsBusy = false
        } else {
            worktreeStorageWaiters.removeFirst().resume()
        }
    }

    private func worktreeLimitGB() throws -> Int {
        do {
            let settings = try JSONDecoder().decode(WorktreeStorageLimit.self, from: Data(contentsOf: worktreeStorageSettingsURL))
            _ = try Self.worktreeLimitBytes(settings.limitGB)
            return settings.limitGB
        } catch CocoaError.fileReadNoSuchFile {
            return 32
        }
    }

    private static func worktreeLimitBytes(_ limitGB: Int) throws -> Int64 {
        let (bytes, overflow) = Int64(limitGB).multipliedReportingOverflow(by: bytesPerGB)
        guard bytes > 0, !overflow else { throw WorktreeStorageError.invalidLimit }
        return bytes
    }

    static func checkWorktreeCapacity(_ status: WorktreeStorageStatus, checkoutBytes: Int64 = 1) throws {
        let limit = try worktreeLimitBytes(status.limitGB)
        guard checkoutBytes <= limit - status.usedBytes else { throw WorktreeStorageError.limitReached(status.limitGB) }
    }

    private nonisolated static func worktreeUsage(at url: URL) async throws -> Int64 {
        do {
            _ = try FileManager.default.attributesOfItem(atPath: url.path)
        } catch CocoaError.fileReadNoSuchFile {
            return 0
        }
#if os(Windows)
        // Walk the checkout without following junctions or symlinks into other
        // projects. GetCompressedFileSizeW accounts for sparse and compressed files.
        var pending = [url]
        var bytes: Int64 = 0
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while let item = pending.popLast() {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw WorktreeStorageError.usageUnavailable }
            let attributes = item.path.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
            guard attributes != DWORD.max else { throw WorktreeStorageError.usageUnavailable }
            if attributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0 {
                guard item != url else { throw WorktreeStorageError.usageUnavailable }
                continue
            }
            if attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0 {
                pending += try FileManager.default.contentsOfDirectory(at: item, includingPropertiesForKeys: nil)
                await Task.yield()
                continue
            }
            let size = try item.path.withCString(encodedAs: UTF16.self) { path in
                var high: DWORD = 0
                SetLastError(0)
                let low = GetCompressedFileSizeW(path, &high)
                guard low != DWORD.max || GetLastError() == 0 else { throw WorktreeStorageError.usageUnavailable }
                return UInt64(high) << 32 | UInt64(low)
            }
            guard size <= UInt64(Int64.max - bytes) else { throw WorktreeStorageError.usageUnavailable }
            bytes += Int64(size)
        }
        return bytes
#else
        let result = try await runForegroundProcess(
            command: "/usr/bin/du", arguments: ["-sk", url.resolvingSymlinksInPath().path], cwd: nil,
            timeoutMs: 30_000, maxOutputBytes: 16_384
        )
        guard let output = result.asObject, output["timedOut"] == .bool(false), output["exitCode"]?.asInt == 0,
              let blocks = output["stdout"]?.asString?.split(whereSeparator: \.isWhitespace).first.flatMap({ Int64($0) }),
              blocks >= 0, blocks <= Int64.max / 1024 else { throw WorktreeStorageError.usageUnavailable }
        return blocks * 1024
#endif
    }

    func worktreeStorageStatus() async throws -> WorktreeStorageStatus {
        await acquireWorktreeStorage()
        defer { releaseWorktreeStorage() }
        return try await readWorktreeStorageStatus()
    }

    private func readWorktreeStorageStatus() async throws -> WorktreeStorageStatus {
        let limit = try worktreeLimitGB()
        return try await .init(limitGB: limit, usedBytes: Self.worktreeUsage(at: managedWorktreesURL))
    }

    func setWorktreeStorageLimit(_ settings: WorktreeStorageLimit) async throws -> WorktreeStorageStatus {
        _ = try Self.worktreeLimitBytes(settings.limitGB)
        await acquireWorktreeStorage()
        defer { releaseWorktreeStorage() }
        let url = worktreeStorageSettingsURL
        let usage = try await Self.worktreeUsage(at: managedWorktreesURL)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(settings).write(to: url, options: .atomic)
        return .init(limitGB: settings.limitGB, usedBytes: usage)
    }

    func createManagedWorktree(
        provider: any SourceControlProvider, repoPath: String, taskID: String, baseBranch: String, rootPath: String
    ) async throws -> SourceControlWorktreeResult {
        guard normalizedEntityID(taskID) == taskID, taskID != ".", taskID != ".." else { throw ProjectError.invalidTaskID }
        await acquireWorktreeStorage()
        defer { releaseWorktreeStorage() }
        try Task.checkCancellation()
        let managedRoot = URL(fileURLWithPath: canonicalWorkflowDirectory(managedWorktreesURL.path), isDirectory: true)
        let projectRoot = URL(fileURLWithPath: rootPath, isDirectory: true).standardizedFileURL
        let expectedRoot = managedRoot.appendingPathComponent(projectRoot.lastPathComponent, isDirectory: true)
        guard canonicalWorkflowDirectory(projectRoot.deletingLastPathComponent().path) == managedRoot.path,
              canonicalWorkflowDirectory(projectRoot.path) == expectedRoot.path else { throw GitWorktreeError.invalidPath }
        let status = try await readWorktreeStorageStatus()
        try Self.checkWorktreeCapacity(status)

        let result = try await provider.createWorktree(
            repoPath: repoPath, taskId: taskID, baseBranch: baseBranch, worktreeRootPath: rootPath
        )
        // A node plug-in may have created its checkout on a different machine.
        guard provider is GitCLISourceControlProvider else { return result }
        do {
            let checkout = URL(fileURLWithPath: result.worktreePath, isDirectory: true)
            let bytes = try await Self.worktreeUsage(at: checkout)
            try Self.checkWorktreeCapacity(status, checkoutBytes: bytes)
            return result
        } catch {
            do {
                try await gitWorktreeService.removeWorktree(repoPath: repoPath, worktreePath: result.worktreePath)
            } catch {
                logger.warning("worktree.quota_checkout_preserved", metadata: ["error": .string(error.localizedDescription)])
            }
            throw error
        }
    }

    func cleanWorktreeStorage() async throws -> WorktreeStorageCleanup {
        await acquireWorktreeStorage()
        defer { releaseWorktreeStorage() }
        let removed = await removeMergedTaskWorktrees()
        return try await .init(storage: readWorktreeStorageStatus(), removedCount: removed)
    }

    func maintainWorktreeStorage() async {
        guard !worktreeStorageIsBusy else { return }
        await acquireWorktreeStorage()
        defer { releaseWorktreeStorage() }
        _ = await removeMergedTaskWorktrees()
    }

    func cleanMergedTaskWorktree(projectID: String, taskID: String, merge: (head: String, target: String)? = nil) async {
        await acquireWorktreeStorage()
        defer { releaseWorktreeStorage() }
        guard let project = await store.project(id: projectID), let task = project.tasks.first(where: { $0.id == taskID }) else { return }
        _ = await removeMergedTaskWorktree(project: project, task: task, merge: merge)
    }

    private func removeMergedTaskWorktrees() async -> Int {
        var removed = 0
        for project in await store.listProjects() where project.repoPath != nil {
            for task in project.tasks where task.statusValue == .done {
                if Task.isCancelled { return removed }
                if await removeMergedTaskWorktree(project: project, task: task, merge: nil) { removed += 1 }
            }
        }
        return removed
    }

    private func removeMergedTaskWorktree(project: ProjectRecord, task: ProjectTask, merge: (head: String, target: String)?) async -> Bool {
        guard task.statusValue == .done, let repoPath = project.repoPath,
              normalizedProjectID(project.id) == project.id, normalizedEntityID(task.id) == task.id,
              ![".", ".."].contains(project.id), ![".", ".."].contains(task.id),
              sourceControlProvider(for: project, task: task) is GitCLISourceControlProvider else { return false }
        let root = managedWorktreesURL.resolvingSymlinksInPath()
        let path = root.appendingPathComponent(project.id).appendingPathComponent(task.id)
        let gitEntry = path.appendingPathComponent(".git").path
        guard path.resolvingSymlinksInPath().path == path.path,
              let attributes = try? FileManager.default.attributesOfItem(atPath: gitEntry),
              attributes[.type] as? FileAttributeType == .typeRegular else { return false }

        do {
            let generatedBranch = GitWorktreeService.taskBranchBaseName(task.id)
            let expectedBranch = merge?.head ?? task.worktreeBranch
            guard let branch = try await gitWorktreeService.currentBranchLabel(repoPath: path.path),
                  expectedBranch.map({ $0 == branch }) ?? (branch == generatedBranch || branch.hasPrefix(generatedBranch + "-")),
                  try await gitWorktreeService.taskCheckoutMatches(repoPath: repoPath, worktreePath: path.path, branchName: branch),
                  try await gitWorktreeService.isMergedCheckout(repoPath: repoPath, worktreePath: path.path, targetBranch: merge?.target),
                  try await !launches.retainsCheckout(path.path) else { return false }

            // A workflow or a project can explicitly reuse a task checkout.
            let projects = await store.listProjects()
            func usesCheckout(_ directory: String) -> Bool {
                let canonical = URL(fileURLWithPath: directory).resolvingSymlinksInPath().path
                return canonical == path.path || canonical.hasPrefix(path.path + "/")
            }
            for linked in projects {
                if (linked.directoryPaths + [linked.repoPath].compactMap { $0 }).contains(where: usesCheckout) { return false }
                let runs = await store.listWorkflowRuns(projectId: linked.id)
                if runs.contains(where: { run in
                    ![.completed, .failed, .cancelled].contains(run.status)
                        && run.environment.map { usesCheckout($0.workingDirectory) } == true
                }) { return false }
            }
            guard !(await runtime.workerSnapshots()).contains(where: {
                $0.taskId == task.id && [.queued, .running, .waitingInput].contains($0.status)
            }), let latest = await store.project(id: project.id), latest.repoPath == repoPath,
                latest.tasks.first(where: { $0.id == task.id }) == task,
                root == managedWorktreesURL.resolvingSymlinksInPath(),
                !pendingTaskLaunches.contains(ProjectTaskKey(projectID: project.id, taskID: task.id)),
                !projectExecutionSessions.values.contains(where: { $0.projectID == project.id && $0.taskID == task.id }) else { return false }

            removingWorktreePath = path.path
            defer { removingWorktreePath = nil }
            // Git refuses dirty, untracked, locked and unregistered checkouts without --force.
            try await gitWorktreeService.removeWorktree(repoPath: repoPath, worktreePath: path.path)
            await clearRemovedTaskCheckout(projectID: project.id, task: task)
            return true
        } catch {
            logger.debug("worktree.cleanup_preserved", metadata: ["path": .string(path.path), "error": .string(error.localizedDescription)])
            return false
        }
    }

    private func clearRemovedTaskCheckout(projectID: String, task: ProjectTask) async {
        guard task.worktreeBranch != nil, var project = await store.project(id: projectID),
              let index = project.tasks.firstIndex(of: task) else { return }
        project.tasks[index].worktreeBranch = nil
        await store.saveProject(project)
        await kanbanEventService.push(KanbanEvent(type: .taskUpdated, projectId: projectID, task: project.tasks[index]))
    }
}
