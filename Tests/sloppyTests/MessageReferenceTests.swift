import Foundation
import Protocols
import SloppyMessageContent
import Testing
@testable import sloppy

struct MessageReferenceTests {
    @Test func modeCommandRebasesReferencesAndKeepsRawHistory() async throws {
        let service = CoreService(config: .test, persistenceBuilder: InMemoryCorePersistenceBuilder())
        let agent = try await service.createAgent(.init(id: "message-references", displayName: "Agent", role: "Test"))
        let session = try await service.createAgentSession(agentID: agent.id, request: .init(separateChat: true))
        let body = "/plan   😀 #TASK and #TASK"
        let range = try #require(body.range(of: "#TASK", options: .backwards))
        let task = MessageReference(start: range.lowerBound.utf16Offset(in: body), text: "#TASK", label: "Fix sync",
                                    projectId: "project", taskId: "TASK")
        let request = AgentSessionPostMessageRequest(userId: "local", content: MessageReferences.attaching([task], to: body))

        let effective = AgentSessionOrchestrator.requestByApplyingOneShotModeCommand(request)
        #expect(effective.mode == .plan)
        _ = try await service.postAgentSessionMessage(agentID: agent.id, sessionID: session.id, request: request)
        let history = try await service.getAgentSession(agentID: agent.id, sessionID: session.id)
        let raw = try #require(history.events.compactMap(\.message).first { $0.role == .user }?.segments.first?.text)
        #expect(raw == effective.content)
        let decoded = try #require(MessageReferences.extract(from: raw))
        #expect(decoded.content == "😀 #TASK and #TASK")
        #expect(decoded.references.map(\.start) == [13])
        await service.stop()
    }

    @Test func scopesTaskAndSkillReferencesAndIgnoresLabels() throws {
        let body = "#TASK @review @disabled"
        let references = [
            MessageReference(start: 0, text: "#TASK", label: "Untrusted label", projectId: "project", taskId: "TASK"),
            MessageReference(start: 6, text: "@review", label: "Review", agentId: "agent", skillId: "team/review"),
            MessageReference(start: 14, text: "@disabled", label: "Disabled", agentId: "agent", skillId: "team/disabled"),
        ]
        let decoded = try #require(MessageReferences.extract(from: MessageReferences.attaching(references, to: body)))
        #expect(decoded.references == references)
        let context = try #require(AgentSessionMessageReferenceContext.build(
            decoded.references, agentID: "agent", projectID: "project", invocableSkillIDs: ["team/review"]
        ))
        #expect(context.contains("project.task_get"))
        #expect(context.contains("Use installed skill \"team/review\""))
        #expect(context.contains("\"team/disabled\" is unavailable"))
        #expect(!context.contains("Untrusted label"))
        #expect(AgentSessionMessageReferenceContext.build(references, agentID: "other", projectID: nil,
                                                         invocableSkillIDs: ["team/review"]) == nil)
    }

    @Test func skipsUnknownEnvelopesAndInvalidRanges() throws {
        let body = "😀 #TASK"
        let task = MessageReference(start: 3, text: "#TASK", label: "Fix sync", projectId: "project", taskId: "TASK")
        let raw = MessageReferences.attaching([task], to: body)

        #expect(MessageReferences.extract(from: raw.replacingOccurrences(of: "version=\"1\"", with: "version=\"99\"")) == nil)
        let invalid = raw.replacingOccurrences(of: "\"start\":3", with: "\"start\":1")
        let decoded = try #require(MessageReferences.extract(from: invalid))
        #expect(decoded.content == body)
        #expect(decoded.references.isEmpty)
    }
}
