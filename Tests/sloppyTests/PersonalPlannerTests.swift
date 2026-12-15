import Foundation
import Protocols
import Testing
@testable import sloppy

@Suite struct PersonalPlannerTests {
    private let start = Date(timeIntervalSince1970: 1_798_000_000)

    @Test func onlyAuthenticatedPersonalTurnsCanUseAgentTools() {
        var conversation = LongChatConversation(agentId: "agent", userId: "alice", sessionId: "session", assignments: [])
        var turn = LongChatFileStore.Turn(id: "turn", agentId: "agent", sessionId: "session",
                                        request: .init(userId: "alice", content: "synthetic"), isNotification: false)
        #expect(!CoreService.hasPlannerAccess(turn, conversation: conversation))
        turn.authenticatedPlannerOwner = "bob"
        #expect(!CoreService.hasPlannerAccess(turn, conversation: conversation))
        turn.authenticatedPlannerOwner = "alice"
        #expect(CoreService.hasPlannerAccess(turn, conversation: conversation))
        turn.isNotification = true
        #expect(!CoreService.hasPlannerAccess(turn, conversation: conversation))
        turn.isNotification = false
        turn.goalId = "goal"
        #expect(!CoreService.hasPlannerAccess(turn, conversation: conversation))
        turn.goalId = nil
        conversation.projectId = "shared-project"
        #expect(!CoreService.hasPlannerAccess(turn, conversation: conversation))
    }

    @Test func apiRequiresAuthenticationAndProtectsPlannerFromOpaqueOrigins() async throws {
        var config = CoreConfig.test
        config.ui.dashboardAuth = .init(enabled: true, token: "fixture-token")
        defer { try? FileManager.default.removeItem(at: config.resolvedWorkspaceRootURL()) }
        let service = CoreService(config: config)
        let router = CoreRouter(service: service)
        let path = "/v1/planner"
        let auth = ["authorization": "Bearer fixture-token", "content-type": "application/json"]
        let denied = await router.handle(method: "GET", path: path, body: nil)
        #expect(denied.status == 401)
        let opaque = await router.handle(method: "GET", path: path, body: nil,
                                         headers: auth.merging(["origin": "null"]) { first, _ in first })
        #expect(opaque.status == 403)
        let response = await router.handle(method: "POST", path: path + "/items",
                                           body: Data(#"{"title":"Fixture"}"#.utf8), headers: auth)
        #expect(response.status == 200)
        let item = try JSONDecoder().decode(PlannerItem.self, from: response.body)
        let read = await router.handle(method: "GET", path: path, body: nil, headers: auth)
        #expect(read.status == 200)
        #expect(read.headers["cache-control"] == "no-store")
        #expect(try JSONDecoder().decode(PlannerSnapshot.self, from: read.body).items.map(\.id).contains(item.id))
        await service.shutdownChannelPlugins()
    }

    @Test func restartReconcilesExactlyOnceAndDoesNotCrossOwners() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let end = start.addingTimeInterval(3600)
        let before = PersonalPlanner(directory: root, now: { start })
        let item = try await before.create(.init(title: "Draft", slot: .init(start: start, end: end, timeZone: "Europe/Berlin")), owner: "alice")
        try await before.reconcile()
        #expect(try await before.snapshot(owner: "alice").reminders.isEmpty)

        let after = PersonalPlanner(directory: root, now: { end })
        await after.start()
        await after.stop()
        let delivered = try #require(try await after.snapshot(owner: "alice").reminders.first)
        #expect(delivered.itemId == item.id)
        #expect(delivered.dueAt == end)
        let restarted = PersonalPlanner(directory: root, now: { end })
        try await restarted.reconcile()
        #expect(try await restarted.snapshot(owner: "alice").reminders.map(\.id) == [delivered.id])
        #expect(try await restarted.snapshot(owner: "bob").items.isEmpty)
        #expect(try await restarted.snapshot(owner: "bob").reminders.isEmpty)
        await #expect(throws: PersonalPlanner.Failure.notFound) {
            _ = try await restarted.complete(.init(revision: item.revision, completed: true), id: item.id, owner: "bob")
        }
    }

    @Test func movingAndCompletingCancelObsoleteReminderAndStaleWrites() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let end = start.addingTimeInterval(3600)
        let nextEnd = end.addingTimeInterval(3600)
        let planner = PersonalPlanner(directory: root, now: { end })
        let task = try await planner.create(.init(title: "Task", slot: .init(start: start, end: end, timeZone: "UTC")), owner: "local")
        try await planner.reconcile()
        #expect(try await planner.snapshot(owner: "local").reminders.count == 1)
        let moved = try await planner.reschedule(.init(revision: task.revision, slot: .init(start: end, end: nextEnd, timeZone: "UTC")), id: task.id, owner: "local")
        try await planner.reconcile()
        #expect(try await planner.snapshot(owner: "local").reminders.isEmpty)
        await #expect(throws: PersonalPlanner.Failure.conflict) {
            _ = try await planner.complete(.init(revision: task.revision, completed: true), id: task.id, owner: "local")
        }
        _ = try await planner.complete(.init(revision: moved.revision, completed: true), id: task.id, owner: "local")
        let restarted = PersonalPlanner(directory: root, now: { nextEnd })
        try await restarted.reconcile()
        #expect(try await restarted.snapshot(owner: "local").reminders.isEmpty)
        #expect(try await restarted.snapshot(owner: "local").items.first?.completed == true)
    }

    @Test func distinctDSTInstantsAreNotComparedAsWallClockStrings() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let formatter = ISO8601DateFormatter()
        let first = try #require(formatter.date(from: "2026-11-01T01:30:00-04:00"))
        let second = try #require(formatter.date(from: "2026-11-01T01:30:00-05:00"))
        let planner = PersonalPlanner(directory: root, now: { second })
        _ = try await planner.create(.init(title: "DST", slot: .init(start: first, end: second, timeZone: "America/New_York")), owner: "alice")
        try await planner.reconcile()
        #expect(try await planner.snapshot(owner: "alice").reminders.first?.dueAt == second)
    }
}
