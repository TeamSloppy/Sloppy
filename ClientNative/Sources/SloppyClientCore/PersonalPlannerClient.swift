import Foundation

public struct PersonalPlannerSlot: Codable, Equatable, Sendable {
    public let start: Date
    public let end: Date
    public let timeZone: String

    public init(start: Date, end: Date, timeZone: String) {
        self.start = start
        self.end = end
        self.timeZone = timeZone
    }
}

public struct PersonalPlannerItem: Codable, Identifiable, Sendable {
    public let id: UUID
    public let title: String
    public let slot: PersonalPlannerSlot?
    public let completed: Bool
    public let revision: Int

    public var reference: String { "planner:\(id.uuidString.lowercased())" }
}

public struct PersonalPlannerReminder: Codable, Identifiable, Sendable {
    public let id: UUID
    public let itemId: UUID
    public let title: String
    public let dueAt: Date
}

public struct PersonalPlannerSnapshot: Codable, Sendable {
    public let items: [PersonalPlannerItem]
    public let reminders: [PersonalPlannerReminder]
}

extension SloppyAPIClient {
    private struct PlannerDraft: Encodable, Sendable {
        let title: String
        let slot: PersonalPlannerSlot?
    }

    private struct PlannerEdit: Encodable, Sendable {
        let revision: Int
        let draft: PlannerDraft
    }

    private struct PlannerCompletion: Encodable, Sendable {
        let revision: Int
        let completed: Bool
    }

    public func fetchPersonalPlanner() async throws -> PersonalPlannerSnapshot {
        try await http.get("/v1/planner")
    }

    public func createPlannerItem(title: String) async throws -> PersonalPlannerItem {
        try await http.post("/v1/planner/items", body: PlannerDraft(title: title, slot: nil))
    }

    public func editPlannerItem(_ item: PersonalPlannerItem, title: String, slot: PersonalPlannerSlot?) async throws -> PersonalPlannerItem {
        try await http.patch("/v1/planner/items/\(item.id.uuidString)", body: PlannerEdit(
            revision: item.revision, draft: .init(title: title, slot: slot)
        ))
    }

    public func setPlannerItemCompleted(_ item: PersonalPlannerItem, completed: Bool) async throws -> PersonalPlannerItem {
        try await http.post("/v1/planner/items/\(item.id.uuidString)/completion", body: PlannerCompletion(
            revision: item.revision, completed: completed
        ))
    }
}
