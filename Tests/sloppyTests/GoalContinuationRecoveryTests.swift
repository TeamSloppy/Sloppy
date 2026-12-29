import Foundation
import Protocols
import Testing
@testable import sloppy

@Suite
struct GoalContinuationRecoveryTests {
    private func fixture() async throws -> (CoreConfig, CoreService, AgentSessionSummary, AgentSessionGoalRecord) {
        let config = CoreConfig.test
        let service = CoreService(config: config, persistenceBuilder: InMemoryCorePersistenceBuilder())
        await service.holdContinuationInbox()
        _ = try await service.createAgent(.init(id: "goal-agent", displayName: "Goal", role: "Test"))
        let chat = try await service.createAgentSession(agentID: "goal-agent", request: .init(title: "Goal", separateChat: true))
        let goal = await service.sessionGoalController.start(agentID: chat.agentId, sessionID: chat.id, objective: "Verify export")
        try await service.persistSessionGoal(goal, sessionID: chat.id)
        return (config, service, chat, goal)
    }

    @Test(arguments: [false, true])
    func restartOnEitherSideOfInboxWriteDeliversOneStableID(_ inboxAlreadyWritten: Bool) async throws {
        let (config, service, chat, goal) = try await fixture()
        let id = UUID().uuidString
        let request = AgentSessionPostMessageRequest(userId: "goal_loop", content: "Check records",
                                                     selectedModel: "test:model", clientMessageId: id)
        try await service.persistSessionGoal(goal, sessionID: chat.id, continuation: request)
        if inboxAlreadyWritten {
            try await service.simulateInboxWrite(goal: goal, request: request, id: id)
        }
        let restored = CoreService(config: config, persistenceBuilder: InMemoryCorePersistenceBuilder())
        await restored.holdContinuationInbox()
        await restored.waitForStartup()
        try await restored.forwardGoalContinuation(sessionID: chat.id)
        let receipts = try await restored.continuationReceipts(chat.id)
        #expect(receipts.map(\.id) == [id])
        #expect(receipts.first?.state == .queued)
        #expect(receipts.first?.request.selectedModel == "test:model")
        #expect(receipts.first?.goalID == goal.id)
        #expect(try await !restored.hasContinuationIntent(chat.id))
    }

    @Test
    func pausedGoalInvalidatesAlreadyQueuedTurnBeforeModelRuns() async throws {
        let (_, service, chat, goal) = try await fixture()
        await service.scheduleGoalContinuationIfNeeded(
            agentID: chat.agentId, sessionID: chat.id, request: .init(userId: "owner", content: "Start"),
            response: .init(summary: chat, appendedEvents: [], routeDecision: nil), expectedGoalID: goal.id
        )
        let entry = try #require(try await service.continuationReceipts(chat.id).first)
        #expect(entry.goalID == goal.id)
        #expect(try await service.getAgentSessionGoal(agentID: chat.agentId, sessionID: chat.id)?.attemptCount == 1)
        _ = try await service.pauseAgentSessionGoal(agentID: chat.agentId, sessionID: chat.id)
        await service.releaseContinuationInbox(chat)
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while try await service.continuationReceipts(chat.id).first?.state == .queued, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let receipt = try #require(try await service.continuationReceipts(chat.id).first)
        #expect(receipt.recordedOnly == true)
        let history = try await service.getAgentSession(agentID: chat.agentId, sessionID: chat.id)
        #expect(!history.events.contains { $0.message?.id == entry.id || $0.runStatus != nil })
    }

    @Test
    func unreadableGoalJournalCannotHideAnInterruptedDelivery() async throws {
        let (config, service, chat, goal) = try await fixture()
        let id = UUID().uuidString
        let request = AgentSessionPostMessageRequest(userId: "goal_loop", content: "Check rows", clientMessageId: id)
        try await service.simulateInboxWrite(goal: goal, request: request, id: id, processing: true)
        let journal = await service.workspaceRootURL.appendingPathComponent("long-chat/state.json")
        try Data("incomplete".utf8).write(to: journal, options: .atomic)
        let restored = CoreService(config: config, persistenceBuilder: InMemoryCorePersistenceBuilder())
        await restored.holdContinuationInbox()
        await restored.waitForStartup()
        #expect(try await restored.continuationReceipts(chat.id).first?.state == .interrupted)
        let history = try await restored.getAgentSession(agentID: chat.agentId, sessionID: chat.id)
        #expect(history.events.contains { $0.runStatus?.stage == .interrupted })
    }

    @Test
    func restartDuringActualDeliveryStopsForInspection() async throws {
        let (config, service, chat, goal) = try await fixture()
        let id = UUID().uuidString
        let request = AgentSessionPostMessageRequest(userId: "goal_loop", content: "Check rows", clientMessageId: id)
        try await service.simulateInboxWrite(goal: goal, request: request, id: id, processing: true)
        let restored = CoreService(config: config, persistenceBuilder: InMemoryCorePersistenceBuilder())
        await restored.holdContinuationInbox()
        await restored.waitForStartup()
        #expect(try await restored.getAgentSessionGoal(agentID: chat.agentId, sessionID: chat.id)?.status == .paused)
        #expect(try await restored.continuationReceipts(chat.id).first?.state == .interrupted)
        let history = try await restored.getAgentSession(agentID: chat.agentId, sessionID: chat.id)
        #expect(history.events.filter { $0.runStatus?.stage == .interrupted }.count == 1)
    }
}

private extension CoreService {
    func holdContinuationInbox() { sessionMessageIsStopping = true }

    func releaseContinuationInbox(_ chat: AgentSessionSummary) {
        sessionMessageIsStopping = false
        scheduleSessionInbox(agentID: chat.agentId, sessionID: chat.id)
    }

    func simulateInboxWrite(goal: AgentSessionGoalRecord, request: AgentSessionPostMessageRequest,
                            id: String, processing: Bool = false) throws {
        let inbox = try sessionMessageInbox()
        _ = try inbox.enqueue(.init(id: id, agentId: goal.agentId, sessionId: goal.sessionId, request: request,
                                    goalID: goal.id, goalRevision: goal.updatedAt))
        if processing { try inbox.update(id: id, state: .processing) }
    }

    func hasContinuationIntent(_ id: String) throws -> Bool {
        try longChats().state.pendingGoalContinuations?[id] != nil
    }

    func continuationReceipts(_ sessionID: String) throws -> [SessionMessageInboxFileStore.Entry] {
        try sessionMessageInbox().entries.filter { $0.sessionId == sessionID }
    }
}
