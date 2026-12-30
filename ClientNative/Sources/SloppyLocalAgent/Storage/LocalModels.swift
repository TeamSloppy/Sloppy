import Foundation

public struct LocalProfile: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public var name: String
    public var symbol: String
    public var instructions: String
    public var preferences: String
    public var reminder: String

    public init(
        id: UUID = UUID(), name: String, symbol: String = "sparkles",
        instructions: String = "", preferences: String = "", reminder: String = ""
    ) {
        self.id = id
        self.name = name
        self.symbol = symbol
        self.instructions = instructions
        self.preferences = preferences
        self.reminder = reminder
    }

    var agentID: String { id.uuidString.lowercased() }
}

public struct LocalNote: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case fact, preference, procedure
    }

    public let id: UUID
    public let agentID: UUID
    public var text: String
    public var kind: Kind
    public var updatedAt: Date

    public init(id: UUID = UUID(), agentID: UUID, text: String, kind: Kind = .fact, updatedAt: Date = Date()) {
        self.id = id
        self.agentID = agentID
        self.text = text
        self.kind = kind
        self.updatedAt = updatedAt
    }
}

/// The only payload types eligible to leave this library via Sloppy sync.
/// In particular, conversation events and provider credentials have no wire representation here.
public enum LocalItem: Codable, Equatable, Sendable, Identifiable {
    case profile(LocalProfile)
    case note(LocalNote)
    case skill(LocalSkill)

    public var id: UUID {
        switch self {
        case .profile(let profile): profile.id
        case .note(let note): note.id
        case .skill(let skill): skill.id
        }
    }

    public var agentID: UUID {
        switch self {
        case .profile(let profile): profile.id
        case .note(let note): note.agentID
        case .skill(let skill): skill.agentID
        }
    }

    public var description: String {
        switch self {
        case .profile(let profile):
            [profile.name, profile.instructions, profile.preferences, profile.reminder]
                .filter { !$0.isEmpty }.joined(separator: "\n")
        case .note(let note): note.text
        case .skill(let skill): skill.markdown
        }
    }

    func validate() throws {
        switch self {
        case .profile(let profile):
            guard !profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  profile.name.count <= 80, profile.symbol.count <= 80,
                  profile.instructions.count <= 3000, profile.preferences.count <= 2000,
                  profile.reminder.count <= 1000 else { throw LocalFailure.invalidInput }
        case .note(let note):
            guard note.id != note.agentID, !note.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  note.text.count <= 2000 else { throw LocalFailure.invalidInput }
        case .skill(let skill):
            guard skill.id != skill.agentID,
                  try LocalSkill(id: skill.id, agentID: skill.agentID, markdown: skill.markdown) == skill else {
                throw LocalFailure.invalidInput
            }
        }
        guard try JSONEncoder().encode(self).count <= 24_000 else { throw LocalFailure.invalidInput }
    }
}

public struct LocalConflict: Sendable, Identifiable {
    public let local: LocalItem
    public let remote: LocalItem
    public var id: UUID { local.id }
}

public struct LocalCatalog: Sendable {
    public var profiles: [LocalProfile] = []
    public var notes: [LocalNote] = []
    public var skills: [LocalSkill] = []
    public var conflicts: [LocalConflict] = []
    public var pending = 0
    public var attached = false
    public var lastSync: Date?

    public init() {}
}

struct LocalRecord: Codable, Sendable, Equatable {
    let id: UUID
    var value: LocalItem?
    var version: Int64 = 0
    var pending: UUID?
    var sent: UUID?
    var conflict: LocalItem?
}

struct LocalProgress: Codable, Sendable {
    var generation: UUID?
    var cursor: Int64 = 0
    var lastSync: Date?
}
