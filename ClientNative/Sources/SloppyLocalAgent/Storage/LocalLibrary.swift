import Foundation
import SloppyRuntime

public actor LocalLibrary {
    public nonisolated let accountID: UUID?
    let database: AgentDatabase
    let sessions: AgentSessionFileStore
    let sessionsURL: URL
    var activeTurns: [String: UUID] = [:]
    var syncInProgress = false

    public init(directory: URL = URL.applicationSupportDirectory, accountID: UUID? = nil) throws {
        self.accountID = accountID
        var root = directory.appendingPathComponent("LocalSloppy", isDirectory: true)
            .appendingPathComponent(accountID?.uuidString ?? "device", isDirectory: true)
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
        #if os(iOS)
        try manager.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: root.path)
        #endif
        sessionsURL = root.appendingPathComponent("chats", isDirectory: true)
        try manager.createDirectory(at: sessionsURL, withIntermediateDirectories: true)
        sessions = AgentSessionFileStore(agentsRootURL: sessionsURL)
        database = try AgentDatabase(url: root.appendingPathComponent("memory.sqlite3"))
    }

    public func catalog() throws -> LocalCatalog {
        var result = LocalCatalog()
        let progress = try database.progress()
        result.lastSync = progress.lastSync
        result.attached = progress.generation != nil
        for record in try database.records() {
            if record.pending != nil { result.pending += 1 }
            guard let item = record.value else { continue }
            if let local = record.conflict {
                result.conflicts.append(LocalConflict(local: local, remote: item))
            }
            switch item {
            case .profile(let profile): result.profiles.append(profile)
            case .note(let note): result.notes.append(note)
            case .skill(let skill): result.skills.append(skill)
            }
        }
        result.profiles.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        result.notes.sort { $0.updatedAt > $1.updatedAt }
        return result
    }

    public func save(_ profile: LocalProfile) throws {
        try upsert(.profile(profile))
    }

    public func save(_ note: LocalNote) throws {
        _ = try profile(note.agentID)
        var updated = note
        updated.updatedAt = Date()
        try upsert(.note(updated))
    }

    public func install(_ skill: LocalSkill) throws {
        _ = try profile(skill.agentID)
        let names = try catalog().skills.filter { $0.agentID == skill.agentID && $0.id != skill.id }.map(\.name)
        guard !names.contains(skill.name), !LocalSkill.builtIns.contains(where: { $0.name == skill.name }) else {
            throw LocalToolError.duplicateSkill
        }
        try upsert(.skill(skill))
    }

    public func uninstall(_ skill: LocalSkill) throws {
        guard var record = try database.record(skill.id), record.value == .skill(skill) else {
            throw LocalFailure.invalidChange
        }
        try remove(&record)
    }

    func profile(_ id: UUID) throws -> LocalProfile {
        guard case .profile(let profile)? = try database.record(id)?.value else { throw LocalFailure.missingAgent }
        return profile
    }

    private func upsert(_ value: LocalItem) throws {
        try value.validate()
        var record = try database.record(value.id) ?? LocalRecord(id: value.id, value: value)
        guard let previous = record.value, previous.agentID == value.agentID, record.conflict == nil else {
            throw LocalFailure.invalidChange
        }
        record.value = value
        record.pending = accountID == nil ? nil : UUID()
        try database.save(record)
    }

    public func forget(_ noteID: UUID) throws {
        guard var record = try database.record(noteID), case .note = record.value else { return }
        try remove(&record)
    }

    private func remove(_ record: inout LocalRecord) throws {
        record.value = nil
        record.conflict = nil
        record.pending = accountID == nil ? nil : UUID()
        try database.save(record)
    }

    public func resolve(_ conflict: LocalConflict, useLocal: Bool) throws {
        guard var record = try database.record(conflict.id), record.conflict == conflict.local,
              record.value == conflict.remote else { throw LocalFailure.invalidChange }
        if useLocal {
            record.value = conflict.local
            record.pending = UUID()
        }
        record.conflict = nil
        try database.save(record)
    }

    /// Copy only a selected local agent. The original, including every conversation, stays on this device.
    public func copyFromDevice(_ source: LocalLibrary, agentID: UUID) async throws {
        guard source.accountID == nil, accountID != nil else { throw LocalFailure.wrongAccount }
        let items = try await source.catalog()
        guard let profile = items.profiles.first(where: { $0.id == agentID }) else { throw LocalFailure.missingAgent }
        try database.transaction {
            guard try database.record(agentID) == nil else { throw LocalFailure.invalidChange }
            try save(profile)
            for note in items.notes where note.agentID == agentID {
                guard try database.record(note.id) == nil else { throw LocalFailure.invalidChange }
                try save(note)
            }
            for skill in items.skills where skill.agentID == agentID {
                guard try database.record(skill.id) == nil else { throw LocalFailure.invalidChange }
                try install(skill)
            }
        }
    }
}
