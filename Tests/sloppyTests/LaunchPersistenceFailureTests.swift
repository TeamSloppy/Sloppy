import Foundation
import Testing
import Protocols
@testable import sloppy
#if canImport(CSQLite3)
import CSQLite3

@Test func launchStorageFailureNeverLeavesDeadProcessReportedAsRunning() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = root.appendingPathComponent("launch.sqlite").path
    let store = SQLiteStore(path: path, schemaSQL: "")
    let service = LaunchRunService(store: store, processes: SessionProcessRegistry())
    // Keep the build alive until the fault is injected, even under a loaded parallel test runner.
    #if os(Windows)
    let build = LaunchCommand(executable: "powershell.exe", arguments: ["-NoProfile", "-NonInteractive", "-Command",
        "Set-Content started 1; for ($i=0; $i -lt 200 -and !(Test-Path release); $i++) { Start-Sleep -Milliseconds 50 }; Write-Output build-finished"])
    let launch = LaunchCommand(executable: "cmd.exe", arguments: ["/d", "/c", "echo 1 > should-not-launch"])
    #else
    let build = LaunchCommand(executable: "/bin/sh", arguments: ["-c",
        "touch started; i=0; while [ ! -f release ] && [ $i -lt 200 ]; do sleep 0.05; i=$((i+1)); done; echo build-finished"])
    let launch = LaunchCommand(executable: "/usr/bin/touch", arguments: ["should-not-launch"])
    #endif
    let configuration = LaunchConfiguration(id: "storage-failure", agentID: "agent", sessionID: "chat", hostName: "Test Mac",
        request: .init(name: "Web", target: "web", platform: .web, checkoutPath: root.path,
                       build: [build], launch: launch, webPort: 49203), updatedAt: Date())
    _ = try await service.configure(configuration)
    _ = try await service.start(configuration: configuration, environment: [:], timeoutMs: 15_000, maxProcesses: 2)
    for _ in 0..<600 {
        if FileManager.default.fileExists(atPath: root.appendingPathComponent("started").path) { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(FileManager.default.fileExists(atPath: root.appendingPathComponent("started").path))
    var database: OpaquePointer?
    #expect(sqlite3_open(path, &database) == SQLITE_OK)
    defer { sqlite3_close(database) }
    sqlite3_busy_timeout(database, 2_000)
    try #require(sqlite3_exec(database, "DROP TABLE session_launch_state", nil, nil, nil) == SQLITE_OK)
    try Data().write(to: root.appendingPathComponent("release"))
    for _ in 0..<100 {
        if try await service.state(agentID: "agent", sessionID: "chat").runs.first?.status == .failed { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    let state = try await service.state(agentID: "agent", sessionID: "chat")
    #expect(state.runs.first?.status == .failed)
    #expect(state.runs.first?.error != nil)
    #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("should-not-launch").path))
}
#endif
