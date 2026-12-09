import Foundation
import Observation
import SloppyClientCore
import SloppyClientUI
import SwiftUI
import UniformTypeIdentifiers

extension ChatScreenViewModel {
    public func loadInitialData() {
        guard !didLoadInitialData, initialDataTask == nil else { return }

        initialDataTask = Task { @MainActor [weak self] in
            await self?.performInitialDataLoad()
        }
    }

    public func waitForInitialData() async {
        loadInitialData()
        let task = initialDataTask
        await task?.value
    }

    private func performInitialDataLoad() async {
        guard !didLoadInitialData, !isLoadingInitialData else { return }

        isLoadingInitialData = true
        let expectedSessionID = settings.lastSessionId
        let expectedProjectID = settings.lastProjectId
        await restoreInitialDataFromCache()
        guard !Task.isCancelled else { return }

        // Cached data is enough to render the workspace. Network refreshes
        // continue after this flag releases the initial loading screen.
        didLoadInitialData = true

        await revalidateInitialData()
        guard !Task.isCancelled else { return }
        isLoadingInitialData = false
        let unresolvedRestoration = isResolvingInitialConversation && selectedSessionId == nil
            && (expectedSessionID != nil || expectedProjectID != nil)
        isResolvingInitialConversation = false
        if (selectedAgent == nil && (pendingSessionSummary != nil || pendingNavigationRequest != nil)) || unresolvedRestoration {
            transcriptLoadError = "Could not load the conversation catalog. Retry when the connection is available."
        }
        initialDataTask = nil
    }

    public func installAggregatedSessionCatalog(_ sessions: [ChatSessionSummary]) {
        sessionLoadGeneration += 1
        isLoadingSessions = false
        sessionCatalog = sortSessions(
            ChatSessionCatalog.mergeAggregated(existing: sessionCatalog, incoming: sessions)
        )
    }

    public func removeSessionFromCatalog(_ session: ChatSessionSummary) {
        sessionCatalog.removeAll { $0.storageID == session.storageID }
    }

    public func loadSessions(for agent: APIAgentRecord, projectId: String? = nil) async {
        sessionLoadGeneration += 1
        let generation = sessionLoadGeneration
        isLoadingSessions = true

        let cached = await cacheStore.loadSessions(agentId: agent.id, projectId: projectId)
        guard generation == sessionLoadGeneration else { return }
        sessions = sortSessions(cached.filter(isSessionVisibleInContext))

        do {
            if let projectId, !createsSeparateProjectChat {
                _ = try? await apiClient.openLongChat(agentId: agent.id, projectId: projectId)
            }
            let fetched = try await apiClient.fetchAgentSessions(agentId: agent.id, projectId: projectId, includeWorkers: true)
            guard generation == sessionLoadGeneration else { return }
            let filtered = fetched.filter { $0.kind != "heartbeat" }
            sessions = sortSessions(filtered.filter(isSessionVisibleInContext))
            await cacheStore.cacheSessions(agentId: agent.id, projectId: projectId, sessions: filtered)
        } catch {
            // Keep the cached snapshot visible while offline.
        }

        if generation == sessionLoadGeneration {
            isLoadingSessions = false
        }
    }

    private func loadSessionCatalog(for agents: [APIAgentRecord]) async {
        sessionLoadGeneration += 1
        let generation = sessionLoadGeneration
        isLoadingSessions = true

        var cachedBatches: [[ChatSessionSummary]] = []
        var batchesByAgent: [String: [ChatSessionSummary]] = [:]
        for agent in agents {
            let cached = await cacheStore.loadSessions(agentId: agent.id)
            cachedBatches.append(cached)
            batchesByAgent[agent.id] = cached
        }
        guard generation == sessionLoadGeneration else { return }
        sessionCatalog = sortSessions(ChatSessionCatalog.merge(cachedBatches).filter(isSessionVisibleInContext))

        // #region agent debug
#if DEBUG
        let catalogTraceStart = ContinuousClock.now
        ChatLatencyTrace.record("H1", "catalog", "fetch-started", data: ["agents": String(agents.count), "generation": String(generation)])
#endif
// #endregion
        let apiClient = apiClient
        let results = await withTaskGroup(
            of: SessionCatalogFetchResult.self,
            returning: [SessionCatalogFetchResult].self
        ) { group in
            for agent in agents {
                group.addTask {
                    SessionCatalogFetchResult(
                        agentId: agent.id,
                        sessions: try? await apiClient.fetchAgentSessions(agentId: agent.id, includeWorkers: true)
                    )
                }
            }

            var results: [SessionCatalogFetchResult] = []
            for await result in group {
                // #region agent debug
#if DEBUG
                ChatLatencyTrace.record("H1", "catalog", "agent-result", data: ["agent": result.agentId, "count": String(result.sessions?.count ?? 0), "success": String(result.sessions != nil), "elapsed_ms": ChatLatencyTrace.milliseconds(since: catalogTraceStart), "generation": String(generation)])
#endif
// #endregion
                guard generation == sessionLoadGeneration, !Task.isCancelled else {
                    group.cancelAll()
                    break
                }
                if let fetched = result.sessions {
                    batchesByAgent[result.agentId] = fetched.filter { $0.kind != "heartbeat" }
                    // A slow or unavailable agent must not hide already fetched chats.
                    // Preserve the other agents' cached snapshots until their replies arrive.
                    sessionCatalog = sortSessions(ChatSessionCatalog.merge(Array(batchesByAgent.values)))
                    // #region agent debug
                    #if DEBUG
                    ChatLatencyTrace.record("H1", "catalog", "partial-published", data: ["count": String(sessionCatalog.count), "elapsed_ms": ChatLatencyTrace.milliseconds(since: catalogTraceStart), "generation": String(generation)])
                    #endif
                    // #endregion
                }
                results.append(result)
            }
            return results
        }

        guard generation == sessionLoadGeneration, !Task.isCancelled else { return }
        var batches: [[ChatSessionSummary]] = []
        for result in results {
            if let fetched = result.sessions {
                let filtered = fetched.filter { $0.kind != "heartbeat" }
                batches.append(filtered)
                await cacheStore.cacheSessions(
                    agentId: result.agentId,
                    projectId: nil,
                    sessions: filtered
                )
            } else {
                batches.append(await cacheStore.loadSessions(agentId: result.agentId))
            }
        }

        guard generation == sessionLoadGeneration else { return }
        sessionCatalog = sortSessions(ChatSessionCatalog.merge(batches).filter(isSessionVisibleInContext))
        // #region agent debug
#if DEBUG
        ChatLatencyTrace.record("H1", "catalog", "published", data: ["count": String(sessionCatalog.count), "elapsed_ms": ChatLatencyTrace.milliseconds(since: catalogTraceStart), "generation": String(generation)])
#endif
// #endregion
        isLoadingSessions = false
    }

    public func refreshCurrentContext() async {
        guard let agent = selectedAgent else {
            return
        }

        if loadsGlobalSessionCatalog {
            await loadSessionCatalog(for: agents)
        }
        await loadSessions(for: agent, projectId: activeTaskId == nil ? activeProjectId : nil)

        if let selectedSessionId {
            await hydrateSession(agentId: agent.id, sessionId: selectedSessionId)
        }
    }

    private func restoreInitialDataFromCache() async {
        async let cachedAgentsRequest = cacheStore.loadAgents()
        async let cachedProjectsRequest = cacheStore.loadProjects()

        let cachedAgents = await cachedAgentsRequest
        agents = workspaceContext == nil ? cachedAgents : cachedAgents.filter { $0.isSystem != true }
        projects = await cachedProjectsRequest
        restoreLastProjectContextIfAvailable()
        await restoreInitialAgentContext(using: agents, loadsCachedSessionsOnly: true)
    }

    private func revalidateInitialData() async {
        async let agentsRequest: [APIAgentRecord]? = try? await apiClient.fetchAgents()
        async let modelsRequest: [ChatModelOption]? = try? await apiClient.fetchAvailableModels()
        async let projectsRevalidation: Void = revalidateInitialProjects()

        let fetchedAgents = await agentsRequest
        if let fetchedAgents {
            agents = workspaceContext == nil ? fetchedAgents : fetchedAgents.filter { $0.isSystem != true }
            await cacheStore.cacheAgents(fetchedAgents)
        }
        await restoreInitialAgentContext(using: agents, loadsCachedSessionsOnly: false)
        if let fetchedModels = await modelsRequest {
            applyAvailableModels(fetchedModels)
        }
        await projectsRevalidation
    }

    private func revalidateInitialProjects() async {
        if let fetchedProjects = try? await apiClient.fetchProjectSummaries() {
            projects = fetchedProjects
            await cacheStore.cacheProjects(fetchedProjects)
            restoreLastProjectContextIfAvailable()
        }
    }

    private func restoreInitialAgentContext(
        using availableAgents: [APIAgentRecord],
        loadsCachedSessionsOnly: Bool
    ) async {
        guard !Task.isCancelled else { return }
        if let pending = pendingSessionSummary,
           availableAgents.contains(where: { $0.id == pending.agentId }) {
            // Explicit navigation does not depend on enumerating any agent's sessions.
            openSessionFromSummary(pending)
        }
        if pendingSessionSummary != nil, !loadsCachedSessionsOnly {
            isResolvingInitialConversation = false
            transcriptLoadError = "Could not load the agent for this conversation."
            // Keep the summary so Retry can re-fetch the agent list.
            return
        }
        let preferredAgentId = selectedAgent?.id ?? settings.lastAgentId
        guard let agent = availableAgents.first(where: { $0.id == preferredAgentId })
            ?? availableAgents.first else {
            return
        }

        selectedAgent = agent
        if workspaceContext == nil { settings.lastAgentId = agent.id }
        restoreModelSelection(agentId: agent.id, sessionId: selectedSessionId)

        if loadsGlobalSessionCatalog || workspaceContext != nil {
            if loadsCachedSessionsOnly {
                var batches: [[ChatSessionSummary]] = []
                for availableAgent in availableAgents {
                    batches.append(await cacheStore.loadSessions(agentId: availableAgent.id))
                }
                sessionCatalog = sortSessions(ChatSessionCatalog.merge(batches).filter(isSessionVisibleInContext))
            } else {
                await loadSessionCatalog(for: availableAgents)
            }
            sessions = sortSessions(sessionCatalog.filter {
                isSessionVisibleInContext($0) && $0.agentId == agent.id
                    && (activeSessionProjectFilter == nil || $0.projectId == activeSessionProjectFilter)
            })
        } else if loadsCachedSessionsOnly {
            let cached = await cacheStore.loadSessions(
                agentId: agent.id,
                projectId: activeSessionProjectFilter
            )
            sessions = sortSessions(cached.filter { $0.kind != "heartbeat" })
        } else {
            await loadSessions(for: agent, projectId: activeSessionProjectFilter)
        }

        if !loadsCachedSessionsOnly, !createsSeparateProjectChat,
           let projectId = activeProjectId, activeTaskId == nil,
           let main = try? await apiClient.openLongChat(agentId: agent.id, projectId: projectId) {
            upsertSessionSummary(main)
            if restoresLastSession, selectedSessionId == nil, pendingSessionSummary == nil,
               pendingNavigationRequest == nil, !createsSeparateProjectChat,
               activeProjectId == projectId, activeTaskId == nil, selectedAgent?.id == agent.id {
                selectProjectLongChat(main, contextTitle: activeContextTitle)
            }
        }
        guard !Task.isCancelled else { return }
        if !loadsCachedSessionsOnly, workspaceContext != nil, selectedSessionId == nil,
           let previous = sessionCatalog.filter(isSessionVisibleInContext).max(by: { $0.updatedAt < $1.updatedAt }) {
            openSession(previous)
        } else {
            restorePendingOrLastSession(for: agent)
        }
        if let pendingNavigationRequest {
            applyNavigationRequest(pendingNavigationRequest)
        }
    }

    private func restoreLastProjectContextIfAvailable() {
        guard workspaceContext == nil,
              activeProjectId == nil,
              activeTaskId == nil,
              selectedSessionId == nil,
              pendingNavigationRequest == nil,
              let projectId = settings.lastProjectId,
              let project = projects.first(where: { $0.id == projectId }) else {
            return
        }

        activeProjectId = project.id
        activeContextTitle = "Project: \(project.name)"
    }

    private func restorePendingOrLastSession(for agent: APIAgentRecord) {
        if pendingSessionSummary != nil { return }

        if selectedSessionId == nil,
           restoresLastSession,
           activeProjectId == nil || activeTaskId != nil,
           let lastSessionId = settings.lastSessionId,
           sessions.contains(where: { $0.id == lastSessionId }) {
            selectSession(lastSessionId)
            return
        }

        guard selectedSessionId == nil else { return }
        if transcript.isEmpty {
            syncComposerDraft(
                toSessionId: nil,
                projectId: activeProjectId,
                taskId: activeTaskId,
                agentId: agent.id
            )
        }
    }

    private var activeSessionProjectFilter: String? {
        activeTaskId == nil ? activeProjectId : nil
    }

    private func isSessionVisibleInContext(_ session: ChatSessionSummary) -> Bool {
        guard session.kind != "heartbeat" else { return false }
        guard let workspaceContext else { return true }
        return session.linkedWorkspaceIds.contains(workspaceContext.id) && !session.isWorker
    }
}
