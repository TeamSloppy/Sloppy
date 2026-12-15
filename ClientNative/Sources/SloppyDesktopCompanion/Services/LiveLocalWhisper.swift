import Foundation

/// Reuse the multilingual models installed by Sloppy's Whisper installer.
/// Neither audio nor text is passed in command-line arguments.
struct LiveLocalWhisper: Equatable, Sendable {
    let executable: URL
    let model: URL

    static var voiceDetector: URL? {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        return bundle.url(forResource: "ggml-silero-v6.2.0", withExtension: "bin", subdirectory: "Resources")
    }

    static func installed(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        binaries: [String] = [LiveRuntime.executable("whisper-cli")?.path].compactMap { $0 }
    ) -> Self? {
        let files = FileManager.default
        let directory = home.appendingPathComponent(".sloppy/models/whisper")
        let models = [LiveModelAsset.whisper.filename, "ggml-small-q5_1.bin", "ggml-base-q5_1.bin"]
        guard let executable = binaries.first(where: { files.isExecutableFile(atPath: $0) }),
              let model = models.map({ directory.appendingPathComponent($0) }).first(where: {
                  ($0.lastPathComponent != LiveModelAsset.whisper.filename || LiveModelAsset.whisper.present(in: home))
                      && files.isReadableFile(atPath: $0.path) && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
              }) else { return nil }
        return Self(executable: URL(fileURLWithPath: executable), model: model)
    }

    private var supportsShortContext: Bool { model.lastPathComponent == "ggml-large-v3-turbo-q5_0.bin" }

    @concurrent
    func transcribe(_ samples: [Float], rate: Double, locale: String) async throws -> String {
        try Task.checkCancellation()
        let worker = try Worker(engine: self, locale: locale, shortContext: supportsShortContext && Double(samples.count) <= rate * 7)
        return try await worker.recognize(samples, rate: rate)
    }

    /// Start loading the model at speech onset. The child blocks on stdin
    /// until a pause, so it never sees live microphone buffers.
    @MainActor
    final class Session {
        private let engine: LiveLocalWhisper
        private let locale: String
        private var pending: Worker?

        init(engine: LiveLocalWhisper, locale: String) {
            self.engine = engine
            self.locale = locale
        }

        func prepare() {
            guard pending == nil else { return }
            pending = try? Worker(engine: engine, locale: locale, shortContext: engine.supportsShortContext)
        }

        func stop() {
            pending?.stop()
            pending = nil
        }

        func transcribe(_ samples: [Float], rate: Double) async throws -> String {
            try Task.checkCancellation()
            if let worker = pending, worker.process.isRunning,
               !engine.supportsShortContext || Double(samples.count) <= rate * 7 {
                pending = nil
                return try await worker.recognize(samples, rate: rate)
            }
            stop()
            return try await engine.transcribe(samples, rate: rate, locale: locale)
        }
    }

    private final class Worker: Sendable {
        let process = Process()
        private let input = Pipe()
        private let output = Pipe()

        init(engine: LiveLocalWhisper, locale: String, shortContext: Bool) throws {
            guard let detector = LiveLocalWhisper.voiceDetector else { throw LiveSpeechIssue.voiceDetector }
            let language = Locale(identifier: locale).language.languageCode?.identifier ?? "auto"
            process.executableURL = engine.executable
            // The mic level only schedules work. Silero decides whether the
            // audio contains speech before Whisper can produce any text.
            // Keep short replies and consonants, without duplicating samples
            // when concatenating speech across a pause.
            process.arguments = [
                "-m", engine.model.path, "-l", language, "-np", "-nt", "-sns", "-f", "-", "-otxt", "-of", "-",
                "--vad", "--vad-model", detector.path, "--vad-threshold", "0.55",
                "--vad-min-speech-duration-ms", "140", "--vad-min-silence-duration-ms", "450",
                "--vad-speech-pad-ms", "160", "--vad-samples-overlap", "0"
            ]
            // With a one-second mid-sentence pause, 512 frames could cause
            // repeated segments after VAD. Longer requests use full context.
            if shortContext {
                process.arguments?.append(contentsOf: ["-ac", "768"])
            }
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            let writer = input.fileHandleForWriting
            // A failed model load may close stdin before the write completes.
            guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { throw LiveSpeechIssue.whisper }
            do { try process.run() } catch { throw LiveSpeechIssue.whisper }
        }

        func stop() {
            if process.isRunning { process.terminate() }
            try? input.fileHandleForWriting.close()
        }

        @concurrent
        func recognize(_ samples: [Float], rate: Double) async throws -> String {
            let process = self.process
            let writer = input.fileHandleForWriting
            let audio = LiveSpeechTranscriber.wave(samples, rate: rate)
            return try await withTaskCancellationHandler {
                let timeout = Task {
                    try await Task.sleep(for: .seconds(45))
                    if process.isRunning { process.terminate() }
                }
                defer {
                    timeout.cancel()
                    try? writer.close()
                    if process.isRunning { process.terminate() }
                }
                try Task.checkCancellation()
                do {
                    try writer.write(contentsOf: audio)
                    try writer.close()
                    let result = try output.fileHandleForReading.readToEnd() ?? Data()
                    process.waitUntilExit()
                    try Task.checkCancellation()
                    guard process.terminationStatus == 0 else { throw LiveSpeechIssue.whisper }
                    return String(decoding: result, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                } catch {
                    try Task.checkCancellation()
                    throw LiveSpeechIssue.whisper
                }
            } onCancel: {
                if process.isRunning { process.terminate() }
            }
        }
    }
}
