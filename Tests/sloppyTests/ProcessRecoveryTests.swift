import Foundation
import Testing
@testable import Protocols
@testable import sloppy

@Suite
struct ProcessRecoveryTests {
    private func isolatedSpool() throws -> SessionProcessSpool {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let executable = try #require(SessionProcessSpool.coreExecutable)
        return SessionProcessSpool(directory: directory, executable: executable)
    }

    // The test releases the child only after it has verified the reattached handle.
    // The hard limit prevents orphaned children if the test process itself dies.
    private func command() -> (String, [String]) {
        #if os(Windows)
        return ("powershell.exe", ["-NoProfile", "-NonInteractive", "-Command",
            "Write-Output 'first'; for ($i=0; $i -lt 1800 -and !(Test-Path release); $i++) { Start-Sleep -Milliseconds 100 }; Write-Output 'last'; exit 7"])
        #else
        return ("/bin/sh", ["-c",
            "echo first; i=0; while [ ! -f release ] && [ $i -lt 1800 ]; do sleep 0.1; i=$((i+1)); done; echo last; exit 7"])
        #endif
    }

    @Test
    func restartRetainsIdentityOutputAndCompletion() async throws {
        let spool = try isolatedSpool()
        defer { try? FileManager.default.removeItem(at: spool.directory) }
        let first = SessionProcessRegistry(spool: spool)
        let cmd = command()
        let started = try await first.start(sessionID: "one", command: cmd.0, arguments: cmd.1, cwd: spool.directory.path,
                                            maxProcesses: 1, environmentOverrides: ["TEST_SECRET": "hidden-value"], captureOutput: true)
        let id = try #require(started.asObject?["processId"]?.asString)
        let second = SessionProcessRegistry(spool: spool)
        let resumed = try await second.status(sessionID: "one", processID: id)
        #expect(resumed.asObject?["pid"] == started.asObject?["pid"])
        #expect(await second.activeCount(sessionID: "one") == 1)
        #expect(await second.activeCount(sessionID: "another") == 0)
        await #expect(throws: SessionProcessRegistry.RegistryError.processNotFound) {
            _ = try await second.stop(sessionID: "another", processID: id)
        }
        await #expect(throws: SessionProcessRegistry.RegistryError.processLimitReached) {
            _ = try await second.start(sessionID: "one", command: cmd.0, arguments: cmd.1, cwd: spool.directory.path, maxProcesses: 1)
        }
        await #expect(throws: SessionProcessRegistry.RegistryError.waitTimedOut) {
            _ = try await second.wait(sessionID: "one", processID: id, timeoutMs: 1)
        }
        try Data().write(to: spool.directory.appendingPathComponent("release"))
        let final = try await second.wait(sessionID: "one", processID: id, timeoutMs: 15_000)
        #expect(final.asObject?["exitCode"]?.asInt == 7)
        let output = try #require(final.asObject?["outputTail"]?.asString)
        #expect(output.contains("first"))
        #expect(output.contains("last"))
        let persisted = try String(contentsOf: spool.directory.appendingPathComponent("\(id).json"), encoding: .utf8)
        #expect(!persisted.contains("hidden-value"))
        #expect(!persisted.contains("exit 7"))
        let third = SessionProcessRegistry(spool: spool)
        #expect(try await third.wait(sessionID: "one", processID: id, timeoutMs: 10) == final)
        await third.cleanup(sessionID: "one")
        #expect(spool.records().isEmpty)
    }

    @Test
    func launchManagerReattachesAndStopsThePersistedRun() async throws {
        let spool = try isolatedSpool()
        defer { try? FileManager.default.removeItem(at: spool.directory) }
        let first = SessionProcessRegistry(spool: spool)
        let cmd = command()
        let started = try await first.start(sessionID: "launch-web", command: cmd.0, arguments: cmd.1,
                                            cwd: spool.directory.path, maxProcesses: 1, captureOutput: true)
        let pid = try #require(started.asObject?["pid"]?.asInt)
        let store = DefaultCorePersistenceBuilder().makeStore(config: .test)
        var saved = LaunchSessionState(agentID: "builder", sessionID: "chat")
        let configuration = LaunchConfiguration(
            id: "site", agentID: "builder", sessionID: "chat", hostName: "local",
            request: .init(name: "Preview", target: "Website", platform: .web, checkoutPath: spool.directory.path),
            updatedAt: Date()
        )
        saved.configurations = [configuration]
        saved.runs = [.init(id: "web", configurationID: configuration.id, configuration: configuration,
                            status: .running, buildSucceeded: true, launchSucceeded: true,
                            logs: "Build complete\n$ preview\n", processID: pid, startedAt: Date())]
        try await store.saveLaunchSession(saved)
        let second = SessionProcessRegistry(spool: spool)
        let manager = LaunchRunService(store: store, processes: second)
        let state = try await manager.state(agentID: "builder", sessionID: "chat")
        #expect(state.runs.first?.status == .running)
        #expect(state.runs.first?.processID == pid)
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        var logs = ""
        while !logs.contains("first"), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
            logs = try await manager.state(agentID: "builder", sessionID: "chat").runs.first?.logs ?? ""
        }
        #expect(logs.contains("Build complete"))
        #expect(logs.contains("first"))
        let stopped = try await manager.stop(agentID: "builder", sessionID: "chat", runID: "web")
        #expect(stopped.runs.first?.status == .stopped)
        #expect(await second.activeCount(sessionID: "launch-web") == 0)
    }

    @Test
    func emergencyStopAfterRestartOnlyStopsTheChosenProjectsCommands() async throws {
        let config = CoreConfig.test
        let service = CoreService(config: config)
        await service.waitForStartup()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cmd = command()
        for id in ["first", "other"] {
            await service.store.saveProject(.init(id: id, name: id, description: "", channels: [], tasks: []))
            let context = await service.toolExecution.makeContext(
                agentID: "builder", sessionID: id, policy: .init(), currentDirectoryURL: directory,
                environmentOverrides: ["SLOPPY_KANBAN_PROJECT": id, "SLOPPY_KANBAN_TASK": "same-task"]
            )
            let started = await RuntimeProcessTool().invoke(arguments: [
                "action": .string("start"), "command": .string(cmd.0),
                "arguments": .array(cmd.1.map(JSONValue.string))
            ], context: context)
            try #require(started.ok)
        }
        let next = CoreService(config: config)
        await next.waitForStartup()
        let processes = await next.toolExecution.processRegistry
        #expect(await processes.activeCount(sessionID: "first") == 1)
        let result = try await next.emergencyStopProject(projectID: "first")
        #expect(result.warnings.isEmpty)
        #expect(await processes.activeCount(sessionID: "first") == 0)
        #expect(await processes.activeCount(sessionID: "other") == 1)
        await processes.shutdown()
    }

    @Test
    func recoveredCommandsAreStoppableWithoutTrustingSavedPIDs() async throws {
        let spool = try isolatedSpool()
        defer { try? FileManager.default.removeItem(at: spool.directory) }
        let first = SessionProcessRegistry(spool: spool)
        let cmd = command()
        let started = try await first.start(sessionID: "control", command: cmd.0, arguments: cmd.1, cwd: spool.directory.path,
                                            maxProcesses: 1, captureOutput: true)
        let id = try #require(started.asObject?["processId"]?.asString)
        let second = SessionProcessRegistry(spool: spool)
        let stopped = try await second.stop(sessionID: "control", processID: id)
        #expect(stopped.asObject?["running"] == .bool(false))
        #expect(stopped.asObject?["exitCode"]?.asInt != nil)
        #expect(await second.activeCount(sessionID: "control") == 0)
        await second.shutdown()
        #expect(spool.records().isEmpty)
    }
}
