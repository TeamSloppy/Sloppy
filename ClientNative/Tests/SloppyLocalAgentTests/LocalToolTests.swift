import Foundation
import Testing
import Protocols
@testable import SloppyLocalAgent

struct LocalToolTests {
    @Test func schemasAndSkillsLoad() throws {
        let tools = LocalToolInfo.all
        #expect(tools.count == Set(tools.map(\.name)).count)
        #expect(try tools.map { try $0.definition() }.count == tools.count)
        #expect(LocalSkill.builtIns.count == 20)
        #expect(LocalSkill.builtIns.contains { $0.name == "web-forms" })
        #expect(!tools.contains { ["runtime.exec", "browser.evaluate"].contains($0.name) })
    }

    @Test func permissionsIsolationAndFileBoundaries() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try LocalLibrary(directory: root)
        let profile = LocalProfile(name: "A"), other = LocalProfile(name: "B")
        try await library.save(profile)
        try await library.save(other)
        let foreign = LocalNote(agentID: other.id, text: "not visible")
        try await library.save(foreign)
        let catalog = try await library.catalog()
        let denied = LocalToolRouter(library: library, profile: profile, catalog: catalog, environment: .init())
        let save = ToolInvocationRequest(tool: "memory.save", arguments: ["note": .string("train")])
        #expect(await !denied.invoke(save).ok)
        #expect(try await library.catalog().notes.count == 1)
        let router = LocalToolRouter(library: library, profile: profile, catalog: catalog, environment: .init(approve: { _ in true }))
        #expect(await router.invoke(save).ok)
        #expect(await !router.invoke(.init(tool: "memory.delete", arguments: ["memory_id": .string(foreign.id.uuidString)])).ok)
        #expect(await router.invoke(.init(tool: "math.calculate", arguments: ["expression": .string("2*(7-1)")])).data == .number(12))
        #expect(await !router.invoke(.init(tool: "math.calculate", arguments: ["expression": .string("1/0")])).ok)
        #expect(await !router.invoke(.init(tool: "browser.read", arguments: [:])).ok)
        let path: LocalValue = .string("folder/hello.md")
        #expect(await router.invoke(.init(tool: "files.write", arguments: ["path": path, "content": .string("first")])).ok)
        #expect(await router.invoke(.init(tool: "files.edit", arguments: ["path": path, "old_text": .string("first"), "new_text": .string("second")])).ok)
        #expect(try await library.fileText("folder/hello.md", agentID: profile.id) == "second")
        #expect(try await library.files(for: other.id).isEmpty)
        let folder = await library.filesRoot.appendingPathComponent(profile.agentID)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("outside"), withDestinationURL: root)
        for attempt in ["../secret", "outside/secret", "/etc/test", ".hidden", "folder/../../secret"] {
            let result = await router.invoke(.init(tool: "files.write", arguments: ["path": .string(attempt), "content": .string("x")]))
            #expect(!result.ok)
        }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("secret").path))
    }

    @Test func customSkillRequiresConsentAndSurvivesReopening() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let accountID = UUID()
        let library = try LocalLibrary(directory: root, accountID: accountID)
        let agent = LocalProfile(name: "A")
        try await library.save(agent)
        let text = "---\nname: study\ndescription: Help me learn.\n---\nReview verbs."
        let call = ToolInvocationRequest(tool: "skills.install", arguments: ["markdown": .string(text)])
        let before = try await library.catalog()
        let denied = LocalToolRouter(library: library, profile: agent, catalog: before, environment: .init())
        #expect(await !denied.invoke(call).ok)
        let enabled = LocalToolRouter(library: library, profile: agent, catalog: before, environment: .init(approve: { _ in true }))
        #expect(await enabled.invoke(call).ok)
        let reopened = try LocalLibrary(directory: root, accountID: accountID)
        let catalog = try await reopened.catalog()
        #expect(catalog.skills.map(\.markdown) == [text])
        #expect(catalog.pending == 2)
        let selected = LocalToolRouter(library: library, profile: agent, catalog: catalog, environment: .init(selectedSkill: "study"))
        #expect(selected.instructions.contains("Review verbs."))
        let disabled = LocalToolRouter(library: library, profile: agent, catalog: catalog, environment: .init(disabledSkills: ["study"]))
        #expect(await !disabled.invoke(.init(tool: "skills.read", arguments: ["name": .string("study")])).ok)
    }
}
