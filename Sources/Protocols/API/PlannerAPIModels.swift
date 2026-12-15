import Foundation

public struct PlannerSlot: Codable, Equatable, Sendable {
    public let start: Date
    public let end: Date
    public let timeZone: String

    public init(start: Date, end: Date, timeZone: String) {
        self.start = start
        self.end = end
        self.timeZone = timeZone
    }
}

public struct PlannerDraft: Codable, Sendable {
    public let title: String
    public let slot: PlannerSlot?

    public init(title: String, slot: PlannerSlot? = nil) {
        self.title = title
        self.slot = slot
    }
}

public struct PlannerItem: Codable, Identifiable, Sendable {
    public let id: UUID
    public var title: String
    public var slot: PlannerSlot?
    public var completed: Bool
    public var revision: Int
    public var reference: String { "planner:\(id.uuidString.lowercased())" }

    public init(id: UUID, title: String, slot: PlannerSlot?, completed: Bool, revision: Int) {
        self.id = id
        self.title = title
        self.slot = slot
        self.completed = completed
        self.revision = revision
    }
}

public struct PlannerReminder: Codable, Identifiable, Sendable {
    public let id: UUID
    public let itemId: UUID
    public let title: String
    public let dueAt: Date

    public init(id: UUID, itemId: UUID, title: String, dueAt: Date) {
        self.id = id
        self.itemId = itemId
        self.title = title
        self.dueAt = dueAt
    }
}

public struct PlannerSnapshot: Codable, Sendable {
    public let items: [PlannerItem]
    public let reminders: [PlannerReminder]

    public init(items: [PlannerItem], reminders: [PlannerReminder]) {
        self.items = items
        self.reminders = reminders
    }
}

public struct PlannerEdit: Codable, Sendable {
    public let revision: Int
    public let draft: PlannerDraft

    public init(revision: Int, draft: PlannerDraft) {
        self.revision = revision
        self.draft = draft
    }
}

public struct PlannerCompletion: Codable, Sendable {
    public let revision: Int
    public let completed: Bool

    public init(revision: Int, completed: Bool) {
        self.revision = revision
        self.completed = completed
    }
}

public struct PlannerReschedule: Codable, Sendable {
    public let revision: Int
    public let slot: PlannerSlot?

    public init(revision: Int, slot: PlannerSlot?) {
        self.revision = revision
        self.slot = slot
    }
}
