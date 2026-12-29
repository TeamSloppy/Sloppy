import AgentRuntime
import Foundation
import Logging

actor RecoveryManager {
    private var store: any PersistenceStore
    private let runtime: RuntimeSystem
    private let logger: Logger
    private var recovery: Task<Void, Never>?
    private(set) var restoredDispatchIDs: Set<String> = []

    init(store: any PersistenceStore, runtime: RuntimeSystem, logger: Logger) {
        self.store = store
        self.runtime = runtime
        self.logger = logger
    }

    func updateStore(_ store: any PersistenceStore) {
        self.store = store
        recovery?.cancel()
        recovery = nil
        restoredDispatchIDs = []
    }

    func recoverIfNeeded() async {
        if let recovery { return await recovery.value }
        let task = Task { await self.recover() }
        recovery = task
        await task.value
    }

    private func recover() async {
        let channels = await store.listPersistedChannels()
        let tasks = await store.listPersistedTasks()
        let events = await store.listPersistedEvents()
        let artifacts = await store.listPersistedArtifacts()
        let projects = await store.listProjects()

        let runtimeChannels = channels.map {
            RecoveryChannelState(
                id: $0.id,
                createdAt: $0.createdAt,
                updatedAt: $0.updatedAt
            )
        }
        let runtimeTasks = tasks.map {
            RecoveryTaskState(
                id: $0.id,
                channelId: $0.channelId,
                status: $0.status,
                title: $0.title,
                objective: $0.objective,
                createdAt: $0.createdAt,
                updatedAt: $0.updatedAt
            )
        }
        let runtimeArtifacts = artifacts.map {
            RecoveryArtifactState(
                id: $0.id,
                content: $0.content,
                createdAt: $0.createdAt
            )
        }

        guard !Task.isCancelled else { return }
        restoredDispatchIDs = Set(projects.flatMap { $0.tasks.compactMap { $0.dispatch?.workerID } })
        await runtime.recover(
            channels: runtimeChannels,
            tasks: runtimeTasks,
            events: events,
            artifacts: runtimeArtifacts
        )

        for project in projects {
            let activeInitiatives = await store.listInitiatives(projectID: project.id).filter {
                $0.phase != .done && $0.phase != .abandoned
            }
            if !activeInitiatives.isEmpty {
                logger.info(
                    "runtime.recovery.initiatives",
                    metadata: [
                        "project_id": .string(project.id),
                        "active_initiatives": .stringConvertible(activeInitiatives.count)
                    ]
                )
            }
        }

        logger.info(
            "runtime.recovery.completed",
            metadata: [
                "channels": .stringConvertible(runtimeChannels.count),
                "tasks": .stringConvertible(runtimeTasks.count),
                "events": .stringConvertible(events.count),
                "artifacts": .stringConvertible(runtimeArtifacts.count)
            ]
        )
    }
}
