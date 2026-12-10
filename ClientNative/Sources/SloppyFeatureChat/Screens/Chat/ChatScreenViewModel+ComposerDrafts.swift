import Foundation
import CryptoKit
import OSLog
import Observation
import SloppyClientCore
import SloppyClientUI
import SwiftUI
import UniformTypeIdentifiers

private let composerDraftLogger = Logger(subsystem: "SloppyClient", category: "ComposerDrafts")

private struct PersistedComposerText: Codable {
    let text: String
    let references: [ChatComposerReference]
    var retry: ChatComposerRetry?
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
            composerDraftsByKey[nextKey] = storedDraft
            var mergedProvisionalKey: String?
            if sessionId == nil, agentId != nil {
                let provisionalKey = composerDraftKey(sessionId: nil, projectId: projectId, taskId: taskId, agentId: "none")
                if provisionalKey != nextKey, let provisional = storedComposerDraft(for: provisionalKey) {
                    storedDraft = storedDraft?.followed(by: provisional) ?? provisional
                    mergedProvisionalKey = provisionalKey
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
            composerRetry = storedDraft?.retry
            composerAttachments = storedDraft?.attachments ?? []
            composerQuotes = storedDraft?.quotes ?? []
            isRestoringComposerDraft = false
            persistActiveComposerText()
            saveActiveComposerDraft()
            if let mergedProvisionalKey, !unsavedComposerContentKeys.contains(nextKey) {
                storeComposerDraft(nil, for: mergedProvisionalKey)
            }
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
        let draft = currentComposerDraft
        persistComposerContent(draft, for: activeComposerDraftKey)
    }

    var currentComposerDraft: StoredComposerDraft {
        StoredComposerDraft(text: composerDraft.text, attachments: composerAttachments,
                            quotes: composerQuotes, references: composerDraft.references, retry: composerRetry)
    }

    func storedComposerDraft(for key: String) -> StoredComposerDraft? {
        let text = UserDefaults.standard.data(forKey: composerTextStorageKey(key))
            .flatMap { try? JSONDecoder().decode(PersistedComposerText.self, from: $0) }
        let attachments: [ChatComposerAttachment]
        let quotes: [ChatComposerQuote]
        if unsavedComposerContentKeys.contains(key) {
            attachments = composerDraftsByKey[key]?.attachments ?? []
            quotes = composerDraftsByKey[key]?.quotes ?? []
        } else {
            attachments = readComposerContent(key, extension: "attachments") ?? []
            quotes = readComposerContent(key, extension: "quotes") ?? []
        }
        guard text != nil || !attachments.isEmpty || !quotes.isEmpty else { return nil }
        return StoredComposerDraft(text: text?.text ?? "", attachments: attachments,
                                   quotes: quotes, references: text?.references ?? [], retry: text?.retry)
    }

    func storeComposerDraft(_ draft: StoredComposerDraft?, for key: String) {
        persistComposerText(draft, for: key)
        persistComposerContent(draft, for: key, force: true)
    }

    // Keep attachment bytes out of preferences and avoid rewriting them during text or quote edits.
    private func persistComposerContent(_ draft: StoredComposerDraft?, for key: String, force: Bool = false) {
        let previous = composerDraftsByKey[key]
        let shouldRewrite = force || unsavedComposerContentKeys.contains(key)
        let attachments = draft?.attachments ?? []
        let quotes = draft?.quotes ?? []
        do {
            if shouldRewrite || attachments != (previous?.attachments ?? []) {
                try writeComposerContent(attachments, key: key, extension: "attachments")
            }
            if shouldRewrite || quotes != (previous?.quotes ?? []) {
                try writeComposerContent(quotes, key: key, extension: "quotes")
            }
            unsavedComposerContentKeys.remove(key)
        } catch {
            unsavedComposerContentKeys.insert(key)
            composerDraftLogger.error("Could not save chat draft content: \(error.localizedDescription, privacy: .private)")
        }
        composerDraftsByKey[key] = attachments.isEmpty && quotes.isEmpty ? nil : draft
    }

    private func readComposerContent<Value: Decodable>(_ key: String, extension suffix: String) -> Value? {
        let file = composerContentURL(key, extension: suffix)
        do {
            return try PropertyListDecoder().decode(Value.self, from: Data(contentsOf: file))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        } catch {
            composerDraftLogger.error("Could not read chat draft content: \(error.localizedDescription, privacy: .private)")
            return nil
        }
    }

    private func writeComposerContent<Value: Encodable>(_ values: [Value], key: String, extension suffix: String) throws {
        let file = composerContentURL(key, extension: suffix)
        if values.isEmpty {
            do { try FileManager.default.removeItem(at: file) }
            catch let error as CocoaError where error.code == .fileNoSuchFile { return }
        } else {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            try encoder.encode(values).write(to: file, options: .atomic)
        }
    }

    private func composerContentURL(_ key: String, extension suffix: String) -> URL {
        let digest = SHA256.hash(data: Data(composerTextStorageKey(key).utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return URL.applicationSupportDirectory.appending(path: "Sloppy/ComposerDrafts", directoryHint: .isDirectory)
            .appendingPathComponent(name).appendingPathExtension(suffix)
    }

    func persistActiveComposerText() {
        guard !isRestoringComposerDraft, let activeComposerDraftKey else { return }
        persistComposerText(currentComposerDraft, for: activeComposerDraftKey)
    }

    private func persistComposerText(_ draft: StoredComposerDraft?, for key: String) {
        let storageKey = composerTextStorageKey(key)
        if let draft, !draft.text.isEmpty || draft.retry != nil,
           let data = try? JSONEncoder().encode(PersistedComposerText(text: draft.text, references: draft.references, retry: draft.retry)) {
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
        composerRetry = nil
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
        references: [ChatComposerReference] = [],
        retry: ChatComposerRetry? = nil
    ) {
        composerRetry = retry
        composerDraft.text = content
        composerDraft.references = references
        composerAttachments = attachments
        composerQuotes = quotes
        persistActiveComposerText()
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
