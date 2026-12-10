import Foundation
import SloppyClientCore
import Testing
@testable import SloppyFeatureChat

@Suite("Chat delivery reliability", .serialized)
@MainActor
struct ChatDeliveryReliabilityTests {
    @Test("sending a message requests a jump to the latest transcript entry")
    func sendingMessageRequestsTranscriptScroll() async throws {
        let fixture = try await DeliveryFixture.make()
        defer { fixture.finish() }
        let model = fixture.model
        let initialRequest = model.transcriptScrollToEndRequest

        #expect(!model.sendMessage(content: ""))
        #expect(model.transcriptScrollToEndRequest == initialRequest)

        #expect(model.sendMessage(content: "Read the project"))
        #expect(model.transcript.messages.last?.role == .user)
        #expect(model.transcriptScrollToEndRequest == initialRequest + 1)
        try await fixture.wait { !fixture.server.posts.isEmpty }
    }

    @Test("streamed response blocks alternate with tool batches in arrival order")
    func chronologicalResponseBlocks() async throws {
        let fixture = try await DeliveryFixture.make()
        defer { fixture.finish() }
        func event(_ message: ChatMessage) {
            fixture.model.handleStreamUpdate(.init(kind: .sessionEvent, cursor: 0, message: message), agentId: "agent", sessionId: "one")
        }
        func delta(_ text: String) {
            fixture.model.handleStreamUpdate(.init(kind: .sessionDelta, cursor: 0, messageText: text), agentId: "agent", sessionId: "one")
        }
        event(.init(id: "tool-1", role: .system, segments: [.init(kind: .toolCall, title: "read")]))
        delta("First response")
        event(.init(id: "response-1", role: .assistant, segments: [.init(kind: .text, text: "First response")]))
        event(.init(id: "tool-2", role: .system, segments: [.init(kind: .toolCall, title: "write")]))
        delta("Second response")
        // A repeated persisted message must not consume the next response's placeholder.
        event(.init(id: "response-1", role: .assistant, segments: [.init(kind: .text, text: "First response")]))
        event(.init(id: "response-2", role: .assistant, segments: [.init(kind: .text, text: "Second response")]))
        event(.init(id: "tool-3", role: .system, segments: [.init(kind: .toolCall, title: "test")]))
        #expect(fixture.model.transcript.messages.map(\.id) == ["tool-1", "response-1", "tool-2", "response-2", "tool-3"])
        #expect(fixture.model.transcript.entries.map(\.id) == [
            "system-group:tool-1", "message:response-1", "system-group:tool-2", "message:response-2", "system-group:tool-3",
        ])
        #expect(fixture.model.isAwaitingAgentResponse)
    }

    @Test("history loads while the live connection is still pending")
    func historyDoesNotWaitForTheLiveStream() async throws {
        let gate = DeliveryStreamGate()
        let fixture = try await DeliveryFixture.make(streamGate: gate)
        defer {
            fixture.finish()
            Task { await gate.release() }
        }
        fixture.server.historyMessages = [.init(id: "saved-message", role: .assistant,
            segments: [.init(kind: .text, text: "Already saved in this chat")])]
        fixture.model.pickSession(.init(id: "two", agentId: "agent", title: "Two"))
        try await fixture.wait { fixture.model.transcript.messages.contains { $0.id == "saved-message" } }
        #expect(await gate.isWaiting)
        #expect(!fixture.model.isLoadingTranscript)
        #expect(fixture.model.transcriptLoadError == nil)
        await gate.release()
    }

    @Test("new drafts load the server default without changing existing chats", arguments: [ChatApprovalMode.approveForMe, .fullAccess])
    func newDraftUsesServerApprovalDefault(mode: ChatApprovalMode) async throws {
        let fixture = try await DeliveryFixture.make()
        defer { fixture.finish() }
        fixture.server.defaultApprovalMode = mode.rawValue
        fixture.model.startNewMessage(agentID: "agent")
        try await fixture.wait { !fixture.model.isLoadingApprovalMode }
        #expect(fixture.model.selectedSessionId == nil)
        #expect(fixture.model.selectedApprovalMode == mode)
        #expect(!fixture.model.hasDraftApprovalModeOverride)
        #expect(fixture.server.approvalMode(sessionId: "one") == "ask_for_approval")
    }

    @Test("a draft can override the server default before its first turn", arguments: [ChatApprovalMode.askForApproval, .fullAccess])
    func draftOverridesServerApprovalDefault(mode: ChatApprovalMode) async throws {
        let fixture = try await DeliveryFixture.make()
        defer { fixture.finish() }
        fixture.server.defaultApprovalMode = "approve_for_me"
        fixture.model.startNewMessage(agentID: "agent")
        try await fixture.wait { !fixture.model.isLoadingApprovalMode }
        fixture.model.selectApprovalMode(mode)
        #expect(fixture.model.hasDraftApprovalModeOverride)
        #expect(fixture.model.sendMessage(content: "Read the project"))
        try await fixture.wait { fixture.server.creationCount == 1 }
        fixture.server.releaseCreation()
        try await fixture.wait { !fixture.server.posts.isEmpty }
        #expect(fixture.server.approvalMode(sessionId: "created") == mode.rawValue)
        #expect(fixture.server.defaultApprovalMode == "approve_for_me")
    }

    @Test("returning to a chat waits for its in-flight approval mode save")
    func approvalSaveDuringNavigation() async throws {
        let fixture = try await DeliveryFixture.make()
        defer { fixture.finish() }
        fixture.server.holdsApprovalPolicySaves = true
        fixture.model.selectApprovalMode(.approveForMe)
        try await fixture.wait { fixture.server.heldApprovalPolicySaveCount == 1 }
        fixture.model.selectSession("two")
        fixture.model.selectSession("one")
        #expect(fixture.model.isLoadingApprovalMode)
        fixture.server.releaseApprovalPolicySaves()
        try await fixture.wait { !fixture.model.isLoadingApprovalMode }
        #expect(fixture.model.selectedApprovalMode == .approveForMe)
        #expect(fixture.server.approvalMode(sessionId: "one") == "approve_for_me")
    }

    @Test("approval mode persists per chat and is restored when switching chats")
    func chatApprovalModeSelection() async throws {
        let fixture = try await DeliveryFixture.make()
        defer { fixture.finish() }
        fixture.model.selectApprovalMode(.approveForMe)
        try await fixture.wait { !fixture.model.isSavingApprovalMode }
        #expect(fixture.model.selectedApprovalMode == .approveForMe)
        #expect(fixture.server.approvalMode(sessionId: "one") == "approve_for_me")
        fixture.model.selectSession("two")
        try await fixture.wait { !fixture.model.isLoadingApprovalMode }
        #expect(fixture.model.selectedApprovalMode == .askForApproval)
        fixture.model.selectSession("one")
        try await fixture.wait { !fixture.model.isLoadingApprovalMode }
        #expect(fixture.model.selectedApprovalMode == .approveForMe)
    }

    @Test("a failed mode save keeps the previous mode and prevents sending under a misleading policy")
    func failedChatApprovalModeSave() async throws {
        let fixture = try await DeliveryFixture.make()
        defer { fixture.finish() }
        fixture.server.approvalPolicyStatus = 503
        fixture.model.selectApprovalMode(.approveForMe)
        try await fixture.wait { !fixture.model.isSavingApprovalMode }
        #expect(fixture.model.selectedApprovalMode == .askForApproval)
        #expect(fixture.model.approvalModeErrorMessage != nil)
        #expect(!fixture.model.sendMessage(content: "must wait for policy"))
        #expect(fixture.server.posts.isEmpty)
        fixture.server.approvalPolicyStatus = 200
        fixture.model.reloadApprovalMode()
        try await fixture.wait { !fixture.model.isLoadingApprovalMode }
        #expect(fixture.model.approvalModeErrorMessage == nil)
    }

    @Test("renaming persists and updates the selected chat without losing its scope", arguments: [Optional<String>.none, .some("remote-instance")])
    func renameChat(instanceID: String?) async throws {
        let fixture = try await DeliveryFixture.make(kind: "long_chat")
        defer { fixture.finish() }
        var session = try #require(fixture.model.sessions.first)
        session.sourceInstanceID = instanceID
        fixture.model.sessions = [session]
        try await fixture.model.renameSession(session, title: "Morning report")
        #expect(fixture.model.sessions.count == 1)
        #expect(fixture.model.sessions.first?.sourceInstanceID == instanceID)
        #expect(fixture.model.activeSessionTitle == "Morning report")
        #expect(fixture.model.sessionCatalog.first { $0.id == "one" }?.title == "Morning report")
        #expect(fixture.model.selectedSessionId == "one")
        #expect(fixture.model.isLongChat)
        #expect(fixture.server.renamedTitle == "Morning report")
    }

    @Test("missing approval clears the stale card and refreshes a replacement")
    func missingApprovalRefreshesCard() async throws {
        let fixture = try await DeliveryFixture.make()
        defer { fixture.finish() }
        fixture.server.approvals = [.init(id: "old", status: "pending", agentId: "agent", sessionId: "one", tool: "runtime.exec", updatedAt: Date())]
        await fixture.model.refreshPendingToolApproval()
        #expect(fixture.model.pendingToolApproval?.id == "old")
        #expect(fixture.notifications.approvals.map(\.approvalId) == ["old"])
        fixture.server.approvals = [.init(id: "new", status: "pending", agentId: "agent", sessionId: "one", tool: "runtime.exec", updatedAt: Date())]
        fixture.model.resolvePendingToolApproval(approved: true)
        try await fixture.wait { !fixture.model.isResolvingToolApproval && fixture.model.pendingToolApproval?.id == "new" }
        #expect(fixture.model.toolApprovalErrorMessage == nil)
        #expect(fixture.notifications.dismissed.contains("old"))
        #expect(fixture.notifications.approvals.map(\.approvalId) == ["old", "new"])
    }

    @Test("approval expires while waiting without requiring another click")
    func approvalExpires() async throws {
        let fixture = try await DeliveryFixture.make()
        defer { fixture.finish() }
        fixture.server.approvals = [.init(id: "expiring", status: "pending", agentId: "agent", sessionId: "one", tool: "runtime.exec", updatedAt: Date(), expiresAt: Date().addingTimeInterval(0.2))]
        await fixture.model.refreshPendingToolApproval()
        #expect(fixture.model.pendingToolApproval?.id == "expiring")
        try await fixture.wait { fixture.model.pendingToolApproval == nil }
        #expect(fixture.notifications.dismissed.contains("expiring"))
        #expect(fixture.model.sessionActionStatus?.contains("expired") == true)
    }

    @Test("working chat and Conversation send steering in submission order", arguments: ["chat", "long_chat"])
    func steersWhileWorking(kind: String) async throws {
        let fixture = try await DeliveryFixture.make(kind: kind)
        defer { fixture.finish() }
        #expect(fixture.model.isLongChat == (kind == "long_chat"))
        fixture.model.sendMessage(content: "first")
        try await fixture.wait { fixture.server.posts.count == 1 }

        fixture.model.sendMessage(content: "second")
        #expect(fixture.model.queuedMessages.map(\.content) == ["second"])
        fixture.model.handleRunStatus(.init(stage: .searching, label: "Executing tool"), sessionId: "one")
        try await fixture.wait { fixture.server.posts.count == 2 }
        fixture.model.sendMessage(content: "cancelled")
        fixture.model.sendMessage(content: "third")
        let cancelled = try #require(fixture.model.queuedMessages.first { $0.content == "cancelled" })
        fixture.model.cancelQueuedMessage(id: cancelled.id)
        fixture.model.composerDraft.text = "unsent draft"
        #expect(fixture.model.queuedMessages.map(\.content) == ["third"])
        #expect(fixture.model.willQueueMessage)
        #expect(!fixture.model.isStopping)

        let secondID = try #require(fixture.server.posts[1].payload["clientMessageId"] as? String)
        fixture.model.handleStreamUpdate(.init(kind: .sessionEvent, cursor: 1, message: .init(
            id: secondID, role: .user, segments: [.init(kind: .text, text: "second")]
        )), agentId: "agent", sessionId: "one")
        try await fixture.wait { fixture.server.posts.count == 3 }
        fixture.server.releasePost(1, stage: nil)
        #expect(fixture.model.isSending)
        #expect(fixture.model.isAwaitingAgentResponse)
        #expect(fixture.model.activeRunStatus?.stage == .searching)
        #expect(fixture.model.queuedMessages.isEmpty)
        #expect(fixture.server.posts.map { $0.payload["content"] as? String } == ["first", "second", "third"])
        #expect(fixture.server.interruptCount == 0)
        #expect(fixture.model.composerDraft.text == "unsent draft")
    }

    @Test("background queue waits for the active turn to finish")
    func backgroundWaitsForCompletion() async throws {
        let fixture = try await DeliveryFixture.make()
        defer { fixture.finish() }
        fixture.model.sendMessage(content: "first")
        try await fixture.wait { fixture.server.posts.count == 1 }
        fixture.model.sendMessage(content: "second")
        fixture.model.pickSession(.init(id: "two", agentId: "agent", title: "Two"))
        try await fixture.wait { fixture.model.selectedSessionId == "two" && !fixture.model.isLoadingTranscript }
        fixture.server.historyStage = "thinking"
        fixture.server.releasePost(0, stage: "thinking")
        try await fixture.wait { fixture.model.suspendedDeliveries["agent:one"]?.isSending == false }
        #expect(fixture.server.posts.count == 1)
        fixture.stream.yield(.init(kind: .sessionEvent, cursor: 1, streamEvent: .init(
            id: "background-done", type: .runStatus, runStatus: .init(stage: .done, label: "Done")
        )))
        try await fixture.wait { fixture.server.posts.count == 2 }
        #expect(fixture.server.posts[1].path.contains("/sessions/one/messages"))
        #expect(fixture.server.interruptCount == 0)
        #expect(fixture.model.selectedSessionId == "two")
    }

    @Test("a rejected steering send restores its text without clearing the active run or a later draft")
    func rejectedSteeringPreservesRunAndDraft() async throws {
        let fixture = try await DeliveryFixture.make()
        defer { fixture.finish() }
        fixture.model.handleRunStatus(.init(stage: .searching, label: "Executing tool"), sessionId: "one")
        #expect(fixture.model.sendMessage(content: "steer"))
        try await fixture.wait { fixture.server.posts.count == 1 }
        fixture.model.composerDraft.text = "later draft"
        fixture.server.posts[0].request.respond("{}", status: 503)
        try await fixture.wait { fixture.model.sendErrorMessage != nil }
        #expect(fixture.model.composerDraft.text == "steer\n\nlater draft")
        #expect(fixture.model.activeRunStatus?.stage == .searching)
        #expect(fixture.model.isAwaitingAgentResponse)
        #expect(!fixture.model.hasSteeringSubmission)
    }

    @Test("closing a detached chat preserves delivery and its queued messages")
    func detachedChatDeliverySurvivesClose() async throws {
        let fixture = try await DeliveryFixture.make()
        defer { fixture.finish() }
        fixture.model.sendMessage(content: "first")
        try await fixture.wait { fixture.server.posts.count == 1 }
        fixture.model.sendMessage(content: "second")

        fixture.model.closeSession()
        #expect(fixture.model.selectedAgent == nil)
        #expect(fixture.model.selectedSessionId == nil)
        #expect(fixture.model.activeProjectIdForWorkspacePanel == nil)

        fixture.server.releasePost(0)
        try await fixture.wait { fixture.server.posts.count == 2 }
        #expect(fixture.server.posts.map { $0.payload["content"] as? String } == ["first", "second"])
        #expect(fixture.server.posts.allSatisfy { $0.path.contains("/sessions/one/messages") })
        #expect(fixture.model.messages.isEmpty)
    }

    @Test("new detached chat creates a draft for its exact agent without an inherited project")
    func detachedNewChatClearsContext() async throws {
        let fixture = try await DeliveryFixture.make()
        defer { fixture.finish() }
        fixture.model.pickProject(.init(id: "project", name: "Project"))
        #expect(fixture.model.activeProjectIdForWorkspacePanel == "project")
        fixture.model.closeSession()
        fixture.model.startNewMessage(agentID: "agent")
        #expect(fixture.model.selectedAgent?.id == "agent")
        #expect(fixture.model.selectedSessionId == nil)
        #expect(fixture.model.activeProjectIdForWorkspacePanel == nil)
        let selectedAgent = fixture.model.selectedAgent?.id
        fixture.model.startNewMessage(agentID: "missing-agent")
        #expect(fixture.model.selectedAgent?.id == selectedAgent)
    }

    @Test("an unrelated old user event cannot remove a new submission")
    func unrelatedAcknowledgement() async throws {
        let fixture = try await DeliveryFixture.make()
        defer { fixture.finish() }
        fixture.model.sendMessage(content: "new submission")
        try await fixture.wait { fixture.server.posts.count == 1 }
        let optimisticID = try #require(fixture.model.transcript.optimisticMessages.first?.id)
        fixture.model.handleStreamUpdate(ChatStreamUpdate(
            kind: .sessionEvent, cursor: 1,
            message: ChatMessage(id: "old-message", role: .user, segments: [.init(kind: .text, text: "old")])
        ), agentId: "agent", sessionId: "one")
        #expect(fixture.model.transcript.optimisticMessages.map(\.id) == [optimisticID])
        let clientID = String(optimisticID.dropFirst("optimistic-user-".count))
        #expect(fixture.server.posts.first?.payload["clientMessageId"] as? String == clientID)
        fixture.model.handleStreamUpdate(ChatStreamUpdate(
            kind: .sessionEvent, cursor: 2,
            message: ChatMessage(id: clientID, role: .user, segments: [.init(kind: .text, text: "new submission")])
        ), agentId: "agent", sessionId: "one")
        #expect(fixture.model.transcript.optimisticMessages.isEmpty)
        #expect(fixture.model.transcript.messages.contains { $0.id == "old-message" })
    }

    @Test("done before POST response still drains the queue and preserves the composer")
    func completionBeforePost() async throws {
        let fixture = try await DeliveryFixture.make()
        defer { fixture.finish() }
        fixture.model.sendMessage(content: "first")
        try await fixture.wait { fixture.server.posts.count == 1 }
        fixture.model.sendMessage(content: "second")
        fixture.model.composerDraft.text = "unsent draft"
        fixture.done(sessionId: "one", cursor: 1)
        await Task.yield()
        #expect(fixture.server.posts.count == 1)
        fixture.server.releasePost(0)
        try await fixture.wait { fixture.server.posts.count == 2 }
        #expect(fixture.server.posts.map { $0.payload["content"] as? String } == ["first", "second"])
        #expect(fixture.model.composerDraft.text == "unsent draft")
        #expect(fixture.model.queuedMessages.isEmpty)
    }

    @Test("switching chats keeps queued sends in their original chat")
    func backgroundQueue() async throws {
        let fixture = try await DeliveryFixture.make()
        defer { fixture.finish() }
        fixture.model.sendMessage(content: "first")
        try await fixture.wait { fixture.server.posts.count == 1 }
        fixture.model.sendMessage(content: "second")
        fixture.model.pickSession(.init(id: "two", agentId: "agent", title: "Two"))
        try await fixture.wait { fixture.model.selectedSessionId == "two" && !fixture.model.isLoadingTranscript }
        fixture.model.composerDraft.text = "other chat draft"
        fixture.server.releasePost(0)
        try await fixture.wait { fixture.server.posts.count == 2 }
        #expect(fixture.server.posts[1].path.contains("/sessions/one/messages"))
        #expect(fixture.model.selectedSessionId == "two")
        #expect(!fixture.model.isSending)
        #expect(fixture.model.composerDraft.text == "other chat draft")
        #expect(!fixture.model.transcript.messages.contains { $0.textContent == "second" })
    }

    @Test("queued delivery survives the screen releasing its view model")
    func deliverySurvivesScreenRelease() async throws {
        var fixture: DeliveryFixture? = try await DeliveryFixture.make()
        let server = try #require(fixture?.server)
        let stream = try #require(fixture?.stream)
        let settings = try #require(fixture?.settings)
        let previous = try #require(fixture?.previousSettings)
        weak var model = fixture?.model
        defer {
            server.releaseAll()
            stream.finish()
            settings.lastAgentId = previous.0
            settings.lastProjectId = previous.1
            settings.lastSessionId = previous.2
        }
        fixture?.model.handleStreamUpdate(.init(kind: .sessionEvent, cursor: 1, streamEvent: .init(
            id: "working-before-open", type: .runStatus, runStatus: .init(stage: .thinking, label: "Thinking")
        )), agentId: "agent", sessionId: "one")
        fixture?.model.sendMessage(content: "send after background run")
        try await fixture?.wait { fixture?.model.isStopping == false }
        fixture = nil
        stream.yield(.init(kind: .sessionEvent, cursor: 2, streamEvent: .init(
            id: "background-done", type: .runStatus, runStatus: .init(stage: .done, label: "Done")
        )))
        for _ in 0..<300 {
            if server.posts.count == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(server.posts.count == 1)
        #expect(model != nil)
        #expect(server.posts.first?.payload["content"] as? String == "send after background run")
    }

    @Test("navigation during first-session creation preserves queued submissions")
    func navigationDuringCreation() async throws {
        let fixture = try await DeliveryFixture.make()
        defer { fixture.finish() }
        fixture.model.pickPersonal()
        try await fixture.wait { !fixture.model.isLoadingApprovalMode }
        #expect(fixture.model.sendMessage(content: "first new chat message"))
        try await fixture.wait { fixture.server.creationCount == 1 }
        fixture.model.sendMessage(content: "second new chat message")
        fixture.model.pickSession(.init(id: "two", agentId: "agent", title: "Two"))
        try await fixture.wait { fixture.model.selectedSessionId == "two" && !fixture.model.isLoadingTranscript }
        fixture.model.composerDraft.text = "draft in another chat"
        fixture.server.releaseCreation()
        try await fixture.wait { fixture.server.posts.count == 1 }
        fixture.server.releasePost(0)
        try await fixture.wait { fixture.server.posts.count == 2 }
        #expect(fixture.server.posts.allSatisfy { $0.path.contains("/sessions/created/messages") })
        #expect(fixture.model.selectedSessionId == "two")
        #expect(fixture.model.composerDraft.text == "draft in another chat")
    }

    @Test("sending to an existing chat does not rewrite its saved approval policy")
    func sendingUsesSavedApprovalPolicy() async throws {
        let fixture = try await DeliveryFixture.make()
        defer { fixture.finish() }
        try await fixture.wait { !fixture.model.isLoadingApprovalMode }
        fixture.server.approvalPolicyStatus = 503

        #expect(fixture.model.sendMessage(content: "send under the saved policy"))
        try await fixture.wait { fixture.server.posts.count == 1 }
        fixture.server.releasePost(0)
        try await fixture.wait { !fixture.model.isSending }
        #expect(fixture.model.sendErrorMessage == nil)
    }

    @Test("a rejected message restores its text with a diagnostic and keeps later typing")
    func rejectedPostKeepsBothDrafts() async throws {
        let fixture = try await DeliveryFixture.make()
        defer { fixture.finish() }
        #expect(fixture.model.sendMessage(content: "first draft"))
        try await fixture.wait { fixture.server.posts.count == 1 }
        fixture.model.composerDraft.text = "later typing"
        fixture.server.posts[0].request.respond(#"{"error":"session_write_failed"}"#, status: 500)

        try await fixture.wait { !fixture.model.isSending }
        #expect(fixture.model.composerDraft.text == "first draft\n\nlater typing")
        #expect(fixture.model.sendErrorMessage?.contains("session_write_failed") == true)
        #expect(fixture.model.transcript.optimisticMessages.isEmpty)
    }

    @Test("a restored draft reuses its wire ID unless the message changes", arguments: [false, true])
    func retryFromRestoredDraft(edited: Bool) async throws {
        let fixture = try await DeliveryFixture.make()
        defer { fixture.finish() }
        let model = fixture.model
        model.composerDraft.text = "Read the parser"
        #expect(model.sendMessage(content: model.composerDraft.text))
        try await fixture.wait { fixture.server.posts.count == 1 }
        let original = try #require(fixture.server.posts[0].payload["clientMessageId"] as? String)

        fixture.server.posts[0].request.fail(URLError(.timedOut))
        try await fixture.wait { !model.isSending && model.composerDraft.text == "Read the parser" }
        let saved = try #require(model.storedComposerDraft(for: "session:one"))
        #expect(saved.retry?.messageID.uuidString == original)
        model.selectSession("two")
        model.selectSession("one")
        try await fixture.wait { !model.isLoadingApprovalMode && model.composerDraft.text == "Read the parser" }
        if edited { model.composerDraft.text += " and the tests" }

        #expect(model.sendMessage(content: model.composerDraft.text))
        try await fixture.wait { fixture.server.posts.count == 2 }
        let resent = try #require(fixture.server.posts[1].payload["clientMessageId"] as? String)
        #expect((resent == original) == !edited)
        fixture.server.releasePost(1)
        try await fixture.wait { !model.isSending }
        #expect(model.composerRetry == nil)
    }

    @Test("reopening a chat replaces a saved model that disappeared from the catalog")
    func unavailableSavedModelIsNotRestored() async throws {
        let fixture = try await DeliveryFixture.make()
        defer { fixture.finish() }
        let removed = ChatModelOption(id: "openai-oauth:retired")
        let available = ChatModelOption(id: "openai-oauth:available")
        fixture.model.applyAvailableModels([removed, available])
        fixture.model.pickModel(removed)
        fixture.model.applyAvailableModels([available])

        fixture.model.restoreModelSelection(agentId: "agent", sessionId: "one")
        #expect(fixture.model.selectedModelId == available.id)
        #expect(!fixture.model.modelPickerOptions.contains(removed))
    }

    @Test("the POST receipt acknowledges one submission on legacy Core versions")
    func legacyReceiptAcknowledgement() async throws {
        let fixture = try await DeliveryFixture.make()
        defer { fixture.finish() }
        fixture.model.sendMessage(content: "legacy")
        try await fixture.wait { fixture.server.posts.count == 1 }
        fixture.server.releasePost(0, echoesClientID: false)
        try await fixture.wait { !fixture.model.isSending }
        #expect(fixture.model.transcript.optimisticMessages.isEmpty)
        #expect(fixture.model.transcript.messages.contains { $0.id == "legacy-message" && $0.textContent == "legacy" })
    }

    @Test("slow auxiliary HTTP does not block the next WebSocket message")
    func auxiliaryRequestDoesNotBlockStream() async throws {
        let fixture = try await DeliveryFixture.make()
        defer { fixture.finish() }
        fixture.server.holdsUsage = true
        fixture.stream.yield(.init(kind: .sessionEvent, cursor: 1, streamEvent: .init(
            id: "working", type: .runStatus, runStatus: .init(stage: .thinking, label: "Thinking", selectedModel: "model")
        )))
        try await fixture.wait { fixture.server.heldUsageCount > 0 }
        fixture.stream.yield(.init(kind: .sessionEvent, cursor: 2, message: .init(
            id: "next-message", role: .user, segments: [.init(kind: .text, text: "visible while usage waits")]
        )))
        try await fixture.wait { fixture.model.transcript.messages.contains { $0.id == "next-message" } }
        #expect(fixture.server.heldUsageCount > 0)
    }

    @Test("cursor gaps request history without applying an old run status over a live one")
    func gapRecovery() async throws {
        let fixture = try await DeliveryFixture.make()
        defer { fixture.finish() }
        fixture.server.historyMessages = [ChatMessage(id: "missed", role: .user, segments: [.init(kind: .text, text: "Recovered")])]
        fixture.model.handleStreamUpdate(.init(kind: .heartbeat, cursor: 100), agentId: "agent", sessionId: "one")
        fixture.model.handleStreamUpdate(.init(kind: .heartbeat, cursor: 103), agentId: "agent", sessionId: "one")
        try await fixture.wait { fixture.model.transcript.messages.contains { $0.id == "missed" } }
    }

    @Test("restoring an old done status during a new submission never sends a completion notification")
    func hydratedDoneDoesNotNotify() async throws {
        let fixture = try await DeliveryFixture.make()
        defer { fixture.finish() }
        fixture.server.historyStage = "done"
        fixture.server.historyMessages = [.init(id: "previous-reply", role: .assistant,
            segments: [.init(kind: .text, text: "Previous answer")])]
        fixture.model.beginStreamingAssistantTurn(for: "one")
        await fixture.model.hydrateSession(agentId: "agent", sessionId: "one")
        // Drain the notification task enqueued by the old completion handler.
        for _ in 0..<10 { await Task.yield() }
        #expect(fixture.notifications.completions.isEmpty)
    }

    @Test("thinking and responding stay silent; a live done event notifies only once")
    func onlyLiveCompletionNotifies() async throws {
        let fixture = try await DeliveryFixture.make()
        defer { fixture.finish() }
        for (index, stage) in [ChatRunStage.thinking, .responding].enumerated() {
            fixture.model.handleStreamUpdate(.init(kind: .sessionEvent, cursor: index + 1, streamEvent: .init(
                id: "stage-\(index)", type: .runStatus, runStatus: .init(stage: stage, label: "Working")
            )), agentId: "agent", sessionId: "one")
        }
        for _ in 0..<10 { await Task.yield() }
        #expect(fixture.notifications.completions.isEmpty)
        fixture.model.transcript.append(.init(id: "final-reply", role: .assistant,
            segments: [.init(kind: .text, text: "Final answer")]))
        fixture.done(sessionId: "one", cursor: 3)
        try await fixture.wait { fixture.notifications.completions.count == 1 }
        fixture.done(sessionId: "one", cursor: 4)
        for _ in 0..<10 { await Task.yield() }
        #expect(fixture.notifications.completions.count == 1)
        #expect(fixture.notifications.completions.first?.responsePreview == "Final answer")
    }

    @Test func readyDuringHistoryFetchRecoversReplyWithoutAnotherSocketEvent() async throws {
        let fixture = try await DeliveryFixture.make()
        defer { fixture.finish() }
        let model = fixture.model
        fixture.server.holdsHistory = true
        model.retryTranscriptLoad()
        try await fixture.wait { fixture.server.heldHistoryCount == 1 }
        model.handleStreamUpdate(.init(kind: .sessionReady, cursor: 0), agentId: "agent", sessionId: "one")
        model.handleStreamUpdate(.init(kind: .sessionReady, cursor: 1_000_000), agentId: "agent", sessionId: "one")
        model.handleStreamUpdate(.init(kind: .sessionReady, cursor: 1_000_000), agentId: "agent", sessionId: "one")
        #expect(fixture.server.heldHistoryCount == 1)
        fixture.server.historyMessages = [.init(id: "missed-reply", role: .assistant,
            segments: [.init(kind: .text, text: "Persisted before subscription")])]
        fixture.server.releaseHistory()
        try await fixture.wait { model.transcript.messages.contains { $0.id == "missed-reply" } }
    }

    @Test func firstMessagePostsWhileNewSessionHistoryIsHeld() async throws {
        let fixture = try await DeliveryFixture.make()
        defer { fixture.finish() }
        fixture.model.startNewMessage(agentID: "agent")
        fixture.server.holdsHistory = true
        #expect(fixture.model.sendMessage(content: "First message"))
        try await fixture.wait { fixture.server.creationCount == 1 }
        fixture.server.releaseCreation()
        try await fixture.wait { fixture.server.heldHistoryCount == 1 }
        try await fixture.wait { fixture.server.posts.count == 1 }
        #expect(fixture.server.posts.first?.path.hasSuffix("/created/messages") == true)
        fixture.server.releaseHistory()
    }

    @Test func closingIdleChatCancelsItsStream() async throws {
        let fixture = try await DeliveryFixture.make()
        defer { fixture.finish() }
        let model = fixture.model
        try await fixture.wait { model.streamTask != nil }
        let task = try #require(model.streamTask)
        model.closeSession()
        #expect(task.isCancelled)
        #expect(model.streamTask == nil)
        #expect(model.backgroundStreams.isEmpty)
    }

    @Test("a delayed history response cannot roll a live run back to done")
    func staleHistoryDoesNotOverrideLiveStatus() async throws {
        let fixture = try await DeliveryFixture.make()
        defer { fixture.finish() }
        fixture.server.historyMessages = [.init(id: "stale-history", role: .user, segments: [.init(kind: .text, text: "Snapshot")])]
        fixture.server.holdsHistory = true
        fixture.model.handleStreamUpdate(.init(kind: .sessionReady, cursor: 100), agentId: "agent", sessionId: "one")
        try await fixture.wait { fixture.server.heldHistoryCount > 0 }
        fixture.model.handleStreamUpdate(.init(kind: .sessionEvent, cursor: 101, streamEvent: .init(
            id: "new-turn", type: .runStatus, runStatus: .init(stage: .thinking, label: "Thinking")
        )), agentId: "agent", sessionId: "one")
        fixture.server.releaseHistory()
        try await fixture.wait { fixture.model.transcript.messages.contains { $0.id == "stale-history" } }
        #expect(fixture.model.isAwaitingAgentResponse)
        #expect(fixture.model.activeRunStatus?.stage == .thinking)
    }

    @Test("a POST failure after the matching live acknowledgement does not restore a duplicate draft")
    func acknowledgedPostFailure() async throws {
        let fixture = try await DeliveryFixture.make()
        defer { fixture.finish() }
        fixture.model.sendMessage(content: "persisted")
        try await fixture.wait { fixture.server.posts.count == 1 }
        let optimistic = try #require(fixture.model.transcript.optimisticMessages.first)
        let id = String(optimistic.id.dropFirst("optimistic-user-".count))
        fixture.model.handleStreamUpdate(.init(kind: .sessionEvent, cursor: 1, message: .init(
            id: id, role: .user, segments: [.init(kind: .text, text: "persisted")]
        )), agentId: "agent", sessionId: "one")
        fixture.server.posts[0].request.respond("{}", status: 500)
        try await fixture.wait { !fixture.model.isSending }
        #expect(fixture.model.composerDraft.text.isEmpty)
        #expect(fixture.model.sendErrorMessage == nil)
        #expect(fixture.model.transcript.messages.contains { $0.id == id })
    }

    @Test("repeated heartbeats and connection resets do not create false cursor gaps")
    func cursorTracking() {
        var tracker = ChatStreamCursorTracker()
        let results = [
            tracker.observe(.init(kind: .sessionReady, cursor: 1_000_000)),
            tracker.observe(.init(kind: .heartbeat, cursor: 1_000_000)),
            tracker.observe(.init(kind: .sessionEvent, cursor: 1_000_001)),
            tracker.observe(.init(kind: .sessionEvent, cursor: 1_000_003)),
            tracker.observe(.init(kind: .sessionReady, cursor: 0)),
            tracker.observe(.init(kind: .sessionReady, cursor: 1_000_000))
        ]
        #expect(results == [false, false, false, true, false, false])
    }
}

@MainActor
private struct DeliveryFixture {
    let model: ChatScreenViewModel
    let server: DeliveryHTTPState
    let stream: AsyncStream<ChatStreamUpdate>.Continuation
    let notifications: DeliveryNotifications
    let settings: ClientSettings
    let previousSettings: (String?, String?, String?)

    static func make(kind: String = "chat", streamGate: DeliveryStreamGate? = nil) async throws -> Self {
        let server = DeliveryHTTPState(kind: kind)
        let host = "delivery-\(UUID().uuidString.lowercased()).invalid"
        DeliveryURLProtocol.register(server, host: host)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DeliveryURLProtocol.self]
        let api = SloppyAPIClient(baseURL: try #require(URL(string: "http://\(host)")), session: URLSession(configuration: configuration))
        let cache = ClientCacheStore(path: ":memory:")
        await cache.cacheAgents([APIAgentRecord(id: "agent", displayName: "Agent")])
        let settings = ClientSettings()
        let previousSettings = (settings.lastAgentId, settings.lastProjectId, settings.lastSessionId)
        settings.lastAgentId = "agent"
        settings.lastProjectId = nil
        settings.lastSessionId = nil
        let pair = AsyncStream<ChatStreamUpdate>.makeStream()
        let notifications = DeliveryNotifications()
        let model = ChatScreenViewModel(
            apiClient: api, cacheStore: cache, settings: settings,
            connectionMonitor: ConnectionMonitor(baseURL: api.baseURL), restoresLastSession: false,
            responseNotificationScheduler: notifications,
            sessionStreamProvider: { _, session in
                if session == "two" { await streamGate?.wait() }
                return session == "one" ? pair.stream : AsyncStream { _ in }
            },
            onOpenSettings: { _ in }
        )
        model.loadInitialData()
        await model.waitForInitialData()
        model.pickSession(.init(id: "one", agentId: "agent", title: "One", kind: kind))
        let fixture = Self(model: model, server: server, stream: pair.continuation, notifications: notifications, settings: settings, previousSettings: previousSettings)
        try await fixture.wait { !model.isLoadingTranscript && !model.isLoadingApprovalMode }
        model.sessions = [.init(id: "one", agentId: "agent", title: "One", kind: kind)]
        return fixture
    }

    func done(sessionId: String, cursor: Int) {
        model.handleStreamUpdate(.init(kind: .sessionEvent, cursor: cursor, streamEvent: .init(
            id: "done-\(cursor)", type: .runStatus, runStatus: .init(stage: .done, label: "Done")
        )), agentId: "agent", sessionId: sessionId)
    }

    func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Timed out waiting for chat delivery")
        throw URLError(.timedOut)
    }

    func finish() {
        server.releaseAll()
        stream.finish()
        model.pickPersonal()
        settings.lastAgentId = previousSettings.0
        settings.lastProjectId = previousSettings.1
        settings.lastSessionId = previousSettings.2
    }
}

private actor DeliveryStreamGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false
    var isWaiting: Bool { continuation != nil }
    func wait() async {
        if released { return }
        await withCheckedContinuation { continuation = $0 }
    }
    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}

@MainActor
private final class DeliveryNotifications: AgentResponseNotificationScheduling {
    var completions: [AgentResponseCompletionNotification] = []
    var approvals: [AgentToolApprovalNotification] = []
    var dismissed: [String] = []
    func scheduleApproval(_ notification: AgentToolApprovalNotification) async { approvals.append(notification) }
    func dismissApproval(id: String) { dismissed.append(id) }
    func prepareAuthorization() async {}
    func schedule(_ notification: AgentResponseCompletionNotification) async { completions.append(notification) }
}

private final class DeliveryHTTPState: @unchecked Sendable {
    struct Post {
        let path: String
        let payload: [String: Any]
        let request: DeliveryURLProtocol
    }
    private let lock = NSLock()
    let kind: String
    init(kind: String) { self.kind = kind }
    private var storedApprovals: [PendingToolApprovalRecord] = []
    private var storedApprovalModes: [String: String] = [:]
    private var storedApprovalPolicyStatus = 200
    private var storedDefaultApprovalMode = "ask_for_approval"
    var defaultApprovalMode: String {
        get { lock.withLock { storedDefaultApprovalMode } }
        set { lock.withLock { storedDefaultApprovalMode = newValue } }
    }
    private var holdApprovalSaves = false
    private var pendingApprovalSaves: [(DeliveryURLProtocol, String, String)] = []
    var holdsApprovalPolicySaves: Bool {
        get { lock.withLock { holdApprovalSaves } }
        set { lock.withLock { holdApprovalSaves = newValue } }
    }
    var heldApprovalPolicySaveCount: Int { lock.withLock { pendingApprovalSaves.count } }
    func releaseApprovalPolicySaves() {
        let pending = lock.withLock {
            let pending = pendingApprovalSaves
            pendingApprovalSaves = []
            holdApprovalSaves = false
            for (_, sessionId, mode) in pending { storedApprovalModes[sessionId] = mode }
            return pending
        }
        for (request, _, mode) in pending { request.respond("{\"mode\":\"\(mode)\"}") }
    }
    var approvalPolicyStatus: Int {
        get { lock.withLock { storedApprovalPolicyStatus } }
        set { lock.withLock { storedApprovalPolicyStatus = newValue } }
    }
    func approvalMode(sessionId: String) -> String {
        lock.withLock { storedApprovalModes[sessionId] ?? "ask_for_approval" }
    }
    var approvals: [PendingToolApprovalRecord] {
        get { lock.withLock { storedApprovals } }
        set { lock.withLock { storedApprovals = newValue } }
    }
    private var storedRenamedTitle: String?
    var renamedTitle: String? { lock.withLock { storedRenamedTitle } }
    private var storedHistoryStage: String?
    private var interrupts = 0
    var interruptCount: Int { lock.withLock { interrupts } }
    var historyStage: String? {
        get { lock.withLock { storedHistoryStage } }
        set { lock.withLock { storedHistoryStage = newValue } }
    }
    private var storedPosts: [Post] = []
    private var creations: [DeliveryURLProtocol] = []
    private var releasesAutomatically = false
    private var usage: [DeliveryURLProtocol] = []
    private var holdUsage = false
    private var history: [ChatMessage] = []
    private var holdHistory = false
    private var pendingHistory: [(DeliveryURLProtocol, String)] = []
    var posts: [Post] { lock.withLock { storedPosts } }
    var creationCount: Int { lock.withLock { creations.count } }
    func releaseCreation() {
        let pending = lock.withLock {
            storedApprovalModes["created"] = storedDefaultApprovalMode
            return creations
        }
        for request in pending {
            request.respond(#"{"id":"created","agentId":"agent","title":"Created","messageCount":0,"kind":"chat","updatedAt":"2026-10-01T00:00:00Z"}"#)
        }
    }
    var holdsUsage: Bool {
        get { lock.withLock { holdUsage } }
        set { lock.withLock { holdUsage = newValue } }
    }
    var heldUsageCount: Int { lock.withLock { usage.count } }
    var historyMessages: [ChatMessage] {
        get { lock.withLock { history } }
        set { lock.withLock { history = newValue } }
    }

    var holdsHistory: Bool {
        get { lock.withLock { holdHistory } }
        set { lock.withLock { holdHistory = newValue } }
    }
    var heldHistoryCount: Int { lock.withLock { pendingHistory.count } }
    func releaseHistory() {
        let pending = lock.withLock { let result = pendingHistory; pendingHistory = []; holdHistory = false; return result }
        for (request, json) in pending { request.respond(json) }
    }

    func receive(_ request: DeliveryURLProtocol) {
        let path = request.request.url!.path
        if path == "/v1/config/chat-approval-default" {
            request.respond("{\"mode\":\"\(defaultApprovalMode)\"}")
            return
        }
        if path.hasSuffix("/approval-policy") {
            let sessionId = String(path.components(separatedBy: "/sessions/").last!.split(separator: "/").first!)
            guard approvalPolicyStatus == 200 else {
                request.respond("{}", status: approvalPolicyStatus)
                return
            }
            if request.request.httpMethod == "PUT" {
                var data = request.request.httpBody ?? Data()
                if let stream = request.request.httpBodyStream {
                    stream.open()
                    defer { stream.close() }
                    var buffer = [UInt8](repeating: 0, count: 4096)
                    while stream.hasBytesAvailable {
                        let count = stream.read(&buffer, maxLength: buffer.count)
                        if count <= 0 { break }
                        data.append(contentsOf: buffer.prefix(count))
                    }
                }
                if let body = try? JSONSerialization.jsonObject(with: data) as? [String: String], let mode = body["mode"] {
                    if holdsApprovalPolicySaves {
                        lock.withLock { pendingApprovalSaves.append((request, sessionId, mode)) }
                        return
                    }
                    lock.withLock { storedApprovalModes[sessionId] = mode }
                }
            }
            request.respond("{\"mode\":\"\(approvalMode(sessionId: sessionId))\"}")
            return
        }
        if path.hasSuffix("/title") {
            var data = request.request.httpBody ?? Data()
            if let stream = request.request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    if count <= 0 { break }
                    data.append(contentsOf: buffer.prefix(count))
                }
            }
            let title = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["title"] as? String ?? ""
            lock.withLock { storedRenamedTitle = title }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            request.respond(String(decoding: try! encoder.encode(ChatSessionSummary(id: "one", agentId: "agent", title: title, kind: kind)), as: UTF8.self))
            return
        }
        if path == "/v1/tool-approvals/pending" {
            let encoder = JSONEncoder()
            // Client decoding accepts subsecond ISO8601 timestamps.
            encoder.dateEncodingStrategy = .custom { date, encoder in
                let formatter = ISO8601DateFormatter()
                formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                var container = encoder.singleValueContainer()
                try container.encode(formatter.string(from: date))
            }
            request.respond(String(decoding: try! encoder.encode(approvals), as: UTF8.self))
            return
        }
        if path.contains("/tool-approvals/") { request.respond(#"{"error":"not_found"}"#, status: 404); return }
        if path.hasSuffix("/control") {
            lock.withLock { interrupts += 1 }
            request.respond("{}")
            return
        }
        if path.hasSuffix("/sessions"), request.request.httpMethod == "POST" {
            lock.withLock { creations.append(request) }
            return
        }
        if path.hasSuffix("/messages"), request.request.httpMethod == "POST" {
            var data = request.request.httpBody ?? Data()
            if let stream = request.request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    if count <= 0 { break }
                    data.append(contentsOf: buffer.prefix(count))
                }
            }
            let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            let releaseIndex = lock.withLock { () -> Int? in
                storedPosts.append(Post(path: path, payload: payload, request: request))
                return releasesAutomatically ? storedPosts.count - 1 : nil
            }
            if let releaseIndex { releasePost(releaseIndex) }
            return
        }
        if path.contains("token-usage"), holdsUsage {
            lock.withLock { usage.append(request) }
            return
        }
        if path == "/v1/agents" { request.respond(#"[{"id":"agent","displayName":"Agent"}]"#); return }
        if path.hasSuffix("/sessions") { request.respond("[]"); return }
        if let id = request.request.url?.lastPathComponent, ["one", "two", "created"].contains(id) {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let messages = String(data: (try? encoder.encode(historyMessages)) ?? Data("[]".utf8), encoding: .utf8)!
            let events = historyStage.map { "[{\"id\":\"history-status\",\"type\":\"run_status\",\"runStatus\":{\"stage\":\"\($0)\",\"label\":\"Status\"}}]" } ?? (holdsHistory ? #"[{"id":"old-done","type":"run_status","runStatus":{"stage":"done","label":"Done"}}]"# : "[]")
            let json = "{\"summary\":{\"id\":\"\(id)\",\"agentId\":\"agent\",\"title\":\"Chat\",\"messageCount\":0,\"updatedAt\":\"2026-10-01T00:00:00Z\",\"kind\":\"\(kind)\"},\"events\":\(events),\"messages\":\(messages)}"
            if holdsHistory {
                lock.withLock { pendingHistory.append((request, json)) }
            } else { request.respond(json) }
            return
        }
        if path.contains("approvals") { request.respond("[]"); return }
        if path.contains("token-usage") { request.respond("{}"); return }
        request.respond("{}", status: 404)
    }

    func releasePost(_ index: Int, echoesClientID: Bool = true, stage: String? = "done") {
        guard posts.indices.contains(index) else { return }
        let post = posts[index]
        let id = echoesClientID ? (post.payload["clientMessageId"] as? String ?? "legacy-message") : "legacy-message"
        let content = post.payload["content"] as? String ?? ""
        var events: [[String: Any]] = [
            ["id": UUID().uuidString, "type": "message", "message": ["id": id, "role": "user", "createdAt": "2026-10-01T00:00:00Z", "segments": [["kind": "text", "text": content]]]]
        ]
        if let stage {
            events.append(["id": UUID().uuidString, "type": "run_status", "runStatus": ["stage": stage, "label": "Status"]])
        }
        let payload: [String: Any] = [
            "summary": ["id": String(post.path.components(separatedBy: "/sessions/").last?.split(separator: "/").first ?? "one"), "agentId": "agent", "title": "Chat", "messageCount": 1, "kind": kind, "updatedAt": "2026-10-01T00:00:00Z"],
            "appendedEvents": events
        ]
        post.request.respond(String(data: try! JSONSerialization.data(withJSONObject: payload), encoding: .utf8)!)
    }

    func releaseAll() {
        lock.withLock { releasesAutomatically = true }
        releaseCreation()
        releaseHistory()
        for index in posts.indices { releasePost(index) }
        let pending = lock.withLock { let result = usage; usage = []; return result }
        for request in pending { request.respond("{}") }
    }
}

private final class DeliveryURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var states: [String: DeliveryHTTPState] = [:]
    static func register(_ state: DeliveryHTTPState, host: String) { lock.withLock { states[host] = state } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        if let host = request.url?.host, let state = Self.lock.withLock({ Self.states[host] }) {
            state.receive(self)
        } else { respond("{}", status: 404) }
    }
    override func stopLoading() {}
    private let responseLock = NSLock()
    private var responded = false
    func fail(_ error: Error) {
        let shouldRespond = responseLock.withLock { if responded { return false }; responded = true; return true }
        if shouldRespond { client?.urlProtocol(self, didFailWithError: error) }
    }

    func respond(_ json: String, status: Int = 200) {
        let shouldRespond = responseLock.withLock { if responded { return false }; responded = true; return true }
        guard shouldRespond else { return }
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"]) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
