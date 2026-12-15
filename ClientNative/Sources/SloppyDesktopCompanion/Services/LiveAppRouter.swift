import Foundation

/// Ground a single named entity against OS metadata. This only provides a
/// candidate. The model separately decides whether launching is the whole task.
struct LiveAppCandidate: Equatable, Sendable {
    let bundleID: String
    let utterance: String

    static func resolve(_ text: String, locale: String) -> Self? {
        guard text.utf8.count <= 512, !text.contains("<|"), !text.contains("|>") else { return nil }
        let language = Locale.Language(identifier: locale)
        let apps = DesktopApplicationLauncher.systemApplicationDirectories.flatMap { directory in
            let root = URL(fileURLWithPath: directory, isDirectory: true).resolvingSymlinksInPath()
            return DesktopApplicationLauncher.entries(in: root).filter { $0.pathExtension == "app" }
        }
        func isPartOfName(_ character: Character?) -> Bool {
            guard let character else { return false }
            return character.isLetter || character.isNumber || character == "_"
        }
        var matches: [Self] = []
        for url in apps {
            guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier,
                  id.hasPrefix("com.apple.") else { continue }
            let name = url.deletingPathExtension().lastPathComponent
            let localized = bundle.localizedString(forKey: "CFBundleDisplayName", value: name,
                                                   table: "InfoPlist", localizations: [language])
            var ranges = Set<Range<String.Index>>()
            for alias in Set([name, localized]) where !alias.isEmpty {
                guard let range = text.range(of: alias, options: [.caseInsensitive]) else { continue }
                guard text[range.upperBound...].range(of: alias, options: [.caseInsensitive]) == nil,
                      !isPartOfName(text[..<range.lowerBound].last),
                      !isPartOfName(text[range.upperBound...].first) else { continue }
                ranges.insert(range)
            }
            guard ranges.count <= 1 else { return nil }
            if let range = ranges.first {
                matches.append(Self(bundleID: id, utterance: text.replacingCharacters(in: range, with: "APP")))
            }
        }
        return matches.count == 1 ? matches.first : nil
    }
}

/// Optional local classifier. Never sends a transcript to a network endpoint.
/// A cold, slow or unavailable engine falls through to the normal agent.
@MainActor
final class LiveAppRouter {
    private var server: Process?
    private var socket: URL?
    private var warmup: Task<Void, Never>?
    private(set) var ready = false

    static var installedModel: URL {
        LiveModelAsset.qwen.destination(in: FileManager.default.homeDirectoryForCurrentUser)
    }

    func start() {
        guard LiveModelAsset.qwen.present(in: FileManager.default.homeDirectoryForCurrentUser) else { return }
        start(model: Self.installedModel)
    }

    func start(model: URL) {
        if let server, !server.isRunning { stop() }
        guard server == nil, FileManager.default.isReadableFile(atPath: model.path),
              let executable = LiveRuntime.executable("llama-server") else { return }
        let directory = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("sloppy-live-" + UUID().uuidString)
        let endpoint = directory.appendingPathComponent("intent.sock")
        let process = Process()
        process.executableURL = executable
        // The classifier prompt below already warms the model and its prefix cache.
        process.arguments = ["-m", model.path, "--host", endpoint.path, "--no-webui", "--no-slots", "--no-warmup",
                             "--parallel", "1", "--ctx-size", "2048", "--threads-http", "1",
                             "--reasoning-budget", "0", "--chat-template-kwargs", "{\"enable_thinking\":false}"]
        process.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { _ in
            try? FileManager.default.removeItem(at: directory)
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        } catch { return }
        do { try process.run() } catch {
            try? FileManager.default.removeItem(at: directory)
            return
        }
        server = process
        socket = endpoint
        warmup = Task { [weak self] in
            for _ in 0..<120 {
                guard !Task.isCancelled, process.isRunning, self?.server === process else { return }
                if FileManager.default.fileExists(atPath: endpoint.path),
                   (try? await Self.classify("APP", socket: endpoint, warming: true)) != nil {
                    guard !Task.isCancelled, self?.server === process else { return }
                    self?.ready = true
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            if self?.server === process { self?.stop() }
        }
    }

    func stop() {
        warmup?.cancel()
        warmup = nil
        ready = false
        if let server, server.isRunning { server.terminate() }
        if let socket { try? FileManager.default.removeItem(at: socket.deletingLastPathComponent()) }
        socket = nil
        server = nil
    }

    func launchID(for text: String, locale: String) async -> String? {
        guard let socket, server?.isRunning == true,
              let candidate = await Self.resolve(text, locale: locale) else { return nil }
        // The first short phrase can finish just before the local model is hot.
        // Only wait for a known candidate, and never hold up ordinary prompts.
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while !ready && ContinuousClock.now < deadline {
            guard !Task.isCancelled, self.socket == socket, server?.isRunning == true else { return nil }
            try? await Task.sleep(for: .milliseconds(25))
        }
        guard ready, self.socket == socket, !Task.isCancelled,
              (try? await Self.classify(candidate.utterance, socket: socket, warming: false)) == true,
              !Task.isCancelled, self.socket == socket, ready else { return nil }
        return candidate.bundleID
    }

    @concurrent
    private static func resolve(_ text: String, locale: String) async -> LiveAppCandidate? {
        LiveAppCandidate.resolve(text, locale: locale)
    }

    private struct Reply: Decodable {
        struct Choice: Decodable {
            struct Probabilities: Decodable {
                struct Token: Decodable {
                    let token: String
                    let logprob: Double
                }
                let content: [Token]
            }
            let logprobs: Probabilities
        }
        let choices: [Choice]
    }

    nonisolated static func isLaunch(_ data: Data) throws -> Bool {
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        guard reply.choices.count == 1, let tokens = reply.choices.first?.logprobs.content,
              tokens.count == 1, let token = tokens.first else { return false }
        return token.token == "B" && token.logprob <= 0 && token.logprob >= log(0.99)
    }

    @concurrent
    private static func classify(_ text: String, socket: URL, warming: Bool) async throws -> Bool {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        guard let url = bundle.url(forResource: "LiveLaunchPrompt", withExtension: "json", subdirectory: "Resources")
        else { throw CocoaError(.fileNoSuchFile) }
        var messages = try JSONDecoder().decode([[String: String]].self, from: Data(contentsOf: url))
        messages.append(["role": "user", "content": text])
        let data = try JSONSerialization.data(withJSONObject: [
            "messages": messages, "max_tokens": 1, "temperature": 0, "cache_prompt": true,
            "logprobs": true, "top_logprobs": 2, "chat_template_kwargs": ["enable_thinking": false]
        ])
        try Task.checkCancellation()
        let input = Pipe(), output = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = ["-q", "--noproxy", "*", "--unix-socket", socket.path,
                             "-fsS", "--max-time", warming ? "3" : "0.35", "-H", "Content-Type: application/json",
                             "--data-binary", "@-", "http://localhost/v1/chat/completions"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let writer = input.fileHandleForWriting
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { throw CocoaError(.fileWriteUnknown) }
        try process.run()
        defer {
            try? writer.close()
            if process.isRunning { process.terminate() }
        }
        try writer.write(contentsOf: data)
        try writer.close()
        let response = try output.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw URLError(.cannotConnectToHost) }
        return try isLaunch(response)
    }
}
