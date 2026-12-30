import Foundation
import Crypto
import SloppyConsoleProtocol
import Testing
@testable import SloppyLocalAgent

private actor TestVault {
    let generation = UUID()
    private var revision: Int64 = 0
    private var data: [UUID: ConsoleMemoryRecord] = [:]
    private var dropReply = false
    private var tamper = false

    func interrupt() { dropReply = true }
    func corruptPage() { tamper = true }

    func exchange(_ request: ConsoleMemoryRequest, accountKey: LocalSyncKey, signature: Data?) throws -> ConsoleMemoryPage {
        let verifier = try Curve25519.Signing.PublicKey(rawRepresentation: accountKey.publicKey)
        let input = try request.signatureData()
        #expect(verifier.isValidSignature(try #require(signature), for: input))
        for change in request.changes {
            let item = data[change.recordID]
            guard item?.change.deleted != true, (item?.version ?? 0) == change.baseVersion else { continue }
            revision += 1
            data[change.recordID] = .init(version: revision, change: change)
        }
        if dropReply {
            dropReply = false
            throw LocalFailure.syncUnavailable
        }
        let delta = data.values.filter { $0.version > request.after }.sorted { $0.version < $1.version }
        var records = Array(delta.prefix(2))
        if tamper, let record = records.popLast() {
            tamper = false
            let change = record.change
            let altered = ConsoleMemoryChange(
                recordID: change.recordID, operationID: change.operationID, baseVersion: change.baseVersion,
                deleted: !change.deleted, sealed: change.sealed
            )
            records.append(.init(version: record.version, change: altered))
        }
        return ConsoleMemoryPage(
            generation: generation, publicKey: accountKey.publicKey, cursor: records.last?.version ?? revision,
            records: records, hasMore: delta.count > records.count
        )
    }
}

@Suite
struct MemoryReplicaTests {
    @Test
    func cloudResetNeverAutomaticallyReuploadsAnOfflineLibrary() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let accountID = UUID()
        let replica = try LocalLibrary(directory: root, accountID: accountID)
        let agent = LocalProfile(name: "Travel")
        try await replica.attach(UUID(), newVault: true)
        try await replica.save(agent)
        try await replica.setDraft("private", for: agent.id, chat: nil)
        try await replica.detach()
        #expect(try await !replica.catalog().attached)
        await #expect(throws: LocalFailure.remoteReset) {
            try await replica.attach(UUID(), newVault: false)
        }
        #expect(try await replica.catalog().profiles == [agent])
        try await replica.clearAccount()
        try await replica.setDraft("delayed save", for: agent.id, chat: nil)
        #expect(try await replica.draft(for: agent.id, chat: nil).isEmpty)
        try await replica.attach(UUID(), newVault: false)
        #expect(try await replica.catalog().profiles.isEmpty)
    }

    @Test
    func replayConflictsAndOfflineDeletion() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let accountID = UUID()
        let key = try LocalSyncKey.generate(for: accountID)
        let otherKey = try LocalSyncKey(accountID: accountID, code: key.recoveryCode)
        #expect(otherKey.publicKey == key.publicKey)
        let vault = TestVault()
        let transport: LocalSyncTransport = { request, signature in
            let body = String(decoding: try ConsoleWire.encode(request), as: UTF8.self)
            #expect(!body.contains("Private agent"))
            #expect(!body.contains("Private note"))
            #expect(!body.contains("Private chat"))
            #expect(!body.contains("Private workflow"))
            return try await vault.exchange(request, accountKey: key, signature: signature)
        }
        let a = try LocalLibrary(directory: root.appendingPathComponent("a"), accountID: accountID)
        let b = try LocalLibrary(directory: root.appendingPathComponent("b"), accountID: accountID)
        try await a.attach(vault.generation, newVault: true)
        try await b.attach(vault.generation, newVault: false)
        let agent = LocalProfile(name: "Private agent")
        try await a.save(agent)
        let chat = try await a.newConversation(for: agent.id)
        try await a.perform("Private chat", in: chat) { _ in "Private chat reply" }
        var note = LocalNote(agentID: agent.id, text: "Private note")
        try await a.save(note)
        try await a.save(LocalNote(agentID: agent.id, text: "Another note"))
        let skill = try LocalSkill(agentID: agent.id, markdown: "---\nname: study\ndescription: Help me.\n---\nPrivate workflow")
        try await a.install(skill)
        await vault.interrupt()
        await #expect(throws: LocalFailure.syncUnavailable) {
            try await a.synchronize(key: key, transport: transport)
        }
        #expect(try await a.catalog().pending == 4)
        let reopened = try LocalLibrary(directory: root.appendingPathComponent("a"), accountID: accountID)
        try await reopened.synchronize(key: key, transport: transport)
        #expect(try await reopened.catalog().pending == 0)
        await vault.corruptPage()
        await #expect(throws: LocalFailure.invalidChange) {
            try await b.synchronize(key: otherKey, transport: transport)
        }
        #expect(try await b.catalog().profiles.isEmpty)
        try await b.synchronize(key: otherKey, transport: transport)
        #expect(try await b.catalog().notes.count == 2)
        #expect(try await b.catalog().profiles == [agent])
        #expect(try await b.catalog().skills == [skill])
        try await b.uninstall(skill)
        try await b.synchronize(key: otherKey, transport: transport)
        try await reopened.synchronize(key: key, transport: transport)
        #expect(try await reopened.catalog().skills.isEmpty)
        #expect(try await b.conversations(for: agent.id).isEmpty)

        note.text = "Phone"
        try await reopened.save(note)
        note.text = "Tablet"
        try await b.save(note)
        try await reopened.synchronize(key: key, transport: transport)
        try await b.synchronize(key: otherKey, transport: transport)
        let conflict = try #require(try await b.catalog().conflicts.first)
        #expect(conflict.local.description == "Tablet")
        #expect(conflict.remote.description == "Phone")
        try await b.resolve(conflict, useLocal: true)
        try await b.synchronize(key: otherKey, transport: transport)
        try await reopened.synchronize(key: key, transport: transport)
        #expect(try await reopened.catalog().notes.contains(where: { $0.text == "Tablet" }))

        note.text = "Old offline update"
        try await reopened.save(note)
        try await b.forget(note.id)
        try await b.synchronize(key: otherKey, transport: transport)
        try await reopened.synchronize(key: key, transport: transport)
        #expect(try await reopened.catalog().notes.count == 1)
        #expect(try await reopened.catalog().pending == 0)
        #expect(try await reopened.catalog().conflicts.isEmpty)
    }

    @Test
    func keyCannotBeUsedWithAnotherAccountOrGeneration() throws {
        let key = try LocalSyncKey.generate(for: UUID())
        let wrong = try LocalSyncKey(accountID: UUID(), code: key.recoveryCode)
        let epoch = UUID()
        let profile = LocalProfile(name: "Profile")
        let change = try key.seal(.init(id: profile.id, value: .profile(profile), pending: UUID()), generation: epoch)
        #expect(throws: LocalFailure.invalidChange) { try wrong.open(change, generation: epoch) }
        #expect(throws: LocalFailure.invalidChange) { try key.open(change, generation: UUID()) }
        #expect(throws: LocalFailure.recoveryKey) { try LocalSyncKey(accountID: key.accountID, code: "short") }
    }
}
