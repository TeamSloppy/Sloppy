import Foundation
import Testing
import AgentRuntime
@testable import Protocols
@testable import sloppy

/// Uses APIs shared by both scheduler versions. The executor intentionally
/// holds each slot so the measurement covers dispatch, not model latency.
struct AutonomyWaitingExecutor: WorkerExecutor {
    func execute(workerId: String, spec: WorkerTaskSpec) async throws -> WorkerExecutionResult {
        .waitingForRoute(report: "Holding the worker")
    }

    func route(workerId: String, spec: WorkerTaskSpec, message: String) async throws -> WorkerRouteExecutionResult {
        .waitingForRoute(report: nil)
    }

    func cancel(workerId: String, spec: WorkerTaskSpec) async {}
}

@Suite
struct AutonomyWakeTests {
    @Test
    func dependencyFanOutWithoutMaintenance() async throws {
        let service = CoreService(config: .test)
        await service.waitForStartup()
        await service.runtime.updateWorkerExecutor(AutonomyWaitingExecutor())
        let prerequisite = ProjectTask(id: "first", title: "First", description: "", priority: "medium", status: "in_progress")
        let children = (1...10).map { index in
            ProjectTask(id: "item-\(index)", title: "Check \(index)", description: "",
                        priority: "medium", status: "backlog", dependsOnTaskIds: [prerequisite.id])
        }
        let project = ProjectRecord(
            id: "fanout", name: "Fan out", description: "",
            channels: [.init(id: "main", title: "Main", channelId: "channel")], tasks: [prerequisite] + children,
            autopilotSettings: .init(enabled: true, mode: .parallel, defaultAgentId: "builder", maxParallelTasks: children.count)
        )
        await service.store.saveProject(project)
        // Use the short measurement window only in isolated benchmark runs. The full Swift
        // suite can suspend a test while thousands of other tests compete for the executor.
        let benchmark = ProcessInfo.processInfo.environment["SLOPPY_AUTONOMY_BENCHMARK"] == "1"
        let start = ContinuousClock.now
        _ = try await service.updateProjectTask(projectID: project.id, taskID: prerequisite.id, request: .init(status: "done"))
        var workers = await service.runtime.workerSnapshots()
        while workers.count < children.count, ContinuousClock.now < start.advanced(by: .seconds(benchmark ? 5 : 120)) {
            try await Task.sleep(for: .milliseconds(10))
            workers = await service.runtime.workerSnapshots()
        }
        let elapsed = start.duration(to: .now)
        let unique = Set(workers.map(\.taskId))
        print("Autonomy fan-out: \(unique.count)/\(children.count) tasks, \(workers.count) workers, elapsed \(elapsed)")
        #expect(unique == Set(children.map(\.id)))
        #expect(workers.count == children.count)
        #expect(await service.runtime.bulletins().isEmpty)
    }
}
