import Foundation
import Testing
@testable import Protocols
@testable import sloppy

/// Keep these workloads runnable on the original scheduler for before/after comparisons.
@Suite
struct AutonomyBaselineTests {
    private func ticket(_ id: String, _ status: ProjectTaskStatus) -> ProjectTask {
        ProjectTask(id: id, title: id, description: "", priority: "medium", status: status.rawValue)
    }

    private func board(_ tasks: [ProjectTask]) -> ProjectRecord {
        ProjectRecord(
            id: "autonomy-\(UUID().uuidString)", name: "Test", description: "",
            channels: [ProjectChannel(id: "main", title: "Main", channelId: "test")],
            tasks: tasks, autopilotSettings: ProjectAutopilotSettings(enabled: true, defaultAgentId: "builder")
        )
    }

    @Test
    func distributeTwelveAssignmentsAcrossThreeEligibleAgents() async throws {
        let service = CoreService(config: .test, persistenceBuilder: InMemoryCorePersistenceBuilder())
        var project = board([])
        let nodes = (1...3).map { index in
            ActorNode(id: "actor-\(index)", displayName: "Agent \(index)", kind: .agent,
                      linkedAgentId: "agent-\(index)", channelId: "test")
        }
        project.actors = nodes.map(\.id)
        let byID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        for index in 1...12 {
            var task = ticket("job-\(index)", .ready)
            let route = await service.resolveFirstExecutor(project: project, task: task, nodesByID: byID, board: nil)
            task.claimedAgentId = try #require(route?.agentID)
            task.status = ProjectTaskStatus.inProgress.rawValue
            project.tasks.append(task)
        }
        let assignments = nodes.map { node in project.tasks.filter { $0.claimedAgentId == node.linkedAgentId }.count }
        #expect(assignments == [4, 4, 4])
    }

    @Test
    func maintenancePreservesParentsAndReclaimsOnlyMissingWorkers() async throws {
        let service = CoreService(config: .test, persistenceBuilder: InMemoryCorePersistenceBuilder())
        let parent = ticket("tracking", .inProgress)
        var child = ticket("child", .needsReview)
        child.parentTaskId = parent.id
        child.createdBy = "autopilot"
        let project = board([parent, child, ticket("lost", .inProgress)])
        await service.store.saveProject(project)
        let reclaimed = await service.reclaimStaleProjectTaskClaims(staleAfter: 60)
        #expect(reclaimed.map(\.id) == ["lost"])
    }

    @Test
    func dispatchDoesNotGenerateUnrelatedBulletins() async throws {
        let service = CoreService(config: .test, persistenceBuilder: InMemoryCorePersistenceBuilder())
        await service.waitForStartup()
        var project = board([ticket("queued", .ready)])
        project.autopilotSettings.enabled = false
        project.tasks[0].stageAssignments = TaskStageAssignments()
        await service.store.saveProject(project)
        let before = await service.runtime.bulletins().count
        await service.handleTaskBecameReady(projectID: project.id, taskID: "queued")
        let after = await service.runtime.bulletins().count
        #expect(after - before == 0)
        #expect(await service.store.project(id: project.id)?.tasks.first?.status == ProjectTaskStatus.blocked.rawValue)
    }

    @Test
    func goalIdentitySurvivesDecomposition() async throws {
        let service = CoreService(config: .test, persistenceBuilder: InMemoryCorePersistenceBuilder())
        var root = ticket("root", .backlog)
        root.initiativeID = "goal"
        var project = board([root])
        let plan = try ProjectAutopilotPlanner.decode(
            #"{"subtasks":[{"id":"a","title":"Build","description":"Build package"},{"id":"b","title":"Check","description":"Run tests","dependsOn":["a"]}]}"#
        )
        _ = await service.createAutopilotChildTasks(plan, rootIndex: 0, project: &project, capacity: 1)
        let linked = project.tasks.filter { $0.parentTaskId == root.id && $0.initiativeID == root.initiativeID }.count
        #expect(linked == 2)
    }
}
