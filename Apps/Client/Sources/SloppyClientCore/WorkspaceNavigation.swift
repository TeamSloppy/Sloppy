import Foundation

public enum WorkspaceSection: String, CaseIterable, Sendable {
    case chats
    case projects
    case agents
    case attention
    case sites
    case pullRequests
    case scheduled
    case project

    public var title: String {
        switch self {
        case .chats: "Inbox"
        case .projects: "Projects"
        case .agents: "Agents"
        case .attention: "Attention"
        case .sites: "Sites"
        case .pullRequests: "Pull Requests"
        case .scheduled: "Scheduled"
        case .project: "Workspace"
        }
    }
}

/// Tab identity is independent of a server session: a new chat has a draft before it has a session.
public struct WorkspaceNavigation: Sendable {
    public struct ChatTab: Identifiable, Equatable, Sendable {
        public let id: UUID
        public var title: String

        public init(id: UUID = UUID(), title: String = "New chat") {
            self.id = id
            self.title = title
        }
    }

    public private(set) var tabs: [ChatTab]
    public private(set) var selectedTabID: UUID
    public var section: WorkspaceSection = .chats

    public init() {
        let tab = ChatTab()
        tabs = [tab]
        selectedTabID = tab.id
    }

    @discardableResult
    public mutating func createChat(title: String = "New chat") -> UUID {
        let tab = ChatTab(title: title)
        tabs.append(tab)
        selectChat(tab.id)
        return tab.id
    }

    public mutating func selectChat(_ id: UUID) {
        guard tabs.contains(where: { $0.id == id }) else { return }
        selectedTabID = id
        section = .chats
    }

    public mutating func renameChat(_ id: UUID, title: String) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs[index].title = title.isEmpty ? "New chat" : title
    }

    public mutating func closeChat(_ id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs.remove(at: index)
        if tabs.isEmpty {
            let replacement = ChatTab()
            tabs = [replacement]
            selectedTabID = replacement.id
        } else if selectedTabID == id {
            selectedTabID = tabs[min(index, tabs.count - 1)].id
        }
    }
}

public struct ChatSidebarContent: Sendable {
    private struct SessionKey: Hashable {
        let agentID: String
        let sessionID: String
    }

    public var pinned: [ChatSessionSummary]
    public var recent: [ChatSessionSummary] {
        didSet { byProject = Dictionary(grouping: recent, by: \.projectId) }
    }
    private var byProject: [String?: [ChatSessionSummary]]

    public func sessions(in projectID: String) -> [ChatSessionSummary] {
        byProject[projectID] ?? []
    }

    public var personal: [ChatSessionSummary] { byProject[nil] ?? [] }

    public init(
        sessions: [ChatSessionSummary],
        tabSessions: [[ChatSessionSummary]] = [],
        pinnedIDs: Set<String>,
        query: String = ""
    ) {
        // Merge before filtering so a renamed or moved chat cannot appear under its old title or project.
        var latest: [SessionKey: ChatSessionSummary] = [:]
        latest.reserveCapacity(sessions.count)
        for source in [sessions] + tabSessions {
            for session in source {
                let key = SessionKey(agentID: session.agentId, sessionID: session.id)
                if let existing = latest[key], existing.updatedAt > session.updatedAt { continue }
                latest[key] = session
            }
        }
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let visible = latest.values.filter {
            $0.kind != "heartbeat" && (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query))
        }.sorted {
            if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
            if $0.agentId != $1.agentId { return $0.agentId < $1.agentId }
            return $0.id < $1.id
        }
        pinned = visible.filter { pinnedIDs.contains($0.id) }
        recent = visible.filter { !pinnedIDs.contains($0.id) }
        byProject = Dictionary(grouping: recent, by: \.projectId)
    }
}
