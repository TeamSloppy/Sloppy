import Foundation
import Observation
import SloppyClientCore
import SloppyClientUI
import SwiftUI
import UniformTypeIdentifiers

extension ChatScreenViewModel {
    func disconnectCurrentSession() {
        dismissComposerFocus()
        dismissPromptSuggestion()
        promptSuggestionRunID = nil
        cancelDictationIfNeeded()
        approvalModeLoadTask?.cancel()
        approvalModeLoadTask = nil
        approvalModeRevision = UUID()
        isLoadingApprovalMode = false
        isSavingApprovalMode = false
        let manager = socketManager
        if let agentId = selectedAgent?.id,
           let sessionId = selectedSessionId ?? activeComposerDraftKey,
           isSending || hasSteeringSubmission || !messageQueue.isEmpty {
            let key = deliveryKey(agentId: agentId, sessionId: sessionId)
            suspendedDeliveries[key] = SuspendedChatDelivery(
                queue: messageQueue, optimisticMessages: transcript.optimisticMessages,
                isSending: isSending,
                isAwaitingResponse: isAwaitingAgentResponse || isStopping || pendingToolApproval != nil || activeInputRequest != nil,
                selectedModel: ChatModelSelection.requestOverride(for: selectedModelId),
                reasoningEffort: selectedModelSupportsReasoningEffort ? selectedReasoningEffort.payloadValue : nil
            )
            if let streamTask { backgroundStreams[key] = (manager, streamTask) }
        } else {
            streamTask?.cancel()
            if let manager { Task { await manager.disconnect() } }
        }
        hydrationGeneration &+= 1
        earlierMessagesTask?.cancel()
        earlierMessagesTask = nil
        isLoadingEarlierMessages = false
        transcriptLoadError = nil
        historyPage = nil
        latestHydratedEventIDs = nil
        isEarlierPageLoadError = false
        hydrationTask?.cancel()
        hydrationTask = nil
        hydrationRequested = false
        streamStateRevision &+= 1
        streamCursorTracker = ChatStreamCursorTracker()
        usageRefreshTask?.cancel()
        usageRefreshTask = nil
        approvalRefreshTask?.cancel()
        approvalRefreshTask = nil
        isSending = false
        streamTask = nil
        cancelPendingStreamingAssistantText()
        clearActiveStreamingAssistantTurn()
        socketManager = nil
        isAwaitingAgentResponse = false
        isStopping = false
        isLoadingTranscript = false
        isResolvingProjectConversation = false
        isResolvingInitialConversation = false
        suggestionTask?.cancel()
        composerSuggestionRequestID &+= 1
        composerSuggestions = []
        composerSuggestionState = .hidden
        activeInputRequest = nil
        isSubmittingInputResponse = false
        inputRequestErrorMessage = nil
        pendingToolApproval = nil
        toolApprovalErrorMessage = nil
        activeRunStatus = nil
        contextTokenUsage = nil
        contextEstimate = nil
        semanticDecisionUsage = nil
        computerUseActivity = nil
        isComputerUsePreviewHidden = false
        clearWorkingTreeSourceControl()
        messageQueue = ChatMessageQueue()
        queuedMessages = []
        resolvedToolApprovalIDs = []
    }

    func connectToSession(agentId: String, sessionId: String) async {
        guard isCurrentSession(agentId: agentId, sessionId: sessionId) else { return }
        let connectionGeneration = hydrationGeneration
        defer {
            if connectionGeneration == hydrationGeneration, isCurrentSession(agentId: agentId, sessionId: sessionId) {
                isLoadingTranscript = false
            }
        }

        if let cached = await cacheStore.loadSessionDetail(agentId: agentId, sessionId: sessionId) {
            guard connectionGeneration == hydrationGeneration, isCurrentSession(agentId: agentId, sessionId: sessionId) else { return }
            applyHydratedSession(cached)
            historyPage = cached.historyPage
        }

        guard connectionGeneration == hydrationGeneration, isCurrentSession(agentId: agentId, sessionId: sessionId) else { return }
        let key = deliveryKey(agentId: agentId, sessionId: sessionId)
        backgroundHydrationIDs.removeValue(forKey: key)
        backgroundHydrations.removeValue(forKey: key)?.cancel()
        if let delivery = suspendedDeliveries.removeValue(forKey: key) {
            messageQueue = delivery.queue
            queuedMessages = delivery.queue.messages
            isSending = delivery.isSending
            isAwaitingAgentResponse = delivery.isAwaitingResponse
            sendErrorMessage = delivery.errorMessage
            for message in delivery.optimisticMessages { transcript.upsert(message) }
        }
        if let (manager, task) = backgroundStreams.removeValue(forKey: key) {
            socketManager = manager
            streamTask = task
            requestSessionHydration(agentId: agentId, sessionId: sessionId)
            await hydrationTask?.value
            await sendNextQueuedMessageIfReady()
            return
        }

        // History is available over HTTP even while the live connection is
        // retrying. Revalidate again after subscribing to cover that interval.
        requestSessionHydration(agentId: agentId, sessionId: sessionId)

        let manager: SessionSocketManager?
        let stream: AsyncStream<ChatStreamUpdate>
        if let sessionStreamProvider {
            manager = nil
            stream = await sessionStreamProvider(agentId, sessionId)
        } else {
            let socket = SessionSocketManager(endpoint: apiClient.endpoint, agentId: agentId, sessionId: sessionId)
            manager = socket
            socketManager = socket
            stream = await socket.connect()
        }
        guard connectionGeneration == hydrationGeneration, isCurrentSession(agentId: agentId, sessionId: sessionId) else {
            await manager?.disconnect()
            return
        }
        // Keep delivery alive if the tab releases its view model while messages are queued.
        // Disconnect/cancellation releases this ownership when the stream ends.
        streamTask = Task { @MainActor in
            defer { Task { await manager?.disconnect() } }
            for await update in stream {
                guard !Task.isCancelled else { return }
                if self.isCurrentSession(agentId: agentId, sessionId: sessionId) {
                    self.handleStreamUpdate(update, agentId: agentId, sessionId: sessionId)
                } else {
                    self.handleBackgroundStreamUpdate(update, agentId: agentId, sessionId: sessionId)
                }
            }
        }
        await hydrationTask?.value
        await sendNextQueuedMessageIfReady()
    }

    private func requestSessionHydration(agentId: String, sessionId: String) {
        guard isCurrentSession(agentId: agentId, sessionId: sessionId) else { return }
        hydrationRequested = true
        guard hydrationTask == nil else { return }
        let generation = hydrationGeneration
        hydrationTask = Task { @MainActor in
            defer { if hydrationGeneration == generation { hydrationTask = nil } }
            while hydrationRequested && !Task.isCancelled {
                hydrationRequested = false
                await hydrateSession(agentId: agentId, sessionId: sessionId)
            }
        }
    }

    func hydrateSession(agentId: String, sessionId: String) async {
        let generation = hydrationGeneration
        let revision = streamStateRevision
        // #region agent debug
#if DEBUG
        let hydrationTraceStart = ContinuousClock.now
        ChatLatencyTrace.record("H2", "hydrateSession", "started", data: ["chat": sessionId])
        defer { ChatLatencyTrace.record("H2", "hydrateSession", "finished", data: ["chat": sessionId, "elapsed_ms": ChatLatencyTrace.milliseconds(since: hydrationTraceStart)]) }
#endif
// #endregion
        var detail: ChatSessionDetail
        do {
            detail = try await apiClient.fetchAgentSession(agentId: agentId, sessionId: sessionId, eventLimit: 64)
            // Status-only pages cannot be scrolled. Find the first renderable
            // history page while keeping the latest control-state snapshot.
            while transcript.isEmpty, detail.transcriptMessages.isEmpty,
                  let page = detail.historyPage, page.hasMore, let before = page.nextBefore {
                let earlier = try await apiClient.fetchAgentSession(
                    agentId: agentId, sessionId: sessionId, eventLimit: 64, before: before
                )
                guard generation == hydrationGeneration, !Task.isCancelled else { return }
                detail.events.insert(contentsOf: earlier.events, at: 0)
                if let stateEvents = detail.stateEvents, let earlierState = earlier.stateEvents {
                    detail.stateEvents = stateEvents + earlierState.filter { $0.inputResponse != nil }
                }
                detail.historyPage = earlier.historyPage
            }
        } catch {
            guard generation == hydrationGeneration, !Task.isCancelled else { return }
            transcriptLoadError = error.localizedDescription
            isEarlierPageLoadError = false
            isLoadingTranscript = false
            return
        }
        guard generation == hydrationGeneration else { return }
        guard isCurrentSession(agentId: agentId, sessionId: sessionId) else { return }
        guard !Task.isCancelled else { return }
        if detail.summary.linkedWorkspaceIds.contains(where: { !workspaceIdsForSources.contains($0) }) {
            upsertSessionSummary(detail.summary)
        }
        applyHydratedSession(detail, appliesStatus: revision == streamStateRevision)
        isLoadingTranscript = false
        transcriptLoadError = nil
        let incomingIDs = Set(detail.events.isEmpty ? detail.transcriptMessages.map(\.id) : detail.events.map(\.id))
        // After a long disconnect the new tail can be disjoint from the loaded
        // history. Move the cursor to that gap so scrolling can recover it.
        if latestHydratedEventIDs == nil
            || (!incomingIDs.isEmpty && latestHydratedEventIDs?.isDisjoint(with: incomingIDs) == true) {
            historyPage = detail.historyPage
        }
        latestHydratedEventIDs = incomingIDs
        scheduleAuxiliaryRefresh(agentId: agentId, sessionId: sessionId)
        await sendNextQueuedMessageIfReady()
        await cacheStore.cacheSessionDetail(agentId: agentId, detail: detail)
    }

    /// A single request per upper-edge crossing; loaded history survives tail refreshes.
    public func loadEarlierMessages() {
        guard !isLoadingTranscript, !isLoadingEarlierMessages else { return }
        if transcript.hasEarlierMessages {
            transcript.revealEarlierMessages()
            return
        }
        guard let agentID = selectedAgent?.id, let sessionID = selectedSessionId,
              historyPage?.hasMore == true, let before = historyPage?.nextBefore else { return }
        let generation = hydrationGeneration
        isLoadingEarlierMessages = true
        transcriptLoadError = nil
        earlierMessagesTask = Task { @MainActor in
            defer {
                if generation == hydrationGeneration {
                    isLoadingEarlierMessages = false
                    earlierMessagesTask = nil
                }
            }
            do {
                var detail = try await apiClient.fetchAgentSession(
                    agentId: agentID, sessionId: sessionID, eventLimit: 64, before: before
                )
                while detail.transcriptMessages.isEmpty, let page = detail.historyPage,
                      page.hasMore, let nextBefore = page.nextBefore, nextBefore != before {
                    guard generation == hydrationGeneration, !Task.isCancelled else { return }
                    detail = try await apiClient.fetchAgentSession(
                        agentId: agentID, sessionId: sessionID, eventLimit: 64, before: nextBefore
                    )
                }
                guard generation == hydrationGeneration, !Task.isCancelled,
                      isCurrentSession(agentId: agentID, sessionId: sessionID) else { return }
                transcript.reconcile(with: detail.transcriptMessages, revealingEarlier: true)
                historyPage = detail.historyPage
            } catch {
                guard generation == hydrationGeneration, !Task.isCancelled else { return }
                transcriptLoadError = error.localizedDescription
                isEarlierPageLoadError = true
            }
        }
    }

    public func retryTranscriptLoad() {
        if selectedSessionId == nil {
            transcriptLoadError = nil
            didLoadInitialData = false
            isResolvingInitialConversation = true
            loadInitialData()
            return
        }
        if !isEarlierPageLoadError, let agentID = selectedAgent?.id, let sessionID = selectedSessionId {
            isLoadingTranscript = true
            requestSessionHydration(agentId: agentID, sessionId: sessionID)
        } else {
            loadEarlierMessages()
        }
    }

    private func applyHydratedSession(_ detail: ChatSessionDetail, appliesStatus: Bool = true) {
        let messages = detail.transcriptMessages
        let optimisticIDs = Set(transcript.optimisticMessages.map(\.id))
        for message in messages where message.role == .user && optimisticIDs.contains("optimistic-user-\(message.id)") {
            transcript.acknowledgeUserMessage(message)
        }
        if appliesStatus, let status = detail.latestRunStatus, !status.stage.isWorking,
           let placeholderID = currentStreamingAssistantMessageId(for: detail.summary.id),
           let placeholder = transcript.messages.first(where: { $0.id == placeholderID }),
           let final = messages.last(where: { $0.role == .assistant && $0.createdAt >= placeholder.createdAt }) {
            transcript.replaceStreamingAssistant(messageId: placeholderID, with: final)
            cancelPendingStreamingAssistantText(for: detail.summary.id)
        }
        transcript.reconcile(with: messages)
        for response in (detail.events + (detail.stateEvents ?? [])).compactMap(\.inputResponse) {
            transcript.recordInputResponse(response)
        }
        guard appliesStatus else { return }
        if let runStatus = detail.latestRunStatus {
            handleRunStatus(runStatus, sessionId: detail.summary.id)
        } else {
            refreshWorkingTreeSourceControl()
        }
        let previousInputRequestID = activeInputRequest?.id
        activeInputRequest = detail.pendingInputRequest
        if activeInputRequest?.id != previousInputRequestID {
            inputRequestErrorMessage = nil
        }
        if let request = activeInputRequest {
            transcript.recordInputRequest(request, at: request.createdAt)
            isAwaitingAgentResponse = false
        }
        for presentation in detail.planArtifactPresentations {
            presentPlanArtifactIfNeeded(presentation)
        }
    }

    private func presentPlanArtifactIfNeeded(_ presentation: ChatPlanArtifactPresentation) {
        guard presentedPlanArtifactEventIDs.insert(presentation.eventID).inserted else { return }
        onPlanArtifact(presentation)
    }

    func handleStreamUpdate(
        _ update: ChatStreamUpdate,
        agentId: String,
        sessionId: String
    ) {
        guard isCurrentSession(agentId: agentId, sessionId: sessionId) else { return }
        // #region agent debug
#if DEBUG
        if update.kind != .heartbeat {
            ChatLatencyTrace.record("H3", "handleStreamUpdate", "received", data: ["chat": sessionId, "kind": String(describing: update.kind)])
        }
#endif
// #endregion
        if streamCursorTracker.observe(update) {
            requestSessionHydration(agentId: agentId, sessionId: sessionId)
        }
        if update.kind == .sessionEvent { streamStateRevision &+= 1 }
        switch update.kind {
        case .sessionReady:
            // Core does not replay events produced before subscription. A real Ready
            // requires one trailing read even if a pre-subscription snapshot is in flight.
            // Cursor zero is a local reconnect hint; it need not duplicate an active read.
            if update.cursor > 0 || hydrationTask == nil {
                requestSessionHydration(agentId: agentId, sessionId: sessionId)
            }
        case .sessionEvent, .sessionDelta:
            if update.kind == .sessionDelta, let text = update.messageText {
                scheduleStreamingAssistantText(text, sessionId: sessionId, mode: .append)
            } else if let msg = update.message, msg.inputRequestId == nil {
                upsertMessage(msg, sessionId: sessionId)
                acknowledgeSteeringSubmission(msg, agentId: agentId, sessionId: sessionId)
                updateComputerUseActivity(from: msg)
                if msg.segments.contains(where: { $0.kind == .toolResult && $0.title == "workspaces.create" && $0.status == "done" }) {
                    requestSessionHydration(agentId: agentId, sessionId: sessionId)
                }
            }
            if let runStatus = update.streamEvent?.runStatus {
                handleRunStatus(runStatus, sessionId: sessionId, allowsCompletionNotification: true)
                if runStatus.selectedModel != nil {
                    scheduleAuxiliaryRefresh(agentId: agentId, sessionId: sessionId)
                }
            }
            if let inputRequest = update.streamEvent?.inputRequest {
                flushPendingStreamingAssistantText()
                streamingTurnTracker.completeNextTurn(for: sessionId)
                transcript.recordInputRequest(inputRequest, at: inputRequest.createdAt)
                activeInputRequest = inputRequest
                inputRequestErrorMessage = nil
                isAwaitingAgentResponse = false
                isStopping = false
            }
            if let inputResponse = update.streamEvent?.inputResponse {
                if !transcript.recordInputResponse(inputResponse) {
                    requestSessionHydration(agentId: agentId, sessionId: sessionId)
                }
                if inputResponse.requestId == activeInputRequest?.id {
                    activeInputRequest = nil
                    inputRequestErrorMessage = nil
                }
            }
        case .sessionClosed, .sessionError:
            isAwaitingAgentResponse = false
            isStopping = false
            activeRunStatus = nil
            flushPendingStreamingAssistantText()
            streamingTurnTracker.clear(sessionId: sessionId)
            refreshWorkingTreeSourceControl()
        case .heartbeat:
            break
        }
    }

    func isCurrentSession(agentId: String, sessionId: String) -> Bool {
        selectedAgent?.id == agentId && selectedSessionId == sessionId
    }

    private func upsertMessage(_ message: ChatMessage, sessionId: String) {
        // A persisted event is a chronological boundary for buffered text.
        flushPendingStreamingAssistantText()
        let isAssistantResponse = message.role == .assistant
            && message.segments.contains(where: { $0.kind == .text })

        if isAssistantResponse {
            cancelPendingStreamingAssistantText(for: sessionId)
            if transcript.messages.contains(where: { $0.id == message.id }) {
                transcript.upsert(message)
            } else if let streamingMessageId = streamingTurnTracker.claimFinalMessageId(for: sessionId) {
                transcript.replaceStreamingAssistant(
                    messageId: streamingMessageId,
                    with: message
                )
            } else {
                transcript.upsert(message)
            }
            speakFinishedReply(message)
            return
        } else if message.role == .user {
            transcript.acknowledgeUserMessage(message)
            return
        }

        transcript.upsert(message)
    }

    private func updateComputerUseActivity(from message: ChatMessage) {
        let previousActivity = computerUseActivity
        computerUseActivity = ChatComputerUseEventReducer.reduce(
            current: computerUseActivity,
            message: message
        )
        if previousActivity == nil, computerUseActivity != nil {
            isComputerUsePreviewHidden = false
        }
    }

    enum StreamingTextUpdateMode {
        case append
        case replace
    }

    func scheduleStreamingAssistantText(
        _ text: String,
        sessionId: String,
        mode: StreamingTextUpdateMode
    ) {
        guard !text.isEmpty else { return }
        let messageId = ensureActiveStreamingAssistantTurn(for: sessionId)
        if let pendingMessageId = pendingStreamingAssistantMessageId,
           pendingMessageId != messageId {
            flushPendingStreamingAssistantText()
        }
        pendingStreamingSessionId = sessionId
        pendingStreamingAssistantMessageId = messageId
        isAwaitingAgentResponse = true
        switch mode {
        case .append:
            pendingStreamingAssistantText = (pendingStreamingAssistantText ?? "") + text
            if pendingStreamingTextUpdateMode != .replace {
                pendingStreamingTextUpdateMode = .append
            }
        case .replace:
            pendingStreamingAssistantText = text
            pendingStreamingTextUpdateMode = .replace
        }

        guard streamingFlushTask == nil else {
            return
        }

        streamingFlushTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 33_000_000)
            guard !Task.isCancelled else { return }
            flushPendingStreamingAssistantText()
        }
    }

    func flushPendingStreamingAssistantText() {
        streamingFlushTask?.cancel()
        streamingFlushTask = nil
        guard pendingStreamingSessionId != nil,
              let messageId = pendingStreamingAssistantMessageId,
              let text = pendingStreamingAssistantText,
              let mode = pendingStreamingTextUpdateMode else {
            streamingFlushTask = nil
            return
        }

        pendingStreamingSessionId = nil
        pendingStreamingAssistantMessageId = nil
        pendingStreamingAssistantText = nil
        pendingStreamingTextUpdateMode = nil
        streamingFlushTask = nil
        applyStreamingAssistantText(text, messageId: messageId, mode: mode)
        // #region agent debug
#if DEBUG
        ChatLatencyTrace.record("H3", "flushPendingStreamingAssistantText", "state-applied")
#endif
// #endregion
    }

    private func cancelPendingStreamingAssistantText(for sessionId: String? = nil) {
        guard sessionId == nil || pendingStreamingSessionId == sessionId else {
            return
        }

        streamingFlushTask?.cancel()
        streamingFlushTask = nil
        pendingStreamingSessionId = nil
        pendingStreamingAssistantMessageId = nil
        pendingStreamingAssistantText = nil
        pendingStreamingTextUpdateMode = nil
    }

    private func applyStreamingAssistantText(
        _ text: String,
        messageId: String,
        mode: StreamingTextUpdateMode
    ) {
        switch mode {
        case .append:
            transcript.appendStreamingAssistantText(text, messageId: messageId)
        case .replace:
            transcript.upsert(
                ChatMessage(
                    id: messageId,
                    role: .assistant,
                    segments: [ChatMessageSegment(kind: .text, text: text)]
                )
            )
        }
    }
}
