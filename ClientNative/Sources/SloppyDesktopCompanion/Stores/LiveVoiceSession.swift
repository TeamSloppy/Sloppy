import Foundation
import Observation

@MainActor
@Observable
final class LiveVoiceSession {
    enum Phase { case muted, starting, listening, speaking }
    private(set) var phase: Phase = .muted
    private(set) var transcribing = false
    private(set) var level: Double = 0
    private(set) var transcript: String?
    private(set) var pauseProgress: Double = 0
    private(set) var error: String?
    private(set) var issue: LiveSpeechIssue?
    var enabled: Bool { phase != .muted }

    struct Dependencies {
        var open: () async throws -> LiveMicrophone.Input
        var close: () -> Void
        var transcribe: ([Float], Double) async throws -> String
        var submit: (String) async throws -> Void
        var allowLocalPreview = false
        var prepareRecognition: () -> Void = {}
        var sendMode: LiveSendMode = .conversational
    }

    private struct Turn {
        let samples: [Float]
        let preview: Task<String, Error>?
        let isFinal: Bool
    }

    @ObservationIgnored private var capture: Task<Void, Never>?
    @ObservationIgnored private var delivery: Task<Void, Never>?
    @ObservationIgnored private var closeInput: (() -> Void)?
    @ObservationIgnored private var generation = UUID()

    func start(_ dependencies: Dependencies) {
        guard !enabled else { return }
        let token = UUID()
        generation = token
        phase = .starting
        level = 0
        error = nil
        issue = nil
        transcript = nil
        closeInput = dependencies.close
        capture = Task { [weak self] in
            do {
                let input = try await dependencies.open()
                guard self?.generation == token, !Task.isCancelled else { dependencies.close(); return }
                self?.phase = .listening
                var gate = LiveSpeechGate(rate: input.rate, mode: dependencies.sendMode)
                // Never accumulate an unbounded backlog of stale desktop instructions.
                let (turns, output) = AsyncStream<Turn>.makeStream(bufferingPolicy: .bufferingOldest(2))
                var preview: Task<String, Error>?
                defer { preview?.cancel(); output.finish() }
                self?.delivery = Task { [weak self] in
                    do {
                        var parts: [String] = []
                        for await turn in turns {
                            guard self?.generation == token, !Task.isCancelled else { turn.preview?.cancel(); return }
                            self?.transcribing = true
                            let result: String
                            if turn.samples.isEmpty {
                                result = ""
                            } else if let task = turn.preview {
                                result = try await withTaskCancellationHandler {
                                    try await task.value
                                } onCancel: { task.cancel() }
                            } else {
                                result = try await dependencies.transcribe(turn.samples, input.rate)
                            }
                            let text = result.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard self?.generation == token, !Task.isCancelled else { return }
                            self?.transcribing = false
                            if !text.isEmpty { parts.append(text) }
                            guard turn.isFinal, !parts.isEmpty else { continue }
                            let message = parts.joined(separator: " ")
                            parts.removeAll()
                            self?.transcript = message
                            try await dependencies.submit(message)
                        }
                    } catch { self?.fail(error, token: token) }
                }
                for try await chunk in input.stream {
                    guard self?.generation == token, !Task.isCancelled else { return }
                    let wasSpeaking = gate.speaking
                    if let utterance = gate.ingest(chunk) {
                        if gate.speaking { preview?.cancel() }
                        let turn = Turn(samples: utterance, preview: gate.speaking ? nil : preview, isFinal: !gate.speaking)
                        guard case .enqueued = output.yield(turn) else {
                            throw LiveSpeechError.overloaded
                        }
                        preview = nil
                    } else if dependencies.allowLocalPreview, let samples = gate.pendingSpeech {
                        if preview == nil && self?.transcribing == false {
                            preview = Task { try await dependencies.transcribe(samples, input.rate) }
                        }
                    } else {
                        let resumed = preview != nil
                        preview?.cancel()
                        preview = nil
                        if gate.speaking && (!wasSpeaking || resumed) { dependencies.prepareRecognition() }
                    }
                    if let self {
                        if abs(level - gate.meter) > 0.01 { level = gate.meter }
                        let progress = gate.pauseProgress
                        if (progress == 0 && pauseProgress != 0) || abs(progress - pauseProgress) >= 0.025 {
                            pauseProgress = progress
                        }
                        let next: Phase = gate.speaking ? .speaking : .listening
                        if phase != next { phase = next }
                    }
                }
                self?.fail(LiveSpeechError.interrupted, token: token)
            } catch { self?.fail(error, token: token) }
        }
    }

    func mute() {
        generation = UUID()
        capture?.cancel()
        delivery?.cancel()
        pauseProgress = 0
        closeInput?()
        closeInput = nil
        capture = nil
        delivery = nil
        level = 0
        phase = .muted
        transcribing = false
        transcript = nil
        error = nil
        issue = nil
    }

    private func fail(_ failure: Error, token: UUID) {
        guard generation == token else { return }
        mute()
        issue = LiveSpeechIssue.identify(failure)
        error = issue?.errorDescription ?? failure.localizedDescription
    }
}
