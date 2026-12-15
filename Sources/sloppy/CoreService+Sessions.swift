import Foundation
import AgentRuntime
import Protocols
import SloppyMessageContent

// MARK: - Agent Sessions

extension CoreService {
    func scanSessionCatalog(agentID: String, includeHeartbeat: Bool = false) async throws -> [AgentSessionSummary] {
        let root = agentsRootURL
        let scan: Task<[AgentSessionSummary], Error>
        if let existing = sessionCatalogScans[root]?[agentID] {
            scan = existing
        } else {
            let store = sessionStore
            scan = Task {
                defer {
                    sessionCatalogScans[root]?[agentID] = nil
                    if sessionCatalogScans[root]?.isEmpty == true {
                        sessionCatalogScans[root] = nil
                    }
                }
                let enqueued = ContinuousClock.now
                let scanResult: (sessions: [AgentSessionSummary], queued: Duration, scan: Duration) =
                    try await withCheckedThrowingContinuation { continuation in
                        sessionCatalogQueue.async {
                            let started = ContinuousClock.now
                            continuation.resume(with: Result {
                                let sessions = try store.listSessions(
                                    agentID: agentID, includeHeartbeat: true, expectedRootURL: root
                                )
                                return (sessions, enqueued.duration(to: started), started.duration(to: .now))
                            })
                        }
                    }
                let elapsed = scanResult.queued + scanResult.scan
                if elapsed >= .seconds(1) {
                    logger.info("session-catalog.scan.completed", metadata: [
                        "elapsed": .stringConvertible(elapsed),
                        "queue_wait": .stringConvertible(scanResult.queued),
                        "scan_time": .stringConvertible(scanResult.scan),
                        "session_count": .stringConvertible(scanResult.sessions.count),
                    ])
                }
                return scanResult.sessions
            }
            sessionCatalogScans[root, default: [:]][agentID] = scan
        }
        let sessions = try await scan.value
        try Task.checkCancellation()
        guard agentsRootURL == root else { throw CancellationError() }
        return includeHeartbeat ? sessions : sessions.filter { $0.kind != .heartbeat }
    }

    public func listAgentSessions(
        agentID: String,
        projectID: String? = nil,
        limit: Int? = nil,
        offset: Int = 0
    ) async throws -> [AgentSessionSummary] {
        guard let normalizedAgentID = normalizedAgentID(agentID) else {
            throw AgentSessionError.invalidAgentID
        }

        _ = try getAgent(id: normalizedAgentID)

        do {
            _ = await deleteExpiredAgentSessionsIfNeeded()
            var sessions = try await scanSessionCatalog(agentID: normalizedAgentID)
            let longChatIDs = Set(sessions.filter { $0.kind == .longChat }.map(\.id))
            sessions.removeAll { $0.parentSessionId.map(longChatIDs.contains) == true }
            if let filter = projectID?.trimmingCharacters(in: .whitespacesAndNewlines), !filter.isEmpty {
                sessions = sessions.filter { ($0.projectId ?? "").caseInsensitiveCompare(filter) == .orderedSame }
            }
            return Self.paginatedAgentSessions(sessions, limit: limit, offset: offset).map(classifyingLegacyWorker)
        } catch {
            throw mapSessionStoreError(error)
        }
    }

    public func listAllAgentSessions(
        includeWorkers: Bool = false, query: String? = nil, projectID: String? = nil,
        agentID: String? = nil, limit: Int? = nil, offset: Int = 0
    ) async throws -> [AgentSessionSummary] {
        _ = await deleteExpiredAgentSessionsIfNeeded()
        let agents = try SessionToolQuery.nonempty(agentID).map { [try agentCatalogStore.getAgent(id: $0)] }
            ?? agentCatalogStore.listAgents()
        let root = agentsRootURL
        var sessions: [AgentSessionSummary] = []
        for agent in agents {
            guard agentsRootURL == root else { throw CancellationError() }
            sessions += try await scanSessionCatalog(agentID: agent.id)
        }
        return SessionToolQuery.page(
            sessions, projectID: projectID, query: query, limit: limit, offset: offset, includeWorkers: includeWorkers
        ).map(classifyingLegacyWorker)
    }

    /// Creates a session for a given agent.
    public func createAgentSession(agentID: String, request: AgentSessionCreateRequest, userID: String? = nil) async throws -> AgentSessionSummary {
        await waitForStartup()
        await deleteExpiredSessionsIfNeeded()
        guard let normalizedAgentID = normalizedAgentID(agentID) else {
            throw AgentSessionError.invalidAgentID
        }

        _ = try getAgent(id: normalizedAgentID)

        guard request.kind != .longChat, request.kind != .longChatWorker else { throw AgentSessionError.invalidPayload }
        guard request.kind != .worker || userID == nil else { throw AgentSessionError.invalidPayload }
        if let parentID = request.parentSessionId,
           (try? getAgentSession(agentID: normalizedAgentID, sessionID: parentID).summary.kind) == .longChat {
            throw AgentSessionError.invalidPayload
        }
        if let userID, request.kind == .chat, let projectID = request.projectId,
           request.forkFromSessionId == nil,
           request.parentSessionId == nil, request.taskId == nil, request.workspaceId == nil,
           request.separateChat != true,
           try agentCatalogStore.getAgentRuntimeConfig(agentID: normalizedAgentID).type == .native {
            return try await openLongChat(agentID: normalizedAgentID, userID: userID, projectID: projectID)
        }
        let checkpointSessionID = request.checkpointSessionId
            .flatMap { normalizedSessionID($0.trimmingCharacters(in: .whitespacesAndNewlines)) }

        var request = request
        let forkedEvents = try forkedSessionEvents(agentID: normalizedAgentID, request: &request)

        do {
            let session = try await sessionOrchestrator.createSession(agentID: normalizedAgentID, request: request)
            do {
                try initializeSessionApprovalPolicy(session)
            } catch {
                try? sessionStore.deleteSession(agentID: normalizedAgentID, sessionID: session.id)
                throw error
            }
            if !forkedEvents.isEmpty {
                let copies = forkedEvents.map { event -> AgentSessionEvent in
                    var copy = event
                    copy.id = UUID().uuidString
                    copy.sessionId = session.id
                    return copy
                }
                _ = try sessionStore.appendEvents(agentID: normalizedAgentID, sessionID: session.id, events: copies)
                try await sessionOrchestrator.prepareSessionContext(agentID: normalizedAgentID, sessionID: session.id)
            }
            if request.separateChat == true || (userID == nil && request.projectId != nil) {
                do {
                    try longChats().transaction { state in
                        state.separateSessionIds = (state.separateSessionIds ?? []) + [session.id]
                    }
                } catch {
                    try? sessionStore.deleteSession(agentID: normalizedAgentID, sessionID: session.id)
                    throw error
                }
            }
            if let parentSessionID = session.parentSessionId {
                try await toolExecution.desktopComputerBridge.inheritAssignment(
                    parentSessionID: parentSessionID, agentID: normalizedAgentID, sessionID: session.id
                )
            }
            if let checkpointSessionID {
                scheduleAgentMemoryCheckpoint(
                    agentID: normalizedAgentID,
                    sessionID: checkpointSessionID,
                    reason: "new_session_command"
                )
            }
            if !currentConfig.onboarding.completed,
               request.title?.localizedCaseInsensitiveContains("onboarding") == true {
                logger.info(
                    "onboarding.session.created",
                    metadata: [
                        "agent_id": .string(normalizedAgentID),
                        "session_id": .string(session.id),
                        "title": .string(request.title ?? "")
                    ]
                )
            }
            return session
        } catch {
            throw mapSessionOrchestratorError(error)
        }
    }

    /// Resolves the conversation history a forked session starts with and detaches the request from its source.
    ///
    /// Forks carry their own copy of the history, so the parent link is dropped to keep the model from also
    /// recovering the source session's later turns.
    private func forkedSessionEvents(agentID: String, request: inout AgentSessionCreateRequest) throws -> [AgentSessionEvent] {
        guard let rawSourceID = request.forkFromSessionId else { return [] }
        let beforeMessageID = request.forkBeforeMessageId
        let throughMessageID = request.forkThroughMessageId
        guard beforeMessageID == nil || throughMessageID == nil else { throw AgentSessionError.invalidPayload }
        request.forkFromSessionId = nil
        request.forkBeforeMessageId = nil
        request.forkThroughMessageId = nil
        request.parentSessionId = nil
        guard let sourceID = normalizedSessionID(rawSourceID.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw AgentSessionError.invalidSessionID
        }
        let source: AgentSessionDetail
        do {
            source = try sessionStore.loadSession(agentID: agentID, sessionID: sourceID)
        } catch {
            throw mapSessionStoreError(error)
        }
        var events = source.events
        if let beforeMessageID {
            guard let cut = events.firstIndex(where: { $0.message?.id == beforeMessageID }) else {
                throw AgentSessionError.invalidPayload
            }
            events = Array(events[..<cut])
        }
        if let throughMessageID {
            guard let cut = events.firstIndex(where: { $0.message?.id == throughMessageID }) else {
                throw AgentSessionError.invalidPayload
            }
            events = Array(events[...cut])
        }
        let history: Set<AgentSessionEventType> = [.message, .toolCall, .toolResult]
        return events.filter { history.contains($0.type) }
    }

    public func renameAgentSession(agentID: String, sessionID: String, title: String) throws -> AgentSessionSummary {
        guard let agentID = normalizedAgentID(agentID) else { throw AgentSessionError.invalidAgentID }
        guard let sessionID = normalizedSessionID(sessionID) else { throw AgentSessionError.invalidSessionID }
        do {
            _ = try getAgent(id: agentID)
            return try sessionStore.renameSession(agentID: agentID, sessionID: sessionID, title: title)
        } catch AgentStorageError.notFound {
            throw AgentSessionError.agentNotFound
        } catch {
            throw mapSessionStoreError(error)
        }
    }

    /// Loads one session with its full event history.
    public func getAgentSession(
        agentID: String, sessionID: String, eventLimit: Int? = nil, before: String? = nil
    ) throws -> AgentSessionDetail {
        guard let normalizedAgentID = normalizedAgentID(agentID) else {
            throw AgentSessionError.invalidAgentID
        }

        guard let normalizedSessionID = normalizedSessionID(sessionID) else {
            throw AgentSessionError.invalidSessionID
        }

        _ = try getAgent(id: normalizedAgentID)

        do {
            if let eventLimit {
                var detail = try sessionStore.loadSessionPage(
                    agentID: normalizedAgentID, sessionID: normalizedSessionID, limit: eventLimit, before: before
                )
                detail.summary = classifyingLegacyWorker(detail.summary)
                return detail
            }
            guard before == nil else { throw AgentSessionError.invalidPayload }
            var detail = try sessionStore.loadSession(agentID: normalizedAgentID, sessionID: normalizedSessionID)
            detail.summary = classifyingLegacyWorker(detail.summary)
            return detail
        } catch {
            throw mapSessionStoreError(error)
        }
    }

    public func getAgentSessionStatus(agentID: String, sessionID: String) throws -> AgentSessionStatus {
        guard let agentID = normalizedAgentID(agentID) else { throw AgentSessionError.invalidAgentID }
        guard let sessionID = normalizedSessionID(sessionID) else { throw AgentSessionError.invalidPayload }
        _ = try getAgent(id: agentID)

        do {
            return try sessionStore.loadSessionStatus(agentID: agentID, sessionID: sessionID)
        } catch {
            throw mapSessionStoreError(error)
        }
    }

    private func classifyingLegacyWorker(_ summary: AgentSessionSummary) -> AgentSessionSummary {
        guard summary.kind == .chat else { return summary }
        guard legacyWorkflowWorkerSessionIDs.contains(summary.id)
                || sessionMessageStorage?.scopes[summary.id] != nil
                || isLegacyDelegatedChild(summary) else {
            return summary
        }
        var worker = summary
        worker.kind = .worker
        return worker
    }

    private func isLegacyDelegatedChild(_ summary: AgentSessionSummary) -> Bool {
        guard let parentID = summary.parentSessionId else { return false }
        if longChatStorage?.state.workerContexts?[summary.id] != nil || longChatParent(of: summary.id) != nil {
            return true
        }
        guard let parent = try? sessionStore.loadSession(agentID: summary.agentId, sessionID: parentID) else { return false }
        return parent.events.contains { event in
            guard event.importOrigin == nil, let result = event.toolResult,
                  result.tool == "sessions.spawn", result.ok else { return false }
            return result.data?.asObject?["id"]?.asString == summary.id
        }
    }

    /// Only attachment IDs present in this session can be retrieved. Never accepts a client path.
    public func getAgentSessionAttachment(agentID: String, sessionID: String, attachmentID: String) throws -> (data: Data, mediaType: String) {
        let detail = try getAgentSession(agentID: agentID, sessionID: sessionID)
        guard let attachment = detail.events.compactMap(\.message).flatMap(\.segments)
            .compactMap(\.attachment).first(where: { $0.id == attachmentID }),
              let url = try sessionStore.resolveAttachmentFileURL(agentID: agentID, attachment: attachment) else {
            throw AgentSessionError.sessionNotFound
        }
        // Resolve symlinks and require the stored asset to remain within its agent's sessions.
        let root = try agentCatalogStore.directoryURL(agentID: agentID)
            .appendingPathComponent("sessions").resolvingSymlinksInPath().standardizedFileURL.path + "/"
        let target = url.resolvingSymlinksInPath().standardizedFileURL
        guard target.path.hasPrefix(root),
              let size = try target.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= 25 * 1_024 * 1_024 else { throw AgentSessionError.sessionNotFound }
        let data = try Data(contentsOf: target)
        guard data.count <= 25 * 1_024 * 1_024 else { throw AgentSessionError.sessionNotFound }
        return (data, attachment.mimeType)
    }

    public func getAgentSessionFilePath(agentID: String, sessionID: String) throws -> String {
        guard let normalizedAgentID = normalizedAgentID(agentID) else {
            throw AgentSessionError.invalidAgentID
        }

        guard let normalizedSessionID = normalizedSessionID(sessionID) else {
            throw AgentSessionError.invalidSessionID
        }

        _ = try getAgent(id: normalizedAgentID)

        do {
            return try sessionStore.sessionFilePath(agentID: normalizedAgentID, sessionID: normalizedSessionID)
        } catch {
            throw mapSessionStoreError(error)
        }
    }

    public func prepareAgentSessionContext(agentID: String, sessionID: String) async throws -> AgentSessionSummary {
        await waitForStartup()
        guard let normalizedAgentID = normalizedAgentID(agentID) else {
            throw AgentSessionError.invalidAgentID
        }

        guard let normalizedSessionID = normalizedSessionID(sessionID) else {
            throw AgentSessionError.invalidSessionID
        }

        _ = try getAgent(id: normalizedAgentID)
        let detail = try getAgentSession(agentID: normalizedAgentID, sessionID: normalizedSessionID)

        do {
            try await sessionOrchestrator.prepareSessionContext(
                agentID: normalizedAgentID,
                sessionID: normalizedSessionID
            )
            return detail.summary
        } catch {
            throw mapSessionOrchestratorError(error)
        }
    }

    public func hasLiveAgentRuntimeSession(agentID: String, sessionID: String) async throws -> Bool {
        await waitForStartup()
        guard let normalizedAgentID = normalizedAgentID(agentID) else {
            throw AgentSessionError.invalidAgentID
        }

        guard let normalizedSessionID = normalizedSessionID(sessionID) else {
            throw AgentSessionError.invalidSessionID
        }

        _ = try getAgent(id: normalizedAgentID)
        _ = try getAgentSession(agentID: normalizedAgentID, sessionID: normalizedSessionID)

        return await sessionOrchestrator.hasLiveRuntimeSession(
            agentID: normalizedAgentID,
            sessionID: normalizedSessionID
        )
    }

    /// Adds a directory as a session-scoped tool root. The first added directory also becomes
    /// the default current directory for sessions that do not already have one.
    public func addAgentSessionDirectory(
        agentID: String,
        sessionID: String,
        request: AgentSessionDirectoryRequest
    ) async throws -> AgentSessionDirectoryResponse {
        await waitForStartup()
        guard let normalizedAgentID = normalizedAgentID(agentID) else {
            throw AgentSessionError.invalidAgentID
        }
        guard let normalizedSessionID = normalizedSessionID(sessionID) else {
            throw AgentSessionError.invalidSessionID
        }

        _ = try getAgent(id: normalizedAgentID)
        let detail: AgentSessionDetail
        do {
            detail = try sessionStore.loadSession(agentID: normalizedAgentID, sessionID: normalizedSessionID)
        } catch {
            throw mapSessionStoreError(error)
        }

        let existingContext = await toolContextForSession(
            sessionID: normalizedSessionID,
            sessionTitle: detail.summary.title,
            projectID: detail.summary.projectId,
            taskID: detail.summary.taskId
        )
        let resolvedPath = try resolvedSessionDirectoryPath(
            request.path,
            baseDirectory: existingContext.workingDirectory
        )
        let workingDirectory = existingContext.workingDirectory ?? resolvedPath
        let roots = appendingUniqueRoot(resolvedPath, to: existingContext.extraRoots)
        sessionAddedRoots[normalizedSessionID] = appendingUniqueRoot(
            resolvedPath,
            to: sessionAddedRoots[normalizedSessionID] ?? []
        )

        sessionExtraRoots[normalizedSessionID] = roots
        sessionWorkingDirectories[normalizedSessionID] = workingDirectory

        return AgentSessionDirectoryResponse(
            path: resolvedPath,
            workingDirectory: workingDirectory,
            directories: roots
        )
    }

    public func canStreamAgentSessionEvents(agentID: String, sessionID: String) -> Bool {
        do {
            let identifiers = try validatedStreamIdentifiers(agentID: agentID, sessionID: sessionID)
            _ = try getAgentSession(agentID: identifiers.agentID, sessionID: identifiers.sessionID, eventLimit: 1)
            return true
        } catch {
            return false
        }
    }

    /// Streams incremental session updates over a long-lived connection.
    public func streamAgentSessionEvents(agentID: String, sessionID: String) throws -> AsyncStream<AgentSessionStreamUpdate> {
        let identifiers = try validatedStreamIdentifiers(agentID: agentID, sessionID: sessionID)
        let detail = try getAgentSession(agentID: identifiers.agentID, sessionID: identifiers.sessionID, eventLimit: 1)
        let streamKey = sessionStreamKey(agentID: identifiers.agentID, sessionID: identifiers.sessionID)

        return AsyncStream(bufferingPolicy: .bufferingNewest(128)) { continuation in
            let listenerID = UUID()
            let readyCursor = max(1_000_000, currentLiveSessionStreamCursor(for: streamKey))
            setLiveSessionStreamCursor(readyCursor, for: streamKey)
            registerLiveSessionStreamContinuation(
                key: streamKey,
                listenerID: listenerID,
                continuation: continuation
            )

            continuation.yield(
                AgentSessionStreamUpdate(
                    kind: .sessionReady,
                    cursor: readyCursor,
                    summary: detail.summary
                )
            )

            let heartbeatTask = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 12_000_000_000)
                    if Task.isCancelled {
                        break
                    }
                    guard isLiveSessionStreamContinuationRegistered(key: streamKey, listenerID: listenerID) else {
                        break
                    }

                    yieldLiveSessionUpdate(
                        AgentSessionStreamUpdate(
                            kind: .heartbeat,
                            cursor: currentLiveSessionStreamCursor(for: streamKey),
                            summary: detail.summary
                        ),
                        to: continuation
                    )
                }
            }

            continuation.onTermination = { _ in
                heartbeatTask.cancel()
                Task {
                    await self.unregisterLiveSessionStreamContinuation(key: streamKey, listenerID: listenerID)
                }
            }
        }
    }

    func publishLiveSessionDelta(agentID: String, sessionID: String, chunk: String) {
        let normalized = chunk.replacingOccurrences(of: "\r\n", with: "\n")
        guard !normalized.isEmpty else {
            return
        }

        publishLiveSessionUpdate(
            agentID: agentID,
            sessionID: sessionID,
            update: AgentSessionStreamUpdate(
            kind: .sessionDelta,
            cursor: 0,
            message: normalized
            )
        )
    }

    func publishLiveSessionEvents(
        agentID: String,
        sessionID: String,
        summary: AgentSessionSummary,
        events: [AgentSessionEvent]
    ) {
        let summary = classifyingLegacyWorker(summary)
        for event in events {
            publishLiveSessionUpdate(
                agentID: agentID,
                sessionID: sessionID,
                update: AgentSessionStreamUpdate(
                    kind: .sessionEvent,
                    cursor: 0,
                    summary: summary,
                    event: event
                )
            )
        }
    }

    func publishLiveSessionClosed(agentID: String, sessionID: String, message: String) {
        publishLiveSessionUpdate(
            agentID: agentID,
            sessionID: sessionID,
            update: AgentSessionStreamUpdate(
                kind: .sessionClosed,
                cursor: 0,
                message: message
            )
        )
    }

    func publishLiveSessionUpdate(
        agentID: String,
        sessionID: String,
        update: AgentSessionStreamUpdate
    ) {
        let key = sessionStreamKey(agentID: agentID, sessionID: sessionID)
        guard let listeners = liveSessionStreamContinuations[key], !listeners.isEmpty else {
            return
        }

        var published = update
        published.cursor = nextLiveSessionStreamCursor(for: key)
        for continuation in listeners.values {
            yieldLiveSessionUpdate(published, to: continuation)
        }
    }

    /// End a lagging connection so consumers resync from persisted history.
    func yieldLiveSessionUpdate(
        _ update: AgentSessionStreamUpdate,
        to continuation: AsyncStream<AgentSessionStreamUpdate>.Continuation
    ) {
        if case .dropped = continuation.yield(update) {
            logger.warning("Session stream overflow; closing connection for history resync")
            continuation.finish()
        }
    }

    func registerLiveSessionStreamContinuation(
        key: String,
        listenerID: UUID,
        continuation: AsyncStream<AgentSessionStreamUpdate>.Continuation
    ) {
        var listeners = liveSessionStreamContinuations[key] ?? [:]
        listeners[listenerID] = continuation
        liveSessionStreamContinuations[key] = listeners
    }

    func unregisterLiveSessionStreamContinuation(key: String, listenerID: UUID) {
        guard var listeners = liveSessionStreamContinuations[key] else {
            return
        }

        listeners.removeValue(forKey: listenerID)
        if listeners.isEmpty {
            liveSessionStreamContinuations.removeValue(forKey: key)
            liveSessionStreamCursor.removeValue(forKey: key)
        } else {
            liveSessionStreamContinuations[key] = listeners
        }
    }

    func isLiveSessionStreamContinuationRegistered(key: String, listenerID: UUID) -> Bool {
        liveSessionStreamContinuations[key]?[listenerID] != nil
    }

    func currentLiveSessionStreamCursor(for key: String) -> Int {
        liveSessionStreamCursor[key] ?? 0
    }

    func setLiveSessionStreamCursor(_ value: Int, for key: String) {
        liveSessionStreamCursor[key] = value
    }

    func nextLiveSessionStreamCursor(for key: String) -> Int {
        let baseline = max(1_000_000, liveSessionStreamCursor[key] ?? 1_000_000)
        let next = baseline + 1
        liveSessionStreamCursor[key] = next
        return next
    }

    func sessionStreamKey(agentID: String, sessionID: String) -> String {
        "\(agentID)::\(sessionID)"
    }

    func validatedStreamIdentifiers(
        agentID: String,
        sessionID: String
    ) throws -> (agentID: String, sessionID: String) {
        guard let normalizedAgentID = normalizedAgentID(agentID) else {
            throw AgentSessionError.invalidAgentID
        }

        guard let normalizedSessionID = normalizedSessionID(sessionID) else {
            throw AgentSessionError.invalidSessionID
        }

        _ = try getAgent(id: normalizedAgentID)
        return (normalizedAgentID, normalizedSessionID)
    }

    /// Deletes one session and its attachment directory.
    public func deleteAgentSession(agentID: String, sessionID: String) async throws {
        if (try? getAgentSession(agentID: agentID, sessionID: sessionID).summary.kind) == .longChat {
            throw AgentSessionError.invalidPayload
        }

        guard let normalizedAgentID = normalizedAgentID(agentID) else {
            throw AgentSessionError.invalidAgentID
        }

        guard let normalizedSessionID = normalizedSessionID(sessionID) else {
            throw AgentSessionError.invalidSessionID
        }

        _ = try getAgent(id: normalizedAgentID)

        do {
            try await launches.deleteSession(agentID: normalizedAgentID, sessionID: normalizedSessionID)
            try sessionStore.deleteSession(agentID: normalizedAgentID, sessionID: normalizedSessionID)
            cancelSessionWatches(sessionID: normalizedSessionID)
            publishLiveSessionClosed(
                agentID: normalizedAgentID,
                sessionID: normalizedSessionID,
                message: "Session was deleted."
            )
            await acpSessionManager.removeSession(agentID: normalizedAgentID, sloppySessionID: normalizedSessionID)
            await toolExecution.cleanupSessionProcesses(normalizedSessionID)
            await toolLoopGuard.cleanup(sessionID: normalizedSessionID)
            sessionExtraRoots.removeValue(forKey: normalizedSessionID)
            sessionWorkingDirectories.removeValue(forKey: normalizedSessionID)
            sessionAddedRoots.removeValue(forKey: normalizedSessionID)
            sessionSubagentToolAllowList.removeValue(forKey: normalizedSessionID)
            sessionToolApprovalBypass.remove(normalizedSessionID)
            sessionToolApprovalRequired.remove(normalizedSessionID)
        } catch {
            throw mapSessionStoreError(error)
        }
    }

    /// Appends user message, run-status events and assistant reply into session JSONL.
    public func postAgentSessionMessage(
        agentID: String,
        sessionID: String,
        request: AgentSessionPostMessageRequest,
        longChatWorkerDelivery: Bool = false,
        userMessageAlreadyPersisted: Bool = false,
        peerOrigin: AgentSessionPeerOrigin? = nil,
        inboxDelivery: Bool = false,
        peerConversation: Bool = false,
        systemDelivery: Bool = false,
        allowOperatorVerification: Bool = false,
        authenticatedPlannerOwner: String? = nil,
        workerStart: RuntimeSystem.WorkerStart? = nil
    ) async throws -> AgentSessionMessageResponse {
        var effectiveRequest = AgentSessionOrchestrator.requestByApplyingOneShotModeCommand(request)
        if peerConversation { effectiveRequest.mode = .ask }
        let acknowledgesPersistence = !inboxDelivery && effectiveRequest.acknowledgeAfterPersistence == true
            && !effectiveRequest.spawnSubSession
        if !acknowledgesPersistence { await waitForStartup() }
        guard let normalizedAgentID = normalizedAgentID(agentID) else {
            throw AgentSessionError.invalidAgentID
        }

        guard let normalizedSessionID = normalizedSessionID(sessionID) else {
            throw AgentSessionError.invalidSessionID
        }

        _ = try getAgent(id: normalizedAgentID)
        let workerSummary = try getAgentSession(agentID: normalizedAgentID, sessionID: normalizedSessionID, eventLimit: 1).summary
        guard !workerSummary.isWorker || systemDelivery || longChatWorkerDelivery || inboxDelivery || peerOrigin != nil else {
            throw AgentSessionError.workerSessionReadOnly
        }
        var goalTurnID: String?
        if !longChatWorkerDelivery, !inboxDelivery, !peerConversation, peerOrigin == nil,
           !systemDelivery, !workerSummary.isWorker, workerSummary.parentSessionId == nil {
            let content = MessageReferences.extract(from: effectiveRequest.content)?.content ?? effectiveRequest.content
            if Self.isSessionVerificationCommand(content) {
                guard allowOperatorVerification else { throw AgentSessionError.invalidPayload }
                return try await runSessionVerificationCommand(agentID: normalizedAgentID,
                    sessionID: normalizedSessionID, request: effectiveRequest)
            }
            let command = try await handleSessionGoalCommand(
                agentID: normalizedAgentID, sessionID: normalizedSessionID, request: effectiveRequest)
            if let response = command.response { return response }
            goalTurnID = command.goalID
        }
        if workerSummary.kind == .longChat {
            return try enqueueLongChatMessage(agentID: normalizedAgentID, sessionID: normalizedSessionID,
                request: effectiveRequest, goalID: goalTurnID,
                allowsMachineBuild: allowOperatorVerification && !systemDelivery && peerOrigin == nil && !inboxDelivery,
                authenticatedPlannerOwner: !systemDelivery && peerOrigin == nil && !inboxDelivery ? authenticatedPlannerOwner : nil)
        }
        let hasLongChatParent = workerSummary.parentSessionId.map {
            (try? getAgentSession(agentID: normalizedAgentID, sessionID: $0).summary.kind) == .longChat
        } ?? false
        if !peerConversation, (workerSummary.kind == .longChatWorker || hasLongChatParent), longChatParent(of: normalizedSessionID) == nil {
            throw AgentSessionError.invalidPayload
        }
        if !peerConversation, let (conversation, task) = longChatParent(of: normalizedSessionID) {
            guard task.attempts.last?.sessionId == normalizedSessionID else { throw AgentSessionError.invalidPayload }
            effectiveRequest = try longChatWorkerRequest(conversation: conversation, task: task, request: effectiveRequest)
            if !longChatWorkerDelivery {
                guard effectiveRequest.userId == conversation.userId else { throw AgentSessionError.invalidPayload }
                return try enqueueLongChatWorkerMessage(conversation: conversation, task: task, request: effectiveRequest)
            }
            try await restoreLongChatWorkerScope(agentID: normalizedAgentID, childID: normalizedSessionID)
        }
        if peerConversation && peerOrigin == nil { throw AgentSessionError.invalidPayload }
        if !inboxDelivery {
            let hasActiveRun = activeSessionMessageRuns.contains(normalizedSessionID)
            let hasQueuedMessage = !longChatWorkerDelivery && sessionMessageStorage?.entries.contains {
                $0.sessionId == normalizedSessionID && $0.state == .queued
            } == true
            if hasActiveRun || hasQueuedMessage || acknowledgesPersistence {
                return try enqueueSessionInboxMessage(agentID: normalizedAgentID, sessionID: normalizedSessionID,
                                                     request: effectiveRequest, origin: peerOrigin,
                                                     steersActiveTurn: !systemDelivery && !longChatWorkerDelivery && peerOrigin == nil
                                                        && (hasActiveRun || (!acknowledgesPersistence && hasQueuedMessage)))
            }
            activeSessionMessageRuns.insert(normalizedSessionID)
        }
        activePeerSessionOrigins[normalizedSessionID] = peerOrigin
        defer {
            activePeerSessionOrigins.removeValue(forKey: normalizedSessionID)
            if peerConversation { peerConversationSessions.remove(normalizedSessionID) }
            if !inboxDelivery {
                activeSessionMessageRuns.remove(normalizedSessionID)
                scheduleSessionInbox(agentID: normalizedAgentID, sessionID: normalizedSessionID)
                Task { [weak self] in await self?.dispatchLongChatWorkers() }
            }
        }
        if effectiveRequest.userId == "onboarding" {
            logger.info(
                "onboarding.message.posted",
                metadata: [
                    "agent_id": .string(normalizedAgentID),
                    "session_id": .string(normalizedSessionID),
                    "content_chars": .stringConvertible(effectiveRequest.content.count)
                ]
            )
        }

        if effectiveRequest.mode == .debug {
            do {
                let detail = try sessionStore.loadSession(agentID: normalizedAgentID, sessionID: normalizedSessionID)
                await ensureDebugDirectoryForSessionIfNeeded(
                    chatMode: effectiveRequest.mode,
                    sessionID: normalizedSessionID,
                    sessionTitle: detail.summary.title,
                    projectID: detail.summary.projectId
                )
            } catch {
                throw mapSessionStoreError(error)
            }
        }

        let bypassToolUsageLimits = Self.shouldBypassToolUsageLimits(userID: effectiveRequest.userId)
        if bypassToolUsageLimits {
            sessionToolUsageLimitBypass.insert(normalizedSessionID)
        }
        defer {
            if bypassToolUsageLimits {
                sessionToolUsageLimitBypass.remove(normalizedSessionID)
            }
        }

        do {
            if !["system_task_worker", "memory_checkpoint", "onboarding", "goal", "goal_loop"].contains(effectiveRequest.userId.lowercased()) {
                await toolLoopGuard.beginTurn(sessionID: normalizedSessionID)
            }
            if let execution = projectExecutionSessions[normalizedSessionID] {
                if execution.requiresAutomaticPickup,
                   await store.project(id: execution.projectID)?.automaticTaskPickupEnabled != true {
                    throw CancellationError()
                }
                guard execution.generation == projectStopGenerations[execution.projectID, default: 0] else {
                    throw CancellationError()
                }
            }
            let executingGoal = try? await getAgentSessionGoal(agentID: normalizedAgentID, sessionID: normalizedSessionID)
            let response = try await sessionOrchestrator.postMessage(
                agentID: normalizedAgentID,
                sessionID: normalizedSessionID,
                request: effectiveRequest,
                userMessageAlreadyPersisted: userMessageAlreadyPersisted,
                additionalContext: SessionCommunicationPolicy.instructions
                    + (peerConversation ? "" : (await sessionGoalContext(agentID: normalizedAgentID, sessionID: normalizedSessionID))) + (peerConversation
                    ? "\n[Communication turn] The delegated task is closed. Discuss evidence only; do not change resources or call agent_delegate.finish."
                    : ""),
                peerOrigin: peerOrigin,
                workerStart: workerStart,
                shouldSteer: { [weak self] in
                    guard !systemDelivery, !peerConversation, peerOrigin == nil else { return false }
                    return await self?.hasQueuedSteeringMessage(agentID: normalizedAgentID, sessionID: normalizedSessionID) == true
                }
            )
            if !peerConversation { await reconcileLongChatWorker(agentID: normalizedAgentID, childID: normalizedSessionID) }
            let uid = effectiveRequest.userId.lowercased()
            let skipUserTurnCount = uid == "system_task_worker" || uid == "memory_checkpoint" || uid == "onboarding" || uid == "goal" || uid == "goal_loop"
            if !skipUserTurnCount && peerOrigin == nil {
                do {
                    let count = try sessionStore.incrementUserTurnCount(
                        agentID: normalizedAgentID,
                        sessionID: normalizedSessionID
                    )
                    if count >= CoreService.agentMemoryCheckpointUserTurnThreshold {
                        scheduleAgentMemoryCheckpoint(
                            agentID: normalizedAgentID,
                            sessionID: normalizedSessionID,
                            reason: "user_turn_threshold"
                        )
                    }
                } catch {
                    logger.warning(
                        "memory.checkpoint.user_turn_count_failed",
                        metadata: ["error": .string(error.localizedDescription)]
                    )
                }
            }
            if peerOrigin == nil, !response.yieldedToSteering {
                maybeScheduleSelfImprovementProposalReviewAfterTurn(
                    agentID: normalizedAgentID,
                    sessionID: normalizedSessionID,
                    response: response,
                    userID: effectiveRequest.userId
                )
                if let executingGoal {
                    await scheduleGoalContinuationIfNeeded(
                        agentID: normalizedAgentID, sessionID: normalizedSessionID, request: effectiveRequest,
                        response: response, expectedGoalID: executingGoal.id)
                }
            }
            if !response.yieldedToSteering {
                await reconcileWorkflowAgentSession(agentID: normalizedAgentID, sessionID: normalizedSessionID, response: response)
            }
            return response
        } catch {
            throw mapSessionOrchestratorError(error)
        }
    }

    public func startAgentSessionGoal(
        agentID: String,
        sessionID: String,
        request: AgentSessionGoalStartRequest
    ) async throws -> AgentSessionGoalRecord {
        await waitForStartup()
        guard let normalizedAgentID = normalizedAgentID(agentID) else {
            throw AgentSessionError.invalidAgentID
        }
        guard let normalizedSessionID = normalizedSessionID(sessionID) else {
            throw AgentSessionError.invalidSessionID
        }
        _ = try getAgent(id: normalizedAgentID)
        guard try !getAgentSession(agentID: normalizedAgentID, sessionID: normalizedSessionID, eventLimit: 1).summary.isWorker else {
            throw AgentSessionError.workerSessionReadOnly
        }

        let objective = request.objective.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !objective.isEmpty else {
            throw AgentSessionError.invalidPayload
        }

        let owner = (try? getLongChat(agentID: normalizedAgentID, sessionID: normalizedSessionID))?.userId
        let requestedUserID = request.userId.trimmingCharacters(in: .whitespacesAndNewlines)
        if let owner, !requestedUserID.isEmpty, requestedUserID != "goal", requestedUserID != owner {
            throw AgentSessionError.invalidPayload
        }
        let goal = await sessionGoalController.start(
            agentID: normalizedAgentID,
            sessionID: normalizedSessionID,
            objective: objective,
            maxAttempts: request.maxAttempts ?? 8
        )
        try persistSessionGoal(goal, sessionID: normalizedSessionID)
        let message = AgentSessionPostMessageRequest(
            userId: owner ?? (requestedUserID.isEmpty ? "goal" : requestedUserID),
            content: SloppyTUIGoalPromptFormatter.initialPrompt(objective: objective),
            reasoningEffort: request.reasoningEffort, mode: request.mode)
        if owner != nil {
            _ = try enqueueLongChatMessage(agentID: normalizedAgentID, sessionID: normalizedSessionID, request: message, goalID: goal.id)
        } else {
            _ = try await postAgentSessionMessage(agentID: normalizedAgentID, sessionID: normalizedSessionID, request: message)
        }
        return (await sessionGoalController.goal(agentID: normalizedAgentID, sessionID: normalizedSessionID)) ?? goal
    }

    public func getAgentSessionGoal(agentID: String, sessionID: String) async throws -> AgentSessionGoalRecord? {
        guard let normalizedAgentID = normalizedAgentID(agentID) else {
            throw AgentSessionError.invalidAgentID
        }
        guard let normalizedSessionID = normalizedSessionID(sessionID) else {
            throw AgentSessionError.invalidSessionID
        }
        if let current = await sessionGoalController.goal(agentID: normalizedAgentID, sessionID: normalizedSessionID) { return current }
        guard let saved = try longChats().state.sessionGoals?[normalizedSessionID], saved.agentId == normalizedAgentID else { return nil }
        _ = try getAgentSession(agentID: normalizedAgentID, sessionID: normalizedSessionID)
        await sessionGoalController.restore(saved)
        return await sessionGoalController.goal(agentID: normalizedAgentID, sessionID: normalizedSessionID)
    }

    public func pauseAgentSessionGoal(agentID: String, sessionID: String) async throws -> AgentSessionGoalRecord? {
        guard let normalizedAgentID = normalizedAgentID(agentID) else {
            throw AgentSessionError.invalidAgentID
        }
        guard let normalizedSessionID = normalizedSessionID(sessionID) else {
            throw AgentSessionError.invalidSessionID
        }
        _ = try await getAgentSessionGoal(agentID: normalizedAgentID, sessionID: normalizedSessionID)
        let goal = await sessionGoalController.pause(agentID: normalizedAgentID, sessionID: normalizedSessionID)
        try persistSessionGoal(goal, sessionID: normalizedSessionID)
        return goal
    }

    public func resumeAgentSessionGoal(agentID: String, sessionID: String) async throws -> AgentSessionGoalRecord? {
        await waitForStartup()
        guard let normalizedAgentID = normalizedAgentID(agentID) else {
            throw AgentSessionError.invalidAgentID
        }
        guard let normalizedSessionID = normalizedSessionID(sessionID) else {
            throw AgentSessionError.invalidSessionID
        }
        guard try !getAgentSession(agentID: normalizedAgentID, sessionID: normalizedSessionID, eventLimit: 1).summary.isWorker else {
            throw AgentSessionError.workerSessionReadOnly
        }
        _ = try await getAgentSessionGoal(agentID: normalizedAgentID, sessionID: normalizedSessionID)
        guard let goal = await sessionGoalController.resume(agentID: normalizedAgentID, sessionID: normalizedSessionID) else {
            return nil
        }
        try persistSessionGoal(goal, sessionID: normalizedSessionID)
        if goal.status == .active {
            let owner = (try? getLongChat(agentID: normalizedAgentID, sessionID: normalizedSessionID))?.userId
            let message = AgentSessionPostMessageRequest(userId: owner ?? "goal_loop",
                content: SloppyTUIGoalPromptFormatter.continuationPrompt(goal: goal))
            if owner != nil {
                _ = try enqueueLongChatMessage(agentID: normalizedAgentID, sessionID: normalizedSessionID, request: message, goalID: goal.id)
            } else {
                _ = try await postAgentSessionMessage(agentID: normalizedAgentID, sessionID: normalizedSessionID, request: message)
            }
        }
        return await sessionGoalController.goal(agentID: normalizedAgentID, sessionID: normalizedSessionID)
    }

    public func clearAgentSessionGoal(agentID: String, sessionID: String, userID: String? = nil) async throws -> AgentSessionGoalRecord? {
        await waitForStartup()
        let session = try getAgentSession(agentID: agentID, sessionID: sessionID, eventLimit: 1).summary
        guard !session.isWorker else { throw AgentSessionError.workerSessionReadOnly }
        if let userID, session.kind == .longChat {
            guard try getLongChat(agentID: session.agentId, sessionID: session.id).userId == userID else {
                throw AgentSessionError.invalidPayload
            }
        }
        var saved = try longChats().state.sessionGoals?[session.id]
        try persistSessionGoal(nil, sessionID: session.id)
        let goal = await sessionGoalController.clear(agentID: session.agentId, sessionID: session.id)
        saved?.status = .cleared
        saved?.updatedAt = Date()
        return goal ?? saved
    }

    func scheduleGoalContinuationIfNeeded(
        agentID: String,
        sessionID: String,
        request: AgentSessionPostMessageRequest,
        response: AgentSessionMessageResponse,
        expectedGoalID: String? = nil
    ) async {
        guard let goal = try? await getAgentSessionGoal(agentID: agentID, sessionID: sessionID), goal.status == .active
        else { return }
        guard expectedGoalID == nil || goal.id == expectedGoalID else { return }
        guard !hasPendingSessionWatch(sessionID: sessionID) else { return }
        let conversation = try? getLongChat(agentID: agentID, sessionID: sessionID)
        let hasPendingWork = conversation?.assignments.contains { assignment in
            assignment.tasks.contains { !$0.status.isTerminal || $0.attempts.last?.executionStopped == false }
        } ?? false
        guard let evaluation = await sessionGoalController.evaluateTurn(
            agentID: agentID,
            sessionID: sessionID,
            events: response.appendedEvents,
            hasPendingWork: hasPendingWork,
            expectedGoalID: goal.id
        ) else { return }
        do {
            try persistSessionGoal(await sessionGoalController.goal(agentID: agentID, sessionID: sessionID), sessionID: sessionID)
        } catch {
            logger.warning("session.goal.persist_failed", metadata: ["error": .string(error.localizedDescription)])
            return
        }
        guard evaluation.shouldContinue,
              let prompt = evaluation.continuationPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty else { return }

        Task { [weak self] in
            do {
                guard let self,
                      let current = await self.sessionGoalController.goal(agentID: agentID, sessionID: sessionID),
                      current.id == goal.id, current.status == .active else { return }
                var continuation = request
                continuation.content = prompt
                continuation.attachments = []
                continuation.clientMessageId = UUID().uuidString
                continuation.sessionReferences = nil
                continuation.spawnSubSession = false
                if let conversation {
                    continuation.userId = conversation.userId
                    _ = try await self.enqueueLongChatMessage(agentID: agentID, sessionID: sessionID,
                        request: continuation, goalID: goal.id)
                } else {
                    continuation.userId = "goal_loop"
                    _ = try await self.postAgentSessionMessage(agentID: agentID, sessionID: sessionID, request: continuation)
                }
            } catch {
                self?.logger.warning(
                    "session.goal.continuation_failed",
                    metadata: [
                        "agent_id": .string(agentID),
                        "session_id": .string(sessionID),
                        "error": .string(error.localizedDescription)
                    ]
                )
            }
        }
    }

    /// Appends control signal (pause/resume/interrupt) and corresponding status.
    public func controlAgentSession(
        agentID: String,
        sessionID: String,
        request: AgentSessionControlRequest
    ) async throws -> AgentSessionMessageResponse {
        await waitForStartup()
        guard let normalizedAgentID = normalizedAgentID(agentID) else {
            throw AgentSessionError.invalidAgentID
        }

        guard let normalizedSessionID = normalizedSessionID(sessionID) else {
            throw AgentSessionError.invalidSessionID
        }

        _ = try getAgent(id: normalizedAgentID)

        do {
            let response = try await sessionOrchestrator.controlSession(
                agentID: normalizedAgentID,
                sessionID: normalizedSessionID,
                request: request
            )
            if request.action == .interrupt || request.action == .interruptTree {
                let interruptedSessionIDs = Set(response.appendedEvents.map(\.sessionId))
                for interruptedSessionID in interruptedSessionIDs {
                    cancelSessionWatches(sessionID: interruptedSessionID)
                    sessionMessageRunners[interruptedSessionID]?.cancel()
                    if let storage = try? sessionMessageInbox() {
                        for entry in storage.entries where entry.sessionId == interruptedSessionID && entry.state == .queued {
                            try storage.update(id: entry.id, state: .failed,
                                               error: "Session interrupted by the user before delivery.")
                        }
                    }
                    await toolExecution.cleanupSessionProcesses(interruptedSessionID)
                }
            }
            await reconcileWorkflowAgentSession(agentID: normalizedAgentID, sessionID: normalizedSessionID)
            return response
        } catch {
            throw mapSessionOrchestratorError(error)
        }
    }

    public func appendAgentSessionEvents(
        agentID: String,
        sessionID: String,
        request: AgentSessionAppendEventsRequest
    ) async throws -> AgentSessionMessageResponse {
        await waitForStartup()
        guard let normalizedAgentID = normalizedAgentID(agentID) else {
            throw AgentSessionError.invalidAgentID
        }

        guard let normalizedSessionID = normalizedSessionID(sessionID) else {
            throw AgentSessionError.invalidSessionID
        }

        _ = try getAgent(id: normalizedAgentID)
        if request.events.contains(where: { $0.message?.role == .user }),
           try getAgentSession(agentID: normalizedAgentID, sessionID: normalizedSessionID, eventLimit: 1).summary.isWorker {
            throw AgentSessionError.workerSessionReadOnly
        }

        do {
            return try await sessionOrchestrator.appendSessionEvents(
                agentID: normalizedAgentID,
                sessionID: normalizedSessionID,
                events: request.events
            )
        } catch {
            throw mapSessionOrchestratorError(error)
        }
    }

    func addChannelSessionDirectory(
        channelID: String,
        request: AgentSessionDirectoryRequest
    ) async throws -> AgentSessionDirectoryResponse {
        let normalizedChannelID = channelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedChannelID.isEmpty else {
            throw AgentSessionError.invalidSessionID
        }

        let existingContext = await toolContextForChannel(channelID: normalizedChannelID)
        let resolvedPath = try resolvedSessionDirectoryPath(
            request.path,
            baseDirectory: existingContext.workingDirectory
        )
        let workingDirectory = existingContext.workingDirectory ?? resolvedPath
        let roots = appendingUniqueRoot(resolvedPath, to: existingContext.extraRoots)
        channelAddedRoots[normalizedChannelID] = appendingUniqueRoot(
            resolvedPath,
            to: channelAddedRoots[normalizedChannelID] ?? []
        )

        channelExtraRoots[normalizedChannelID] = roots
        channelWorkingDirectories[normalizedChannelID] = workingDirectory

        return AgentSessionDirectoryResponse(
            path: resolvedPath,
            workingDirectory: workingDirectory,
            directories: roots
        )
    }

    func resolvedSessionDirectoryPath(_ rawPath: String, baseDirectory: String?) throws -> String {
        var trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AgentSessionError.invalidPayload
        }

        if (trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"")) ||
            (trimmed.hasPrefix("'") && trimmed.hasSuffix("'")) {
            trimmed = String(trimmed.dropFirst().dropLast())
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !trimmed.isEmpty else {
            throw AgentSessionError.invalidPayload
        }

        let expanded = (trimmed as NSString).expandingTildeInPath
        let candidate: URL
        if (expanded as NSString).isAbsolutePath {
            candidate = URL(fileURLWithPath: expanded, isDirectory: true)
        } else {
            let base = baseDirectory?.trimmingCharacters(in: .whitespacesAndNewlines)
            let basePath = base?.isEmpty == false ? base! : workspaceRootURL.path
            let baseURL = URL(fileURLWithPath: basePath, isDirectory: true)
            candidate = baseURL.appendingPathComponent(expanded, isDirectory: true)
        }

        let resolved = candidate.resolvingSymlinksInPath().standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            throw AgentSessionError.invalidPayload
        }
        return resolved.path
    }

    func appendingUniqueRoot(_ root: String, to roots: [String]) -> [String] {
        var result = roots
        if !result.contains(root) {
            result.append(root)
        }
        var seen = Set<String>()
        return result.filter { seen.insert($0).inserted }
    }

    private static func paginatedAgentSessions(
        _ sessions: [AgentSessionSummary],
        limit: Int?,
        offset: Int
    ) -> [AgentSessionSummary] {
        let start = min(max(0, offset), sessions.count)
        let tail = sessions[start...]
        guard let limit else {
            return Array(tail)
        }
        return Array(tail.prefix(max(0, limit)))
    }

    private static func shouldBypassToolUsageLimits(userID: String) -> Bool {
        let normalized = userID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized == "tui" || normalized == "onboarding"
    }

}
