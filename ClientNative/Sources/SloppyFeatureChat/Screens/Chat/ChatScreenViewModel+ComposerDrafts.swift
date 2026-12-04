import Foundation
import Observation
import SloppyClientCore
import SloppyClientUI
import SwiftUI
import UniformTypeIdentifiers

private struct PersistedComposerText: Codable {
    let text: String
    let references: [ChatComposerReference]
}

extension ChatScreenViewModel {
    public var canReuseNewChatDraft: Bool {
        selectedSessionId == nil && pendingSessionSummary == nil && transcript.isEmpty && !isSending
    }

    public func prepareNewProjectChat(
        _ request: ChatNavigationRequest,
        preservingDraftFrom source: ChatScreenViewModel?
    ) {
        if let source, source.sessionEndpoint == sessionEndpoint {
            pendingProjectDraft = source.currentComposerDraft
        } else {
            pendingProjectDraft = nil
        }
        applyNavigationRequest(request)
    }

    func syncComposerDraft(
        toSessionId sessionId: String?,
        projectId: String?,
        taskId: String?,
        agentId: String?
    ) {
        let nextKey = composerDraftKey(
            sessionId: sessionId,
            projectId: projectId,
            taskId: taskId,
            agentId: agentId
        )
        // Cache/network bootstrap may resolve the same context more than once.
        // The live composer (including selection) is authoritative until we leave it.
        if activeComposerDraftKey != nextKey {
#if os(macOS)
            quoteAnnotationPresenter.close()
#endif
            if let id = editingComposerQuoteID { finishComposerQuoteEditing(id: id) }
            var unboundDraft = activeComposerDraftKey == nil ? currentComposerDraft : nil
            unboundDraft?.quotes.removeAll { quote in pendingComposerQuotes.contains { $0.id == quote.id } }
            saveActiveComposerDraft()
            activeComposerDraftKey = nextKey
            var storedDraft = storedComposerDraft(for: nextKey)
            if sessionId == nil, agentId != nil {
                let provisionalKey = composerDraftKey(sessionId: nil, projectId: projectId, taskId: taskId, agentId: "none")
                if provisionalKey != nextKey, let provisional = storedComposerDraft(for: provisionalKey) {
                    storedDraft = storedDraft?.followed(by: provisional) ?? provisional
                    storeComposerDraft(nil, for: provisionalKey)
                }
            }
            if let incoming = pendingProjectDraft {
                storedDraft = storedDraft ?? incoming
            } else if let incoming = unboundDraft {
                storedDraft = storedDraft?.followed(by: incoming) ?? incoming
            }
            pendingProjectDraft = nil
            isRestoringComposerDraft = true
            composerDraft.text = storedDraft?.text ?? ""
            composerDraft.references = storedDraft?.references ?? []
            composerAttachments = storedDraft?.attachments ?? []
            composerQuotes = storedDraft?.quotes ?? []
            isRestoringComposerDraft = false
            persistActiveComposerText()
            if sessionId == nil, let agentId,
               let delivery = suspendedDeliveries.removeValue(forKey: deliveryKey(agentId: agentId, sessionId: nextKey)) {
                messageQueue = delivery.queue
                queuedMessages = delivery.queue.messages
                isSending = delivery.isSending
                isAwaitingAgentResponse = delivery.isAwaitingResponse
                sendErrorMessage = delivery.errorMessage
                for message in delivery.optimisticMessages { transcript.upsert(message) }
            }
        }
        if !pendingComposerQuotes.isEmpty {
            composerQuotes.append(contentsOf: pendingComposerQuotes)
            pendingComposerQuotes = []
            saveActiveComposerDraft()
        }
    }

    func saveActiveComposerDraft() {
        guard let activeComposerDraftKey else { return }
        if composerDraft.text.isEmpty && composerAttachments.isEmpty && composerQuotes.isEmpty {
            composerDraftsByKey.removeValue(forKey: activeComposerDraftKey)
        } else {
            composerDraftsByKey[activeComposerDraftKey] = currentComposerDraft
        }
    }

    var currentComposerDraft: StoredComposerDraft {
        StoredComposerDraft(text: composerDraft.text, attachments: composerAttachments,
                            quotes: composerQuotes, references: composerDraft.references)
    }

    func storedComposerDraft(for key: String) -> StoredComposerDraft? {
        let local = composerDraftsByKey[key]
        let text = UserDefaults.standard.data(forKey: composerTextStorageKey(key))
            .flatMap { try? JSONDecoder().decode(PersistedComposerText.self, from: $0) }
        guard local != nil || text != nil else { return nil }
        return StoredComposerDraft(text: text?.text ?? "", attachments: local?.attachments ?? [],
                                   quotes: local?.quotes ?? [], references: text?.references ?? [])
    }

    func storeComposerDraft(_ draft: StoredComposerDraft?, for key: String) {
        composerDraftsByKey[key] = draft
        persistComposerText(draft, for: key)
    }

    func persistActiveComposerText() {
        guard !isRestoringComposerDraft, let activeComposerDraftKey else { return }
        persistComposerText(currentComposerDraft, for: activeComposerDraftKey)
    }

    private func persistComposerText(_ draft: StoredComposerDraft?, for key: String) {
        let storageKey = composerTextStorageKey(key)
        if let draft, !draft.text.isEmpty,
           let data = try? JSONEncoder().encode(PersistedComposerText(text: draft.text, references: draft.references)) {
            UserDefaults.standard.set(data, forKey: storageKey)
        } else {
            UserDefaults.standard.removeObject(forKey: storageKey)
        }
    }

    private func composerTextStorageKey(_ key: String) -> String {
        let scope = apiClient.endpoint.cacheNamespace
        return "sloppy.composer.text.\(scope.utf8.count):\(scope).\(key)"
    }

    func clearActiveComposerDraft() {
#if os(macOS)
        quoteAnnotationPresenter.close()
#endif
        editingComposerQuoteID = nil
        composerDraft.text = ""
        composerDraft.references = []
        composerAttachments = []
        composerQuotes = []
        if let activeComposerDraftKey { storeComposerDraft(nil, for: activeComposerDraftKey) }
    }

    func restoreComposerDraft(
        content: String,
        attachments: [ChatComposerAttachment],
        quotes: [ChatComposerQuote],
        references: [ChatComposerReference] = []
    ) {
        composerDraft.text = content
        composerDraft.references = references
        composerAttachments = attachments
        composerQuotes = quotes
        saveActiveComposerDraft()
    }

    private func composerDraftKey(
        sessionId: String?,
        projectId: String?,
        taskId: String?,
        agentId: String?
    ) -> String {
        if let sessionId, !sessionId.isEmpty {
            return "session:\(sessionId)"
        }

        let resolvedAgentId = agentId ?? selectedAgent?.id ?? "none"
        if let workspaceContext {
            return "workspace-draft:\(workspaceContext.id):\(resolvedAgentId)"
        }
        return "draft:\(resolvedAgentId):\(projectId ?? "-"):\(taskId ?? "-")"
    }
}
