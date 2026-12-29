import Foundation
import Protocols
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

actor SessionProcessRegistry {
    enum RegistryError: Error, Equatable {
        case processLimitReached
        case processNotFound
        case waitTimedOut
        case invalidPayload
        case launchFailed
        case sessionClosing
    }

    private struct ManagedProcess {
        let id: String
        let command: String
        let arguments: [String]
        let cwd: String?
        let process: Process
        let startedAt: Date
        var finishedAt: Date?
        var exitCode: Int32?
        var outputBuffer: ProcessOutputBuffer?
        var outputPipe: Pipe?
        var outputReader: ProcessPipeReader?
        var ownsProcessGroup: Bool
    }

    private struct ProcessKey: Hashable {
        let sessionID: String
        let processID: String
    }

    private typealias Waiter = AsyncThrowingStream<JSONValue, Error>.Continuation
    private var waiters: [ProcessKey: [UUID: Waiter]] = [:]
    private var closingSessions: Set<String> = []
    private var processesBySession: [String: [String: ManagedProcess]] = [:]
    private var spool: SessionProcessSpool?
    private var starting: [ProcessKey: Task<SessionProcessSpool.Receipt, Error>] = [:]
    private var argumentsByID: [String: [String]] = [:]

    init(spool: SessionProcessSpool? = nil) {
        self.spool = spool
    }

    func switchWorkspace(to root: URL) async {
        guard let current = spool else { return }
        let next = root.appendingPathComponent("runtime/processes", isDirectory: true)
        guard current.directory != next else { return }
        await shutdown()
        argumentsByID.removeAll()
        spool = SessionProcessSpool(directory: next, executable: current.executable)
    }

    func recoverableProcess(sessionID: String, pid: Int?) -> SessionProcessSpool.Receipt? {
        guard let spool else { return nil }
        return spool.records(sessionID: sessionID).first { pid == nil || $0.pid == pid }
    }

    /// A recovered worker no longer has a live Core session registration. Only
    /// contact its own supervisor and leave the final receipt available for inspection.
    func stopProjectCommands(projectID: String, taskID: String? = nil) async -> [String] {
        guard let spool else { return [] }
        var warnings: [String] = []
        for receipt in spool.records() where receipt.finishedAt == nil {
            guard let owner = receipt.owner, owner.projectID == projectID,
                  taskID == nil || owner.taskID == taskID else { continue }
            if let stopped = try? await spool.stop(receipt), stopped.finishedAt != nil { continue }
            warnings.append("Task \(owner.taskID) could not confirm the stop of process \(receipt.id).")
        }
        return warnings
    }

    func activeCount(sessionID: String) -> Int {
        if let spool {
            var ids = Set(spool.records(sessionID: sessionID).filter(\.running).map(\.id))
            ids.formUnion(starting.keys.filter { $0.sessionID == sessionID }.map(\.processID))
            return ids.count
        }
        let processes = normalizedSessionProcesses(sessionID: sessionID)
        return processes.values.filter(\.process.isRunning).count
    }

    func start(
        sessionID: String,
        command: String,
        arguments: [String],
        cwd: String?,
        maxProcesses: Int,
        environmentOverrides: [String: String] = [:],
        captureOutput: Bool = false,
        owner: ProjectTaskKey? = nil
    ) async throws -> JSONValue {
        guard !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RegistryError.invalidPayload
        }

        guard !closingSessions.contains(sessionID) else { throw RegistryError.sessionClosing }
        let current = activeCount(sessionID: sessionID)
        if current >= maxProcesses {
            throw RegistryError.processLimitReached
        }

        if let spool {
            let id = "proc-\(UUID().uuidString.lowercased())"
            let key = ProcessKey(sessionID: sessionID, processID: id)
            let request = SessionProcessSpool.Request(
                directory: spool.directory, id: id, sessionID: sessionID, owner: owner, command: command,
                arguments: arguments, cwd: cwd, environmentOverrides: environmentOverrides, captureOutput: captureOutput
            )
            let launch = Task { try await spool.launch(request) }
            starting[key] = launch
            defer { starting[key] = nil }
            let receipt: SessionProcessSpool.Receipt
            do { receipt = try await launch.value }
            catch { throw RegistryError.launchFailed }
            guard !closingSessions.contains(sessionID), !Task.isCancelled else {
                _ = try? await spool.stop(receipt)
                throw RegistryError.sessionClosing
            }
            argumentsByID[id] = arguments
            return receipt.payload(arguments: arguments)
        }

        let process = Process()
        try PlatformProcess.configure(process, command: command, arguments: arguments,
                                      environment: childProcessEnvironment(overrides: environmentOverrides))
        let outputBuffer = captureOutput ? ProcessOutputBuffer(maxBytes: 256 * 1024, keepsTail: true) : nil
        let outputPipe = captureOutput ? Pipe() : nil
        let outputReader: ProcessPipeReader?
        if let outputPipe, let outputBuffer {
            let reader = ProcessPipeReader(handle: outputPipe.fileHandleForReading, buffer: outputBuffer)
            outputReader = reader
            outputPipe.fileHandleForReading.readabilityHandler = { _ in reader.drain() }
            process.standardOutput = outputPipe
            process.standardError = outputPipe
        } else {
            outputReader = nil
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
        }

        if let cwd, !cwd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            process.currentDirectoryURL = URL(fileURLWithPath: cwd, isDirectory: true)
        }

        process.environment = childProcessEnvironment(overrides: environmentOverrides)

        let id = "proc-\(UUID().uuidString.lowercased())"
        let key = ProcessKey(sessionID: sessionID, processID: id)
        process.terminationHandler = { [weak self] process in
            let status = process.terminationStatus
            Task { await self?.processDidExit(key, status: status) }
        }
        do {
            try process.run()
        } catch {
            outputPipe?.fileHandleForReading.readabilityHandler = nil
            outputReader?.stop()
            throw RegistryError.launchFailed
        }
        try? outputPipe?.fileHandleForWriting.close()

        let now = Date()
        let managed = ManagedProcess(
            id: id,
            command: command,
            arguments: arguments,
            cwd: cwd,
            process: process,
            startedAt: now,
            finishedAt: nil,
            exitCode: nil,
            outputBuffer: outputBuffer,
            outputPipe: outputPipe,
            outputReader: outputReader,
            ownsProcessGroup: ownsProcessGroup(process, captureOutput: captureOutput)
        )
        processesBySession[sessionID, default: [:]][id] = managed

        return .object([
            "processId": .string(id),
            "pid": .number(Double(process.processIdentifier)),
            "running": .bool(true),
            "startedAt": .string(iso8601(now))
        ])
    }

    func wait(sessionID: String, processID: String, timeoutMs: Int) async throws -> JSONValue {
        try Task.checkCancellation()
        if let spool {
            let receipt = try await spool.wait(processID, sessionID: sessionID, timeoutMs: timeoutMs)
            return receipt.payload(arguments: argumentsByID[processID] ?? [], output: spool.output(receipt))
        }
        let key = ProcessKey(sessionID: sessionID, processID: processID)
        guard let process = processesBySession[sessionID]?[processID] else {
            throw RegistryError.processNotFound
        }
        if process.exitCode != nil {
            return completionPayload(process, sessionID: sessionID)
        }

        let id = UUID()
        let (stream, waiter) = AsyncThrowingStream<JSONValue, Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
        waiters[key, default: [:]][id] = waiter
        let timeout = Task {
            do { try await Task.sleep(for: .milliseconds(timeoutMs)) }
            catch { return }
            waiter.finish(throwing: RegistryError.waitTimedOut)
        }
        defer {
            timeout.cancel()
            waiters[key]?.removeValue(forKey: id)
            if waiters[key]?.isEmpty == true { waiters.removeValue(forKey: key) }
        }
        return try await withTaskCancellationHandler {
            var iterator = stream.makeAsyncIterator()
            let result = try await iterator.next()
            try Task.checkCancellation()
            guard let result else { throw RegistryError.processNotFound }
            return result
        } onCancel: {
            // Resume the caller explicitly even when cancellation races the first
            // iterator.next(). Cancelling a waiter never stops its shared process.
            waiter.finish(throwing: CancellationError())
        }
    }

    private func processDidExit(_ key: ProcessKey, status: Int32) {
        guard var process = processesBySession[key.sessionID]?[key.processID] else { return }
        process.outputPipe?.fileHandleForReading.readabilityHandler = nil
        process.outputReader?.stop()
        process.finishedAt = Date()
        process.exitCode = status
        processesBySession[key.sessionID]?[key.processID] = process
        if let listeners = waiters.removeValue(forKey: key) {
            let result = completionPayload(process, sessionID: key.sessionID)
            for listener in listeners.values {
                listener.yield(result)
                listener.finish()
            }
        }
    }

    private func completionPayload(_ process: ManagedProcess, sessionID: String) -> JSONValue {
        var payload = processPayload(process).asObject ?? [:]
        payload["outputTail"] = .string(output(sessionID: sessionID, processID: process.id))
        return .object(payload)
    }

    func output(sessionID: String, processID: String) -> String {
        if let spool, let receipt = spool.read(processID, sessionID: sessionID) {
            return spool.output(receipt)
        }
        guard let buffer = processesBySession[sessionID]?[processID]?.outputBuffer else { return "" }
        let snapshot = buffer.snapshot()
        return String(decoding: snapshot.data, as: UTF8.self) + (snapshot.truncated ? "\n[Output truncated]\n" : "")
    }

    func status(sessionID: String, processID: String) throws -> JSONValue {
        if let spool {
            guard let receipt = spool.read(processID, sessionID: sessionID) else { throw RegistryError.processNotFound }
            return receipt.payload(arguments: argumentsByID[processID] ?? [])
        }
        guard let process = processesBySession[sessionID]?[processID] else {
            throw RegistryError.processNotFound
        }
        return processPayload(refreshed(process))
    }

    func stop(sessionID: String, processID: String) async throws -> JSONValue {
        if let spool {
            guard let receipt = spool.read(processID, sessionID: sessionID) else { throw RegistryError.processNotFound }
            let final = try await spool.stop(receipt)
            return final.payload(arguments: argumentsByID[processID] ?? [])
        }
        let sessionProcesses = normalizedSessionProcesses(sessionID: sessionID)
        guard let process = sessionProcesses[processID] else {
            throw RegistryError.processNotFound
        }

        #if !os(Windows)
        if process.ownsProcessGroup {
            // Foundation creates a new process group; confirm ownership before signalling descendants.
            kill(-process.process.processIdentifier, SIGTERM)
        } else if process.process.isRunning && process.outputBuffer != nil {
            await terminateLaunchDescendants(process.process.processIdentifier)
        }
        if process.process.isRunning { await terminateProcess(process.process) }
        if process.ownsProcessGroup { kill(-process.process.processIdentifier, SIGKILL) }
        #else
        if process.process.isRunning { await terminateProcess(process.process) }
        #endif
        return processPayload(refreshed(processesBySession[sessionID]?[processID] ?? process))
    }

    func list(sessionID: String) -> JSONValue {
        if let spool {
            return .array(spool.records(sessionID: sessionID).map { $0.payload(arguments: argumentsByID[$0.id] ?? []) })
        }
        let sessionProcesses = normalizedSessionProcesses(sessionID: sessionID)
        let items = sessionProcesses.values
            .sorted { $0.startedAt > $1.startedAt }


        return .array(items.map(processPayload))
    }

    func cleanup(sessionID: String) async {
        if let spool {
            guard closingSessions.insert(sessionID).inserted else { return }
            defer { closingSessions.remove(sessionID) }
            for (key, launch) in starting where key.sessionID == sessionID {
                _ = try? await launch.value
            }
            for receipt in spool.records(sessionID: sessionID) {
                if let final = try? await spool.stop(receipt) { spool.remove(final) }
                argumentsByID[receipt.id] = nil
            }
            return
        }
        guard let sessionProcesses = processesBySession[sessionID], closingSessions.insert(sessionID).inserted else {
            return
        }
        defer { closingSessions.remove(sessionID) }
        for process in sessionProcesses.values where process.process.isRunning || process.ownsProcessGroup {
            _ = try? await stop(sessionID: sessionID, processID: process.id)
        }
        for process in sessionProcesses.values {
            process.outputPipe?.fileHandleForReading.readabilityHandler = nil
            process.outputReader?.stop()
            let key = ProcessKey(sessionID: sessionID, processID: process.id)
            waiters.removeValue(forKey: key)?.values.forEach { $0.finish() }
        }
        processesBySession.removeValue(forKey: sessionID)
    }

    func shutdown() async {
        if let spool {
            let sessions = Set(spool.records().map(\.sessionID)).union(starting.keys.map(\.sessionID))
            for sessionID in sessions { await cleanup(sessionID: sessionID) }
            return
        }
        for sessionID in Array(processesBySession.keys) {
            await cleanup(sessionID: sessionID)
        }
    }

    private func refreshed(_ process: ManagedProcess) -> ManagedProcess {
        guard !process.process.isRunning else {
            return process
        }

        if process.exitCode != nil {
            return process
        }

        var copy = process
        copy.exitCode = process.process.terminationStatus
        copy.finishedAt = Date()
        return copy
    }

    private func normalizedSessionProcesses(sessionID: String) -> [String: ManagedProcess] {
        (processesBySession[sessionID] ?? [:]).mapValues(refreshed)
    }

    private func processPayload(_ process: ManagedProcess) -> JSONValue {
        .object([
            "processId": .string(process.id),
            "command": .string(process.command),
            "arguments": .array(process.arguments.map { .string($0) }),
            "cwd": process.cwd.map(JSONValue.string) ?? .null,
            "running": .bool(process.process.isRunning),
            "startedAt": .string(iso8601(process.startedAt)),
            "finishedAt": process.finishedAt.map { .string(iso8601($0)) } ?? .null,
            "exitCode": process.exitCode.map { .number(Double($0)) } ?? .null
        ])
    }

    private func iso8601(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }
}

private func ownsProcessGroup(_ process: Process, captureOutput: Bool) -> Bool {
    #if os(Windows)
    return false
    #else
    return captureOutput && getpgid(process.processIdentifier) == process.processIdentifier
    #endif
}

/// Capture child identities before stopping the parent to avoid orphaning shell-launched servers.
private func terminateLaunchDescendants(_ parent: Int32) async {
#if canImport(Darwin) || canImport(Glibc)
    guard let result = try? await runForegroundProcess(command: "/usr/bin/pgrep", arguments: ["-P", String(parent)], cwd: nil, timeoutMs: 2_000, maxOutputBytes: 8192),
          let text = result.asObject?["stdout"]?.asString else { return }
    for child in text.split(whereSeparator: \.isWhitespace).compactMap({ Int32($0) }) {
        await terminateLaunchDescendants(child)
        kill(child, SIGTERM)
    }
#endif
}
