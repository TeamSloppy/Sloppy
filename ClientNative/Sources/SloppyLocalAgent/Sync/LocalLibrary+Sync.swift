import Foundation
import SloppyConsoleProtocol

extension LocalLibrary {
    func attach(_ generation: UUID, newVault: Bool) throws {
        try database.transaction {
            let previous = try database.progress()
            if previous.generation == generation { return }
            if newVault {
                try queueExistingRecords()
            } else if try previous.generation != nil || !database.records().isEmpty {
                // A cloud reset invalidates the old generation. Never upload stale data
                // automatically or silently overwrite an offline edit.
                throw LocalFailure.remoteReset
            }
            try database.save(LocalProgress(generation: generation))
        }
    }

    private func queueExistingRecords() throws {
        for var record in try database.records() {
            record.version = 0
            record.sent = nil
            record.pending = record.value == nil ? nil : UUID()
            try database.save(record)
        }
    }

    func eraseRequest() throws -> ConsoleMemoryRequest {
        let progress = try database.progress()
        guard let accountID, let generation = progress.generation else { throw LocalFailure.remoteReset }
        return .init(action: .erase, accountID: accountID, generation: generation, after: progress.cursor)
    }

    func detach() throws {
        try database.transaction {
            try database.save(LocalProgress())
            try queueExistingRecords()
        }
    }

    func clearAccount() throws {
        guard accountID != nil, activeTurns.isEmpty, !syncInProgress else { throw LocalFailure.busy }
        try database.transaction { try database.clear() }
        try FileManager.default.removeItem(at: sessionsURL)
        if FileManager.default.fileExists(atPath: filesRoot.path) {
            try FileManager.default.removeItem(at: filesRoot)
        }
        try FileManager.default.createDirectory(at: sessionsURL, withIntermediateDirectories: true)
    }

    func synchronize(key: LocalSyncKey, transport: @escaping LocalSyncTransport) async throws {
        guard accountID == key.accountID else { throw LocalFailure.wrongAccount }
        guard !syncInProgress else { throw LocalFailure.busy }
        syncInProgress = true
        defer { syncInProgress = false }
        var pulling = false
        // Bound each pass even if a different device continuously writes. The next
        // foreground pass resumes at the last committed page.
        for _ in 0..<32 {
            try Task.checkCancellation()
            let progress = try database.progress()
            guard let generation = progress.generation else { throw LocalFailure.remoteReset }
            let changes = pulling ? [] : try batch(generation: generation, key: key)
            let request = ConsoleMemoryRequest(
                action: .exchange, accountID: key.accountID, generation: generation,
                after: progress.cursor, changes: changes
            )
            let page = try await transport(request, key.sign(request))
            try Task.checkCancellation()
            guard page.generation == generation, page.publicKey == key.publicKey else { throw LocalFailure.remoteReset }
            try apply(page, key: key, generation: generation, progress: progress)
            pulling = page.hasMore
            if !pulling, try !database.records().contains(where: { $0.pending != nil }) { return }
        }
    }

    private func batch(generation: UUID, key: LocalSyncKey) throws -> [ConsoleMemoryChange] {
        try database.transaction {
            var changes: [ConsoleMemoryChange] = []
            var size = 0
            for var record in try database.records() where record.pending != nil {
                let change = try key.seal(record, generation: generation)
                // Console accepts at most 64 KiB of JSON, including base64 and both signatures.
                guard size + change.sealed.count <= 40_000, changes.count < 16 else { break }
                size += change.sealed.count
                changes.append(change)
                if record.sent == nil {
                    record.sent = record.pending
                    try database.save(record)
                }
            }
            return changes
        }
    }

    private func apply(
        _ page: ConsoleMemoryPage, key: LocalSyncKey, generation: UUID, progress: LocalProgress
    ) throws {
        try database.transaction {
            var next = progress
            guard page.records.count <= 32, !page.hasMore || !page.records.isEmpty else { throw LocalFailure.invalidChange }
            for record in page.records {
                guard record.version > next.cursor, record.change.baseVersion < record.version else {
                    throw LocalFailure.invalidChange
                }
                let item = try key.open(record.change, generation: generation)
                try merge(record, value: item)
                next.cursor = record.version
            }
            guard page.cursor == next.cursor else { throw LocalFailure.invalidChange }
            if !page.hasMore { next.lastSync = Date() }
            try database.save(next)
        }
    }

    private func merge(_ remote: ConsoleMemoryRecord, value: LocalItem?) throws {
        let change = remote.change
        var record = try database.record(change.recordID) ?? LocalRecord(id: change.recordID, value: nil)
        guard record.version < remote.version else { throw LocalFailure.invalidChange }
        record.version = remote.version
        let sent = record.sent
        record.sent = nil
        if value == nil || change.operationID == record.pending || record.value == value {
            record.value = value
            record.pending = nil
            record.conflict = nil
        } else if record.pending != nil {
            if sent != change.operationID, let local = record.value {
                record.conflict = local
                record.value = value
                record.pending = nil
            }
            // A newer local edit or deletion wins over an acknowledgement of our
            // earlier edit. Keep it queued with the new base version.
        } else {
            record.value = value
        }
        try database.save(record)
    }
}
