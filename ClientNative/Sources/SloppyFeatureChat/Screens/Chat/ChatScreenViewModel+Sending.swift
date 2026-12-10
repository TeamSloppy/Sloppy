import Foundation
import CryptoKit
import Observation
import SloppyClientCore
import SloppyClientUI
import SwiftUI
import UniformTypeIdentifiers

extension ChatScreenViewModel {
    @discardableResult
    public func sendCanvasSelection(_ content: String, pngData: Data) -> Bool {
        guard workspaceContext != nil, canSubmitMessage, let agent = selectedAgent,
              !isSending, !isAwaitingAgentResponse, !isStopping, pendingToolApproval == nil,
              queuedMessages.isEmpty, approvalModeAllowsSending,
              pngData.count <= Self.maximumAttachmentSize else { return false }
        sendMessageImmediately(
            content: content,
            attachments: [.init(name: "canvas-selection.png", mimeType: "image/png", data: pngData)],
            quotes: [], agent: agent, clearsComposer: false
        )
        requestTranscriptScrollToEnd()
        return true
    }

    @discardableResult
    public func summarizeBrowserPage(_ page: ChatComposerQuote) -> Bool {
        guard !isWorkerSession, let agent = selectedAgent, page.browserSource != nil,
              !isSending, !isAwaitingAgentResponse, activeInputRequest == nil,
              approvalModeAllowsSending else { return false }
        sendMessageImmediately(
            content: "Summarize this page in my language, highlighting the main points and useful conclusions.",
            attachments: [], quotes: [page], agent: agent, clearsComposer: false, references: [],
            restoresComposerOnFailure: false
        )
        return true
    }

    public func prepareLaunch() {
        guard !isWorkerSession, let agent = selectedAgent, selectedSessionId != nil,
              !isSending, !isAwaitingAgentResponse, activeInputRequest == nil,
              approvalModeAllowsSending else { return }
        sendMessageImmediately(
            content: "Prepare Play for the result of this chat. Inspect the exact checkout/worktree and runnable projects you worked on. Save verified build and launch recipes using session.launch.configure, with one configuration per target (web, macOS app, or iOS Simulator). Recommend the target relevant to this work. Use current uncommitted files. Do not merge, deploy, or install into /Applications. If this is only a library with no runnable target, explain that clearly.",
            attachments: [], quotes: [], agent: agent, clearsComposer: false, references: []
        )
    }

    @discardableResult
    public func sendMessage(content: String) -> Bool {
        guard !isWorkerSession, let agent = selectedAgent,
              canSubmitMessage,
              approvalModeAllowsSending else {
            return false
        }
#if os(macOS)
        quoteAnnotationPresenter.close()
#endif
        if let id = editingComposerQuoteID { finishComposerQuoteEditing(id: id) }
        let attachments = composerAttachments
        let quotes = composerQuotes
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        let draftText = composerDraft.text
        let matchesDraft = trimmed == draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        let leadingWhitespace = draftText.range(of: trimmed, options: .literal)?.lowerBound.utf16Offset(in: draftText) ?? 0
        let references = composerDraft.references.compactMap { reference -> ChatComposerReference? in
            guard reference.location != nil else { return reference }
            guard matchesDraft, reference.range(in: draftText) != nil else { return nil }
            return reference.shifted(by: -leadingWhitespace)
        }
        let content = trimmed
        guard !content.isEmpty || !attachments.isEmpty || !quotes.isEmpty else { return false }

        sendErrorMessage = nil
        requestComposerFocus()
        if willQueueMessage {
            enqueueMessage(content: content, attachments: attachments, quotes: quotes, references: references, retry: composerRetry)
            Task { @MainActor in
                await sendNextQueuedMessageIfReady()
            }
            return true
        }

        sendMessageImmediately(content: content, attachments: attachments, quotes: quotes, agent: agent,
                               references: references, steering: canSteerActiveRun, retry: composerRetry)
        requestTranscriptScrollToEnd()
        return true
    }

    public func cancelQueuedMessage(id: UUID) {
        messageQueue.cancel(id: id)
        queuedMessages = messageQueue.messages
    }

    func steerQueuedMessage(id: UUID) {
        Task { @MainActor in
            guard nextSteerableQueuedMessageID == id else { return }
            await sendNextQueuedMessageIfReady()
        }
    }

    private func wireMessageContent(
        _ content: String, quotes: [ChatComposerQuote], attachments: [ChatComposerAttachment],
        references: [ChatComposerReference]
    ) -> String {
        ChatComposerQuote.messageContent(content, quotes: quotes, attachments: attachments,
            references: references.filter { $0.endpoint == nil || $0.endpoint == sessionEndpoint })
    }

    private func enqueueMessage(
        content: String,
        attachments: [ChatComposerAttachment],
        quotes: [ChatComposerQuote],
        references: [ChatComposerReference],
        retry: ChatComposerRetry?
    ) {
        messageQueue.enqueue(content: content, attachments: attachments, quotes: quotes, references: references, retry: retry)
        queuedMessages = messageQueue.messages
        clearActiveComposerDraft()
    }

    private func sendMessageImmediately(
        content: String,
        attachments: [ChatComposerAttachment],
        quotes: [ChatComposerQuote],
        agent: APIAgentRecord,
        clearsComposer: Bool = true,
        references: [ChatComposerReference] = [],
        restoresComposerOnFailure: Bool = true,
        steering: Bool = false,
        retry: ChatComposerRetry? = nil
    ) {
        let messageContent = wireMessageContent(content, quotes: quotes, attachments: attachments, references: references)
        clearWorkingTreeSourceControl()
        if clearsComposer { clearActiveComposerDraft() }
        streamStateRevision &+= 1
        if !steering {
            isSending = true
            isAwaitingAgentResponse = true
            activeRunStatus = nil
            Task { @MainActor [responseNotificationScheduler] in
                await responseNotificationScheduler.prepareAuthorization()
            }
        }
        var optimisticSegments: [ChatMessageSegment] = []
        if !messageContent.isEmpty {
            optimisticSegments.append(ChatMessageSegment(kind: .text, text: messageContent))
        }
        optimisticSegments += attachments.map {
            ChatMessageSegment(kind: .attachment, attachment: $0.messageAttachment)
        }
        let sendModel = ChatModelSelection.requestOverride(for: selectedModelId)
        let sendApprovalMode = hasDraftApprovalModeOverride ? selectedApprovalMode : nil
        let sendReasoningEffort = selectedModelSupportsReasoningEffort ? selectedReasoningEffort.payloadValue : nil
        let retryID = selectedSessionId.flatMap { sessionID in
            reusableMessageID(retry, content: messageContent, attachments: attachments, agentID: agent.id,
                              sessionID: sessionID, selectedModel: sendModel, reasoningEffort: sendReasoningEffort)
        }
        let clientMessageId = (retryID ?? UUID()).uuidString
        let optimistic = ChatMessage(
            id: "optimistic-user-\(clientMessageId)",
            role: .user,
            segments: optimisticSegments
        )
        if let sessionId = selectedSessionId {
            if steering {
                steeringSubmissions[deliveryKey(agentId: agent.id, sessionId: sessionId)] = optimistic.id
            } else {
                beginStreamingAssistantTurn(for: sessionId)
            }
        }
        transcript.append(optimistic)

        if selectedSessionId == nil {
            let originDraftKey = activeComposerDraftKey
            let projectId = activeProjectId
            let taskId = activeTaskId
            let workspaceContext = workspaceContext
            let separateChat = createsSeparateProjectChat
            Task { @MainActor in
                do {
                    let summary = try await apiClient.createAgentSession(
                        agentId: agent.id,
                        title: workspaceContext?.title ?? taskId.map(taskSessionTitle(for:)),
                        projectId: projectId,
                        taskId: taskId,
                        workspaceId: workspaceContext?.id,
                        separateChat: separateChat
                    )
                    if let sendApprovalMode {
                        try await apiClient.setChatApprovalPolicy(agentId: agent.id, sessionId: summary.id, mode: sendApprovalMode)
                        approvalModesBySession[deliveryKey(agentId: agent.id, sessionId: summary.id)] = sendApprovalMode
                    }
                    upsertSessionSummary(summary)
                    guard selectedAgent?.id == agent.id, selectedSessionId == nil,
                          activeComposerDraftKey == originDraftKey else {
                        if let originDraftKey {
                            let oldKey = deliveryKey(agentId: agent.id, sessionId: originDraftKey)
                            let newKey = deliveryKey(agentId: agent.id, sessionId: summary.id)
                            suspendedDeliveries[newKey] = suspendedDeliveries.removeValue(forKey: oldKey)
                        }
                        await postMessage(
                            content: messageContent, draftContent: content, attachments: attachments,
                            quotes: quotes, agentId: agent.id, sessionId: summary.id, optimistic: optimistic,
                            selectedModel: sendModel, reasoningEffort: sendReasoningEffort, references: references,
                            restoresComposerOnFailure: restoresComposerOnFailure
                        )
                        return
                    }
                    selectedSessionId = summary.id
                    rememberCurrentModelSelection(agentId: agent.id, sessionId: summary.id)
                    beginStreamingAssistantTurn(for: summary.id)
                    if workspaceContext == nil { settings.lastSessionId = summary.id }
                    storeComposerDraft(currentComposerDraft, for: "session:\(summary.id)")
                    syncComposerDraft(
                        toSessionId: summary.id,
                        projectId: activeProjectId,
                        taskId: activeTaskId,
                        agentId: agent.id
                    )
                    if let originDraftKey { storeComposerDraft(nil, for: originDraftKey) }
                    let generation = hydrationGeneration
                    Task { @MainActor in
                        guard generation == hydrationGeneration else { return }
                        await connectToSession(agentId: agent.id, sessionId: summary.id)
                    }
                    await postMessage(
                        content: messageContent,
                        draftContent: content,
                        attachments: attachments,
                        quotes: quotes,
                        agentId: agent.id,
                        sessionId: summary.id,
                        optimistic: optimistic, selectedModel: sendModel, reasoningEffort: sendReasoningEffort, references: references,
                        restoresComposerOnFailure: restoresComposerOnFailure
                    )
                } catch {
                    guard selectedAgent?.id == agent.id, selectedSessionId == nil,
                          activeComposerDraftKey == originDraftKey else {
                        if let originDraftKey {
                            if restoresComposerOnFailure {
                                let failed = StoredComposerDraft(text: content, attachments: attachments, quotes: quotes, references: references)
                                let recovered = storedComposerDraft(for: originDraftKey).map { failed.followed(by: $0) } ?? failed
                                storeComposerDraft(recovered, for: originDraftKey)
                            }
                            let key = deliveryKey(agentId: agent.id, sessionId: originDraftKey)
                            suspendedDeliveries[key]?.isSending = false
                            suspendedDeliveries[key]?.isAwaitingResponse = false
                            suspendedDeliveries[key]?.errorMessage = "Could not create session: \(error.localizedDescription)"
                        }
                        return
                    }
                    isSending = false
                    isAwaitingAgentResponse = false
                    activeRunStatus = nil
                    transcript.removeAll { $0.id == optimistic.id }
                    if restoresComposerOnFailure {
                        let failed = StoredComposerDraft(text: content, attachments: attachments, quotes: quotes, references: references)
                        let recovered = failed.followed(by: currentComposerDraft)
                        restoreComposerDraft(content: recovered.text, attachments: recovered.attachments,
                                             quotes: recovered.quotes, references: recovered.references)
                    }
                    sendErrorMessage = "Could not create session: \(error.localizedDescription)"
                }
            }
            return
        }

        guard let sessionId = selectedSessionId else { return }
        Task { @MainActor in
            await postMessage(
                content: messageContent,
                draftContent: content,
                attachments: attachments,
                quotes: quotes,
                agentId: agent.id,
                sessionId: sessionId,
                optimistic: optimistic, selectedModel: sendModel, reasoningEffort: sendReasoningEffort, references: references,
                restoresComposerOnFailure: restoresComposerOnFailure, steering: steering, retrying: retryID != nil
            )
        }
    }

    public func submitInputResponse(_ answers: [ChatPlanInputAnswer]) {
        answerInputRequest(status: .answered, answers: answers)
    }

    public func cancelInputRequest() {
        answerInputRequest(status: .cancelled, answers: [])
    }

    private func answerInputRequest(
        status: ChatPlanInputResponseStatus,
        answers: [ChatPlanInputAnswer]
    ) {
        guard let agentId = selectedAgent?.id,
              let sessionId = selectedSessionId,
              let inputRequest = activeInputRequest,
              !isSubmittingInputResponse else {
            return
        }

        isSubmittingInputResponse = true
        clearWorkingTreeSourceControl()
        inputRequestErrorMessage = nil
        if status == .answered {
            _ = ensureActiveStreamingAssistantTurn(for: sessionId)
        }
        Task { @MainActor in
            defer { isSubmittingInputResponse = false }
            do {
                let summary = try await apiClient.answerSessionInputRequest(
                    agentId: agentId,
                    sessionId: sessionId,
                    requestId: inputRequest.id,
                    request: ChatPlanInputAnswerRequest(
                        status: status,
                        answers: answers
                    )
                )
                guard isCurrentSession(agentId: agentId, sessionId: sessionId),
                      activeInputRequest?.id == inputRequest.id else {
                    return
                }
                activeInputRequest = nil
                upsertSessionSummary(summary)
                if status == .answered {
                    isAwaitingAgentResponse = true
                    activeRunStatus = nil
                }
                await hydrateSession(agentId: agentId, sessionId: sessionId)
            } catch {
                guard isCurrentSession(agentId: agentId, sessionId: sessionId),
                      activeInputRequest?.id == inputRequest.id else {
                    return
                }
                if status == .answered {
                    streamingTurnTracker.completeNextTurn(for: sessionId)
                }
                inputRequestErrorMessage = "Answers were not sent: \(error.localizedDescription)"
            }
        }
    }

    private func postMessage(
        content: String,
        draftContent: String,
        attachments: [ChatComposerAttachment],
        quotes: [ChatComposerQuote],
        agentId: String,
        sessionId: String,
        optimistic: ChatMessage,
        selectedModel: String?,
        reasoningEffort: String?,
        references: [ChatComposerReference] = [],
        restoresComposerOnFailure: Bool = true,
        steering: Bool = false,
        retrying: Bool = false
    ) async {
        let key = deliveryKey(agentId: agentId, sessionId: sessionId)
        let endpoint = apiClient.endpoint.cacheNamespace
        let clientMessageID = String(optimistic.id.dropFirst("optimistic-user-".count))
        defer {
            if steering, steeringSubmissions[key] == optimistic.id { steeringSubmissions[key] = nil }
            if isCurrentSession(agentId: agentId, sessionId: sessionId) {
                if !steering { isSending = false }
                Task { @MainActor in
                    guard isCurrentSession(agentId: agentId, sessionId: sessionId) else { return }
                    await sendNextQueuedMessageIfReady()
                }
            } else {
                if !steering { suspendedDeliveries[key]?.isSending = false }
                drainBackgroundQueue(agentId: agentId, sessionId: sessionId)
            }
        }
        do {
            let receipt = try await apiClient.postSessionMessageWithReceipt(
                agentId: agentId, sessionId: sessionId, content: content,
                attachments: attachments.map(\.upload), selectedModel: selectedModel,
                reasoningEffort: reasoningEffort,
                clientMessageId: clientMessageID
            )
            upsertSessionSummary(receipt.summary)
            let persisted = receipt.appendedEvents.compactMap(\.message).first { $0.role == .user }
            if isCurrentSession(agentId: agentId, sessionId: sessionId) {
                // Older Core versions do not echo clientMessageId; the POST receipt still
                // identifies precisely which optimistic submission was persisted.
                if let persisted {
                    transcript.acknowledgeUserMessage(persisted, optimisticID: optimistic.id)
                }
                if receipt.acceptedForDelivery && retrying {
                    // A stored turn may have finished while the original receipt was lost.
                    requestSessionHydration(agentId: agentId, sessionId: sessionId)
                } else if !receipt.acceptedForDelivery,
                   !steering || persisted == nil || receipt.appendedEvents.contains(where: { $0.runStatus != nil }) {
                    await hydrateSession(agentId: agentId, sessionId: sessionId)
                }
            } else {
                if persisted != nil {
                    suspendedDeliveries[key]?.optimisticMessages.removeAll { $0.id == optimistic.id }
                }
                if let status = receipt.appendedEvents.compactMap(\.runStatus).last {
                    suspendedDeliveries[key]?.isAwaitingResponse = status.stage.isWorking || status.stage == .paused
                    if status.stage == .paused {
                        refreshBackgroundDelivery(agentId: agentId, sessionId: sessionId)
                    }
                } else if receipt.acceptedForDelivery && retrying {
                    refreshBackgroundDelivery(agentId: agentId, sessionId: sessionId)
                }
            }
        } catch {
            let isCurrent = isCurrentSession(agentId: agentId, sessionId: sessionId)
            let isPresent = isCurrent
                ? transcript.optimisticMessages.contains { $0.id == optimistic.id }
                : suspendedDeliveries[key]?.optimisticMessages.contains { $0.id == optimistic.id } == true
            guard ChatMessageSendFailurePolicy.shouldRestoreDraft(
                after: error, optimisticMessageIsPresent: isPresent
            ) else { return }
            let errorMessage = "Message was not sent: \(error.localizedDescription)"
            let draftKey = "session:\(sessionId)"
            var draft = StoredComposerDraft(text: draftContent, attachments: attachments, quotes: quotes, references: references)
            if restoresComposerOnFailure {
                if (error as? APIError)?.statusCode != 409, let id = UUID(uuidString: clientMessageID),
                   let fingerprint = retryPayload(endpoint: endpoint, content: content, attachments: attachments,
                                                  agentID: agentId, sessionID: sessionId,
                                                  selectedModel: selectedModel, reasoningEffort: reasoningEffort).fingerprint {
                    draft.retry = ChatComposerRetry(messageID: id, fingerprint: fingerprint)
                }
                let laterDraft = isCurrent ? currentComposerDraft : storedComposerDraft(for: draftKey)
                if let laterDraft { draft = draft.followed(by: laterDraft) }
            }
            if isCurrent {
                transcript.removeAll { $0.id == optimistic.id }
                if !steering {
                    isAwaitingAgentResponse = false
                    activeRunStatus = nil
                }
                if restoresComposerOnFailure {
                    restoreComposerDraft(content: draft.text, attachments: draft.attachments,
                                         quotes: draft.quotes, references: draft.references, retry: draft.retry)
                }
                sendErrorMessage = errorMessage
            } else {
                suspendedDeliveries[key]?.optimisticMessages.removeAll { $0.id == optimistic.id }
                if !steering { suspendedDeliveries[key]?.isAwaitingResponse = false }
                suspendedDeliveries[key]?.errorMessage = errorMessage
                if restoresComposerOnFailure {
                    storeComposerDraft(draft, for: draftKey)
                }
            }
        }
    }

    private func retryPayload(
        endpoint: String, content: String, attachments: [ChatComposerAttachment], agentID: String, sessionID: String,
        selectedModel: String?, reasoningEffort: String?
    ) -> ChatComposerRetry.Payload {
        .init(endpoint: endpoint, agentID: agentID, sessionID: sessionID, content: content, attachments: attachments.map {
            .init(name: $0.uploadName, mimeType: $0.uploadMIMEType, digest: Data(SHA256.hash(data: $0.uploadData)))
        }, selectedModel: selectedModel, reasoningEffort: reasoningEffort)
    }

    private func reusableMessageID(
        _ retry: ChatComposerRetry?, content: String, attachments: [ChatComposerAttachment], agentID: String,
        sessionID: String, selectedModel: String?, reasoningEffort: String?
    ) -> UUID? {
        guard let retry, retryPayload(endpoint: apiClient.endpoint.cacheNamespace, content: content, attachments: attachments,
                                      agentID: agentID, sessionID: sessionID, selectedModel: selectedModel,
                                      reasoningEffort: reasoningEffort).fingerprint == retry.fingerprint else { return nil }
        return retry.messageID
    }

    func deliveryKey(agentId: String, sessionId: String) -> String {
        "\(agentId):\(sessionId)"
    }

    func acknowledgeSteeringSubmission(_ message: ChatMessage, agentId: String, sessionId: String) {
        let key = deliveryKey(agentId: agentId, sessionId: sessionId)
        guard message.role == .user, steeringSubmissions[key] == "optimistic-user-\(message.id)" else { return }
        steeringSubmissions[key] = nil
        if isCurrentSession(agentId: agentId, sessionId: sessionId) {
            Task { @MainActor in
                guard isCurrentSession(agentId: agentId, sessionId: sessionId) else { return }
                await sendNextQueuedMessageIfReady()
            }
        }
    }

    func handleBackgroundStreamUpdate(_ update: ChatStreamUpdate, agentId: String, sessionId: String) {
        let key = deliveryKey(agentId: agentId, sessionId: sessionId)
        guard suspendedDeliveries[key] != nil else { return }
        if update.kind == .sessionReady || update.kind == .heartbeat || update.kind == .sessionError {
            refreshBackgroundDelivery(agentId: agentId, sessionId: sessionId)
        }
        if update.kind == .sessionEvent { suspendedDeliveries[key]?.revision &+= 1 }
        if let message = update.message, message.role == .user {
            suspendedDeliveries[key]?.optimisticMessages.removeAll { $0.id == "optimistic-user-\(message.id)" }
            acknowledgeSteeringSubmission(message, agentId: agentId, sessionId: sessionId)
        }
        if let status = update.streamEvent?.runStatus {
            if status.stage == .paused { refreshBackgroundDelivery(agentId: agentId, sessionId: sessionId) }
            suspendedDeliveries[key]?.isAwaitingResponse = status.stage.isWorking || status.stage == .paused
        }
        if update.streamEvent?.inputRequest != nil {
            suspendedDeliveries[key]?.isAwaitingResponse = true
        }
        drainBackgroundQueue(agentId: agentId, sessionId: sessionId)
    }

    private func refreshBackgroundDelivery(agentId: String, sessionId: String) {
        let key = deliveryKey(agentId: agentId, sessionId: sessionId)
        guard backgroundHydrations[key] == nil, let revision = suspendedDeliveries[key]?.revision else { return }
        let requestID = UUID()
        backgroundHydrationIDs[key] = requestID
        backgroundHydrations[key] = Task { @MainActor in
            defer {
                if backgroundHydrationIDs[key] == requestID {
                    backgroundHydrationIDs[key] = nil
                    backgroundHydrations[key] = nil
                }
            }
            guard let detail = try? await apiClient.fetchAgentSession(agentId: agentId, sessionId: sessionId, eventLimit: 64),
                  !Task.isCancelled, suspendedDeliveries[key]?.revision == revision else { return }
            if let status = detail.latestRunStatus {
                var blocked = status.stage.isWorking || detail.pendingInputRequest != nil
                if status.stage == .paused {
                    guard let approvals = try? await apiClient.fetchPendingToolApprovals(),
                          !Task.isCancelled, suspendedDeliveries[key]?.revision == revision else { return }
                    blocked = blocked || approvals.contains {
                        $0.status == "pending" && ($0.displaySessionId == sessionId || $0.sessionId == sessionId)
                            && ($0.agentId == nil || $0.agentId == agentId)
                    }
                }
                suspendedDeliveries[key]?.isAwaitingResponse = blocked
            }
            let persistedIDs = Set(detail.messages.filter { $0.role == .user }.map { "optimistic-user-\($0.id)" })
            suspendedDeliveries[key]?.optimisticMessages.removeAll { persistedIDs.contains($0.id) }
            drainBackgroundQueue(agentId: agentId, sessionId: sessionId)
        }
    }

    private func drainBackgroundQueue(agentId: String, sessionId: String) {
        let key = deliveryKey(agentId: agentId, sessionId: sessionId)
        guard var delivery = suspendedDeliveries[key], steeringSubmissions[key] == nil, !delivery.isSending else { return }
        if delivery.queue.isEmpty {
            if let (manager, task) = backgroundStreams.removeValue(forKey: key) {
                task.cancel()
                Task { await manager?.disconnect() }
            }
            return
        }
        guard !delivery.isAwaitingResponse, let message = delivery.queue.dequeue() else { return }
        let content = wireMessageContent(message.content, quotes: message.quotes,
                                         attachments: message.attachments, references: message.references)
        let retryID = reusableMessageID(message.retry, content: content, attachments: message.attachments, agentID: agentId,
                                        sessionID: sessionId, selectedModel: delivery.selectedModel, reasoningEffort: delivery.reasoningEffort)
        let optimistic = ChatMessage(
            id: "optimistic-user-\((retryID ?? UUID()).uuidString)", role: .user,
            segments: (content.isEmpty ? [] : [ChatMessageSegment(kind: .text, text: content)])
                + message.attachments.map { ChatMessageSegment(kind: .attachment, attachment: $0.messageAttachment) }
        )
        delivery.isSending = true
        delivery.isAwaitingResponse = true
        delivery.optimisticMessages.append(optimistic)
        suspendedDeliveries[key] = delivery
        Task { @MainActor in
            await postMessage(
                content: content, draftContent: message.content, attachments: message.attachments,
                quotes: message.quotes, agentId: agentId, sessionId: sessionId, optimistic: optimistic,
                selectedModel: delivery.selectedModel, reasoningEffort: delivery.reasoningEffort, references: message.references,
                retrying: retryID != nil
            )
        }
    }

    func sendNextQueuedMessageIfReady() async {
        let steering = canSteerActiveRun
        guard !isWorkerSession, !hasSteeringSubmission,
              approvalModeAllowsSending,
              steering || (!isSending && !isAwaitingAgentResponse),
              !isStopping,
              !isDrainingQueuedMessages,
              approvalRefreshTask == nil,
              activeInputRequest == nil,
              pendingToolApproval == nil,
              let agent = selectedAgent,
              let message = messageQueue.dequeue() else {
            return
        }

        isDrainingQueuedMessages = true
        queuedMessages = messageQueue.messages
        sendMessageImmediately(
            content: message.content,
            attachments: message.attachments,
            quotes: message.quotes,
            agent: agent, clearsComposer: false, references: message.references, steering: steering, retry: message.retry
        )
        isDrainingQueuedMessages = false
    }
}
