import Foundation
import Protocols

/// A separate copy of the Core executable owns the child and its pipes. The
/// durable record is a receipt, never an instruction to re-execute a command.
struct SessionProcessSpool: Sendable {
    static let supervisorArgument = "--internal-process-supervisor"
    let directory: URL
    let executable: URL

    static var coreExecutable: URL? {
        guard let executable = Bundle.main.executableURL else { return nil }
        // On macOS xctest may be the host executable, with the test bundle loaded separately.
        #if os(macOS)
        let testURL = Bundle.allBundles.first(where: { $0.bundleURL.pathExtension == "xctest" })?.bundleURL
        #else
        let testURL: URL? = nil
        #endif
        if testURL != nil || executable.path.contains(".xctest") {
            var directory = (testURL ?? executable).deletingLastPathComponent()
            while directory.path.contains(".xctest") && directory.pathComponents.count > 1 {
                directory.deleteLastPathComponent()
            }
            #if os(Windows)
            let sibling = directory.appendingPathComponent("sloppy.exe")
            #else
            let sibling = directory.appendingPathComponent("sloppy")
            #endif
            return FileManager.default.isExecutableFile(atPath: sibling.path) ? sibling : nil
        }
        return executable
    }

    struct Request: Codable, Sendable {
        let directory: URL
        let id: String
        let sessionID: String
        let owner: ProjectTaskKey?
        let command: String
        let arguments: [String]
        let cwd: String?
        let environmentOverrides: [String: String]
        let captureOutput: Bool
    }

    struct Receipt: Codable, Sendable {
        let id: String
        let sessionID: String
        let owner: ProjectTaskKey?
        let pid: Int
        let command: String
        let cwd: String?
        let startedAt: Date
        var heartbeat: Date
        var finishedAt: Date?
        var exitCode: Int32?

        var lost: Bool { finishedAt == nil && Date().timeIntervalSince(heartbeat) > 30 }
        var running: Bool { finishedAt == nil && !lost }

        func payload(arguments: [String] = [], output: String? = nil) -> JSONValue {
            let formatter = ISO8601DateFormatter()
            var fields: [String: JSONValue] = [
                "processId": .string(id),
                "pid": .number(Double(pid)),
                "command": .string(command),
                "arguments": .array(arguments.map(JSONValue.string)),
                "cwd": cwd.map(JSONValue.string) ?? .null,
                "running": .bool(running),
                "startedAt": .string(formatter.string(from: startedAt)),
                "finishedAt": finishedAt.map { .string(formatter.string(from: $0)) } ?? .null,
                "exitCode": exitCode.map { .number(Double($0)) } ?? .null
            ]
            if lost { fields["error"] = .string("Process supervisor stopped reporting. Exit status unknown.") }
            if let output { fields["outputTail"] = .string(output) }
            return .object(fields)
        }
    }

    private func path(_ id: String, _ ext: String) -> URL {
        directory.appendingPathComponent(id).appendingPathExtension(ext)
    }

    static func validID(_ value: String) -> Bool {
        value.hasPrefix("proc-") && UUID(uuidString: String(value.dropFirst(5))) != nil
    }

    func read(_ id: String, sessionID: String? = nil) -> Receipt? {
        guard Self.validID(id),
              let data = try? Data(contentsOf: path(id, "json")),
              let receipt = try? JSONDecoder().decode(Receipt.self, from: data),
              receipt.id == id, sessionID == nil || receipt.sessionID == sessionID else { return nil }
        return receipt
    }

    func records(sessionID: String? = nil) -> [Receipt] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { read($0.deletingPathExtension().lastPathComponent, sessionID: sessionID) }
            .sorted { $0.startedAt > $1.startedAt }
    }

    func output(_ receipt: Receipt) -> String {
        (try? String(contentsOf: path(receipt.id, "tail"), encoding: .utf8)) ?? ""
    }

    func remove(_ receipt: Receipt) {
        guard receipt.finishedAt != nil else { return }
        for ext in ["json", "tail", "stop"] {
            try? FileManager.default.removeItem(at: path(receipt.id, ext))
        }
    }

    func stop(_ receipt: Receipt) async throws -> Receipt {
        guard receipt.finishedAt == nil else { return receipt }
        // Only the original supervisor can act on this request. A reused PID is harmless.
        try Data().write(to: path(receipt.id, "stop"), options: .atomic)
        return try await wait(receipt.id, sessionID: receipt.sessionID, timeoutMs: 6_000)
    }

    func wait(_ id: String, sessionID: String, timeoutMs: Int) async throws -> Receipt {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(timeoutMs))
        while true {
            try Task.checkCancellation()
            guard let receipt = read(id, sessionID: sessionID) else {
                throw SessionProcessRegistry.RegistryError.processNotFound
            }
            if !receipt.running { return receipt }
            guard ContinuousClock.now < deadline else { throw SessionProcessRegistry.RegistryError.waitTimedOut }
            try await Task.sleep(for: min(.milliseconds(80), ContinuousClock.now.duration(to: deadline)))
        }
    }

    func launch(_ request: Request) async throws -> Receipt {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let input = Pipe()
        let data = try JSONEncoder().encode(request)
        let process = try SessionSupervisorProcess(executable: executable, input: input)
        do {
            // Keep arguments and environment out of the supervisor command line and the journal.
            try input.fileHandleForWriting.write(contentsOf: data)
            try input.fileHandleForWriting.close()
            let deadline = ContinuousClock.now.advanced(by: .seconds(10))
            while process.isRunning && ContinuousClock.now < deadline {
                if let receipt = read(request.id, sessionID: request.sessionID) { return receipt }
                try await Task.sleep(for: .milliseconds(20))
            }
            if let receipt = read(request.id, sessionID: request.sessionID) { return receipt }
            throw SessionProcessRegistry.RegistryError.launchFailed
        } catch {
            try? input.fileHandleForWriting.close()
            if process.isRunning { try? Data().write(to: path(request.id, "stop"), options: .atomic) }
            throw error
        }
    }

    static func supervise() async {
        let registry = SessionProcessRegistry()
        do {
            guard let data = try FileHandle.standardInput.readToEnd() else { return }
            let request = try JSONDecoder().decode(Request.self, from: data)
            guard validID(request.id), request.directory.isFileURL else { return }
            guard let executable = Bundle.main.executableURL else { return }
            let spool = Self(directory: request.directory, executable: executable)
            try await spool.run(request, registry: registry)
        } catch {
            // Never leave an untracked child if the initial receipt could not be written.
            await registry.shutdown()
        }
    }

    private func run(_ request: Request, registry: SessionProcessRegistry) async throws {
        let id = request.id
        guard !FileManager.default.fileExists(atPath: path(id, "json").path),
              !FileManager.default.fileExists(atPath: path(id, "stop").path) else { return }
        let started = try await registry.start(
            sessionID: request.sessionID, command: request.command, arguments: request.arguments, cwd: request.cwd,
            maxProcesses: 1, environmentOverrides: request.environmentOverrides, captureOutput: request.captureOutput
        )
        guard let child = started.asObject?["processId"]?.asString, let pid = started.asObject?["pid"]?.asInt else {
            throw SessionProcessRegistry.RegistryError.launchFailed
        }
        var receipt = Receipt(id: id, sessionID: request.sessionID, owner: request.owner, pid: pid,
                              command: request.command, cwd: request.cwd, startedAt: Date(), heartbeat: Date())
        try JSONEncoder().encode(receipt).write(to: path(id, "json"), options: .atomic)
        var previousOutput = ""
        while true {
            if FileManager.default.fileExists(atPath: path(id, "stop").path) {
                _ = try await registry.stop(sessionID: request.sessionID, processID: child)
            }
            let status = try await registry.status(sessionID: request.sessionID, processID: child)
            if let code = status.asObject?["exitCode"]?.asInt {
                // Wait for the termination handler to drain the final pipe bytes.
                _ = try? await registry.wait(sessionID: request.sessionID, processID: child, timeoutMs: 1_000)
                receipt.exitCode = Int32(code)
                receipt.finishedAt = Date()
            }
            if request.captureOutput {
                let output = await registry.output(sessionID: request.sessionID, processID: child)
                if output != previousOutput {
                    try Data(output.utf8).write(to: path(id, "tail"), options: .atomic)
                    previousOutput = output
                }
            }
            if receipt.finishedAt != nil || Date().timeIntervalSince(receipt.heartbeat) >= 3 {
                receipt.heartbeat = Date()
                try JSONEncoder().encode(receipt).write(to: path(id, "json"), options: .atomic)
            }
            if receipt.finishedAt != nil { return }
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}
