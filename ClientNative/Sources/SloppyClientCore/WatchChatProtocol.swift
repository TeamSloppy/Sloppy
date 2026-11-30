import Foundation

public struct WatchChat: Codable, Hashable, Identifiable, Sendable {
    public let scope: String
    public let agentID: String
    public let id: String
    public let title: String
    public let updatedAt: Date

    public init(scope: String, agentID: String, id: String, title: String, updatedAt: Date) {
        self.scope = scope
        self.agentID = agentID
        self.id = id
        self.title = title
        self.updatedAt = updatedAt
    }
}

public struct WatchChatAgent: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public struct WatchChatCatalog: Codable, Sendable {
    public let scope: String
    public let agents: [WatchChatAgent]
    public let chats: [WatchChat]

    public init(scope: String, agents: [WatchChatAgent], chats: [WatchChat]) {
        self.scope = scope
        self.agents = agents
        self.chats = chats
    }
}

public struct WatchChatMessage: Codable, Identifiable, Sendable {
    public enum Role: String, Codable, Sendable { case user, assistant }

    public let id: String
    public let role: Role
    public let text: String
    public let createdAt: Date

    public init(id: String, role: Role, text: String, createdAt: Date) {
        self.id = id
        self.role = role
        self.text = text
        self.createdAt = createdAt
    }
}

public struct WatchChatHistory: Codable, Sendable {
    public enum Status: String, Codable, Sendable { case idle, working, needsAttention, interrupted }

    public let messages: [WatchChatMessage]
    public let nextBefore: String?
    public let status: Status
    public let statusUpdatedAt: Date?

    public init(messages: [WatchChatMessage], nextBefore: String?, status: Status, statusUpdatedAt: Date?) {
        self.messages = messages
        self.nextBefore = nextBefore
        self.status = status
        self.statusUpdatedAt = statusUpdatedAt
    }
}

public enum WatchChatRequest: Codable, Sendable {
    case catalog
    case history(chat: WatchChat, before: String?)
    case create(scope: String, agentID: String)
    case send(chat: WatchChat, text: String, messageID: String)
}

public enum WatchChatReply: Codable, Sendable {
    case catalog(WatchChatCatalog)
    case history(WatchChatHistory)
    case created(WatchChat)
    case sent
    case failure(String)
}
