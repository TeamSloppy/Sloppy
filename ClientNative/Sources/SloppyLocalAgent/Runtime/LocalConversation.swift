import Foundation
import Protocols
import SloppyRuntime

public struct LocalConversation: Identifiable, Equatable, Sendable {
    public let id: String
    public let agentID: UUID
    public let title: String
    public let updatedAt: Date

    init(_ summary: AgentSessionSummary, agentID: UUID) {
        id = summary.id
        self.agentID = agentID
        title = summary.title
        updatedAt = summary.updatedAt
    }
}

public struct LocalMessage: Identifiable, Sendable, Equatable {
    public let id: String
    public let isUser: Bool
    public let text: String
    public let date: Date

    init?(_ event: AgentSessionEvent) {
        guard let message = event.message, message.role == .user || message.role == .assistant else { return nil }
        id = event.id
        isUser = message.role == .user
        text = message.segments.compactMap(\.text).joined()
        date = event.createdAt
    }
}

extension LocalLibrary {
    private func prepareDirectory(_ profile: LocalProfile) throws {
        try FileManager.default.createDirectory(
            at: sessionsURL.appendingPathComponent(profile.agentID, isDirectory: true),
            withIntermediateDirectories: true
        )
    }

    public func conversations(for agentID: UUID) throws -> [LocalConversation] {
        let profile = try profile(agentID)
        try prepareDirectory(profile)
        return try sessions.listSessions(agentID: profile.agentID).map { LocalConversation($0, agentID: agentID) }
    }

    public func newConversation(for agentID: UUID) throws -> LocalConversation {
        let profile = try profile(agentID)
        try prepareDirectory(profile)
        let summary = try sessions.createSession(agentID: profile.agentID, request: AgentSessionCreateRequest())
        return LocalConversation(summary, agentID: agentID)
    }

    public func messages(in chat: LocalConversation) throws -> [LocalMessage] {
        let profile = try profile(chat.agentID)
        return try sessions.loadSession(agentID: profile.agentID, sessionID: chat.id).events.compactMap(LocalMessage.init)
    }

    public func delete(_ chat: LocalConversation) throws {
        guard activeTurns[chat.id] == nil else { throw LocalFailure.busy }
        try sessions.deleteSession(agentID: profile(chat.agentID).agentID, sessionID: chat.id)
        try database.setDraft("", id: chat.id)
    }

    public func draft(for agentID: UUID, chat: LocalConversation?) throws -> String {
        guard chat == nil || chat?.agentID == agentID else { throw LocalFailure.missingChat }
        return try database.draft(id: chat?.id ?? agentID.uuidString)
    }

    public func setDraft(_ text: String, for agentID: UUID, chat: LocalConversation?) throws {
        guard chat == nil || chat?.agentID == agentID else { throw LocalFailure.missingChat }
        guard try database.record(agentID)?.value != nil else { return }
        try database.setDraft(text, id: chat?.id ?? agentID.uuidString)
    }

    func append(_ text: String, role: AgentMessageRole, to chat: LocalConversation) throws {
        let agentID = chat.agentID.uuidString.lowercased()
        let event = AgentSessionEvent(
            agentId: agentID, sessionId: chat.id, type: .message,
            message: AgentSessionMessage(
                role: role, segments: [AgentMessageSegment(kind: .text, text: text)],
                userId: role == .user ? "user" : nil
            )
        )
        _ = try sessions.appendEvents(agentID: agentID, sessionID: chat.id, events: [event])
    }
}
