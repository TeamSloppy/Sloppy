import Foundation
import Testing
@testable import SloppyClientCore

struct CoreMemoryPreviewTests {
    private let agent = APIAgentRecord(id: "one", displayName: "One")
    private let config = CoreMemoryPreview.Configuration(
        agentId: "one", documents: .init(
            memoryMarkdown: "Saved document", userMarkdown: nil, friendReminderMarkdown: nil,
            identityMarkdown: nil, soulMarkdown: nil, agentsMarkdown: nil
        )
    )

    @Test
    func allPagesOnlyContainDurablePersonalMemories() async throws {
        let pages = [
            [
                record("a", scope: "agent"), record("b", scope: "channel"),
                record("c", scope: "global"), record("d", scope: "project")
            ],
            [
                record("e", scope: "agent", owner: "two"), record("f", scope: "agent", expires: Date()),
                record("g", scope: "agent", category: "temporary"), record("h", scope: "agent")
            ]
        ]
        let result = try await CoreMemoryPreview.load(agent: agent, config: config) { offset in
            try #require(offset == 0 || offset == 4)
            return .init(agentId: "one", items: pages[offset / 4], offset: offset, total: 8)
        }
        #expect(result.items.map(\.text) == ["Saved document", "a", "h"])
    }

    @Test
    func refusesPartialOrWrongAgentPreview() async {
        await #expect(throws: CoreMemoryPreview.TransferError.self) {
            _ = try await CoreMemoryPreview.load(agent: agent, config: config) { _ in
                .init(agentId: "one", items: [], offset: 0, total: 10)
            }
        }
        await #expect(throws: CoreMemoryPreview.TransferError.self) {
            _ = try await CoreMemoryPreview.load(agent: agent, config: config) { _ in
                .init(agentId: "two", items: [], offset: 0, total: 0)
            }
        }
    }

    private func record(
        _ id: String, scope: String, owner: String = "one", expires: Date? = nil, category: String = "persistent"
    ) -> CoreMemoryPreview.Page.Record {
        .init(id: id, scope: .init(type: scope, id: owner), note: id, memoryClass: "semantic",
              kind: "fact", derivedCategory: category, expiresAt: expires)
    }
}
