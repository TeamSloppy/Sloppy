import Foundation

/// A read-only projection of the two Core endpoints. No session, tool or provider
/// data is part of the preview passed to the mobile workspace.
public struct CoreMemoryPreview: Sendable {
    public struct Item: Identifiable, Sendable {
        public let id: String
        public let title: String
        public let text: String
        public let kind: String
    }

    public let agentID: String
    public let name: String
    public let items: [Item]

    struct Configuration: Decodable {
        struct Documents: Decodable {
            let memoryMarkdown: String?
            let userMarkdown: String?
            let friendReminderMarkdown: String?
            let identityMarkdown: String?
            let soulMarkdown: String?
            let agentsMarkdown: String?
        }
        let agentId: String
        let documents: Documents
    }

    struct Page: Decodable {
        struct Record: Decodable {
            struct Scope: Decodable { let type: String; let id: String }
            let id: String
            let scope: Scope
            let note: String
            let memoryClass: String
            let kind: String
            let derivedCategory: String
            let expiresAt: Date?
        }
        let agentId: String
        let items: [Record]
        let offset: Int
        let total: Int
    }

    static func load(
        agent: APIAgentRecord, config: Configuration, fetch: (Int) async throws -> Page
    ) async throws -> CoreMemoryPreview {
        guard agent.id == config.agentId else { throw TransferError.changed }
        var result: [Item] = []
        let docs = config.documents
        for (title, raw) in [
            ("USER.md", docs.userMarkdown), ("FRIEND_REMINDER.md", docs.friendReminderMarkdown),
            ("MEMORY.md", docs.memoryMarkdown), ("IDENTITY.md", docs.identityMarkdown),
            ("SOUL.md", docs.soulMarkdown), ("AGENTS.md", docs.agentsMarkdown)
        ] {
            if let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                result.append(Item(id: "document/" + title, title: title, text: text, kind: "document"))
            }
        }

        var cursor = 0
        var seen = Set<String>()
        var count: Int?
        repeat {
            try Task.checkCancellation()
            let page = try await fetch(cursor)
            guard page.agentId == agent.id, page.offset == cursor, page.total >= cursor,
                  count == nil || count == page.total, !page.items.isEmpty || cursor == page.total else {
                throw TransferError.changed
            }
            count = page.total
            for record in page.items {
                guard seen.insert(record.id).inserted else { throw TransferError.changed }
                guard record.scope.type == "agent", record.scope.id == agent.id,
                      record.derivedCategory == "persistent", record.expiresAt == nil,
                      !record.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                let kind = record.memoryClass == "procedural" ? "procedure" : record.kind
                result.append(.init(id: "note/" + record.id, title: kind.capitalized, text: record.note, kind: kind))
            }
            cursor += page.items.count
            if cursor >= page.total { break }
        } while true
        return CoreMemoryPreview(agentID: agent.id, name: agent.displayName, items: result)
    }

    enum TransferError: LocalizedError {
        case changed
        var errorDescription: String? { "The source changed while loading. Refresh and review it again." }
    }
}

extension SloppyAPIClient {
    public func memoryPreview(for agent: APIAgentRecord) async throws -> CoreMemoryPreview {
        let path = "/v1/agents/" + BackendHTTPClient.encodePathSegment(agent.id)
        let config: CoreMemoryPreview.Configuration = try await http.get(path + "/config")
        return try await CoreMemoryPreview.load(agent: agent, config: config) { [http] offset in
            try await http.get(path + "/memories?filter=persistent&limit=100&offset=\(offset)")
        }
    }
}
