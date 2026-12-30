import Foundation
import Testing
@testable import SloppyLocalAgent

@Suite
struct LocalLibraryTests {
    @Test
    func importOnlyAddsNewItemsAndDraftsStayOnTheirOwnDevice() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try LocalLibrary(directory: root)
        let first = SelectedMemory(sourceID: "one", text: "First", kind: .fact)
        let second = SelectedMemory(sourceID: "two", text: "Second", kind: .fact)
        let result = try await library.importAgent(source: "core", remoteID: "bot", name: "Original", items: [first, second])
        let agent = result.profile
        let chat = try await library.newConversation(for: agent.id)
        try await library.setDraft("private local draft", for: agent.id, chat: chat)
        try await library.setDraft("new conversation", for: agent.id, chat: nil)
        var catalog = try await library.catalog()
        var editing = try #require(catalog.notes.first { $0.text == "First" })
        editing.text = "Edited here"
        try await library.save(editing)
        try await library.forget(try #require(catalog.notes.first { $0.text == "Second" }).id)
        let third = SelectedMemory(sourceID: "long", text: String(repeating: "字", count: 2400), kind: .fact)
        let opened = try LocalLibrary(directory: root)
        let imported = try await opened.importAgent(
            source: "core", remoteID: "bot", name: "Changed", items: [first, second, third]
        )
        #expect(imported.added == 2 && imported.profile == agent)
        catalog = try await opened.catalog()
        #expect(catalog.notes.count == 3)
        #expect(catalog.notes.contains(where: { $0.text == "Edited here" }))
        #expect(try await opened.draft(for: agent.id, chat: chat) == "private local draft")
        #expect(try await opened.draft(for: agent.id, chat: nil) == "new conversation")
        let account = try LocalLibrary(directory: root, accountID: UUID())
        try await account.copyFromDevice(opened, agentID: agent.id)
        #expect(try await account.draft(for: agent.id, chat: nil).isEmpty)
        try await opened.delete(chat)
        #expect(try await opened.draft(for: agent.id, chat: chat).isEmpty)
    }

    @Test
    func memorySurvivesRelaunchWhileHistoryRemainsPrivate() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try LocalLibrary(directory: root)
        let profile = LocalProfile(name: "Travel", instructions: "Help with trips")
        let other = LocalProfile(name: "Books")
        try await library.save(profile)
        try await library.save(other)
        let note = LocalNote(agentID: profile.id, text: "Prefer trains", kind: .preference)
        try await library.save(note)
        let chat = try await library.newConversation(for: profile.id)
        try await library.perform("Osaka", in: chat) { turn in
            #expect(turn.notes.map(\.text) == ["Prefer trains"])
            return "Kyoto"
        }
        let opened = try LocalLibrary(directory: root)
        #expect(try await opened.conversations(for: profile.id).map(\.id) == [chat.id])
        #expect(try await opened.messages(in: chat).map(\.text) == ["Osaka", "Kyoto"])
        let newChat = try await opened.newConversation(for: profile.id)
        try await opened.perform("Plan a trip", in: newChat) { turn in
            #expect(turn.history.events.compactMap(\.message).isEmpty)
            #expect(turn.notes.first?.text == "Prefer trains")
            return "Which day?"
        }
        let otherChat = try await opened.newConversation(for: other.id)
        try await opened.perform("Reading", in: otherChat) { turn in
            #expect(turn.notes.isEmpty)
            return "Novels?"
        }
        try await opened.forget(note.id)
        try await opened.perform("New preference", in: chat) { turn in
            #expect(turn.notes.isEmpty)
            #expect(turn.history.events.compactMap(\.message).count == 2)
            return "OK"
        }
        let account = try LocalLibrary(directory: root, accountID: UUID())
        try await account.copyFromDevice(opened, agentID: profile.id)
        #expect(try await account.catalog().profiles == [profile])
        #expect(try await account.conversations(for: profile.id).isEmpty)
        #expect(try await account.catalog().pending == 1)
        #expect(try await opened.catalog().pending == 0)
    }

    @Test
    func interruptedTurnRetriesExactlyOnce() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try LocalLibrary(directory: root)
        let profile = LocalProfile(name: "Test")
        try await library.save(profile)
        let chat = try await library.newConversation(for: profile.id)
        await #expect(throws: LocalFailure.interrupted) {
            try await library.perform("Keep this", in: chat) { _ in throw LocalFailure.interrupted }
        }
        let reopened = try LocalLibrary(directory: root)
        try await reopened.perform(nil, in: chat) { turn in
            #expect(turn.prompt == "Keep this")
            #expect(turn.history.events.compactMap(\.message).isEmpty)
            return "Saved"
        }
        #expect(try await reopened.messages(in: chat).map(\.text) == ["Keep this", "Saved"])
        await #expect(throws: LocalFailure.missingChat) {
            try await reopened.perform(nil, in: chat) { _ in "Duplicate" }
        }
        try await reopened.delete(chat)
        #expect(try await reopened.conversations(for: profile.id).isEmpty)
    }
}
