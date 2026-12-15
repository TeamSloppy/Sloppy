import Foundation
import AVFoundation
import SloppyClientCore

/// The tap only copies samples. Neither the engine nor the realtime audio
/// callback waits for speech recognition, HTTP, or completion of an agent run.
@MainActor
final class LiveMicrophone {
    typealias Stream = AsyncThrowingStream<[Float], Error>
    struct Input {
        let rate: Double
        let stream: Stream
    }

    private var engine: AVAudioEngine?
    private var output: Stream.Continuation?
    private var deviceObserver: NSObjectProtocol?

    static func authorize(requestMicrophone: () async -> Bool, prepare: () async throws -> Void) async throws {
        guard await requestMicrophone() else {
            throw DictationRecorderError.microphonePermissionDenied
        }
        try Task.checkCancellation()
        try await prepare()
        try Task.checkCancellation()
    }

    func open(prepare: () async throws -> Void) async throws -> Input {
        try await Self.authorize(requestMicrophone: { await AVAudioApplication.requestRecordPermission() }, prepare: prepare)
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0, format.commonFormat == .pcmFormatFloat32,
              !format.isInterleaved else { throw DictationRecorderError.unavailable }
        let (stream, continuation) = Stream.makeStream(bufferingPolicy: .bufferingOldest(128))
        input.installTap(onBus: 0, bufferSize: 1024, format: format, block: Self.tap(continuation))
        self.engine = engine
        output = continuation
        do {
            try engine.start()
            deviceObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
            ) { _ in
                continuation.finish(throwing: LiveSpeechError.interrupted)
            }
            return Input(rate: format.sampleRate, stream: stream)
        } catch {
            close()
            throw error
        }
    }

    nonisolated private static func tap(_ output: Stream.Continuation) -> AVAudioNodeTapBlock {
        { buffer, _ in
            guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
            let samples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
            if case .dropped = output.yield(samples) {
                output.finish(throwing: LiveSpeechError.overloaded)
            }
        }
    }

    func close() {
        if let deviceObserver { NotificationCenter.default.removeObserver(deviceObserver) }
        deviceObserver = nil
        output?.finish()
        output = nil
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        engine = nil
    }
}

enum LiveSpeechError: LocalizedError {
    case overloaded, unavailable, interrupted
    var errorDescription: String? {
        switch self {
        case .overloaded: "Live could not keep up with speech. Microphone paused. Please repeat your request."
        case .unavailable: "The agent connection changed. Restart the microphone to continue."
        case .interrupted: "Microphone input stopped. Check the audio device and try again."
        }
    }
}

enum LiveSendMode: String, CaseIterable {
    case fast, conversational, longPause

    var pause: TimeInterval {
        switch self {
        case .fast: 0.55
        case .conversational: 1.4
        case .longPause: 2.5
        }
    }

    var title: String {
        switch self {
        case .fast: "Quick · 0.55 s"
        case .conversational: "Conversational · 1.4 s"
        case .longPause: "Long pauses · 2.5 s"
        }
    }
}

/// Keep only a short pre-roll during silence. The activity meter is shared
/// with Magic Pointer, so neither activation nor a short sound sends a prompt.
struct LiveSpeechGate {
    let rate: Double
    private let mode: LiveSendMode
    private var activity: MagicPointerVoiceActivity
    private var elapsed: Double = 0
    private var samples: [Float] = []
    private(set) var meter: Double = 0
    private var lastCut: TimeInterval?
    var speaking: Bool { activity.firstSpeechAt != nil }
    var pauseProgress: Double {
        guard let last = activity.lastVoiceAt, elapsed - last >= 0.18 else { return 0 }
        return min(1, (elapsed - last) / mode.pause)
    }
    // Only the on-device recognizer may work ahead of the actual turn boundary.
    var pendingSpeech: [Float]? {
        guard pauseProgress > 0, activity.lastVoiceAt != lastCut else { return nil }
        return samples
    }

    init(rate: Double, mode: LiveSendMode = .conversational) {
        self.rate = rate
        self.mode = mode
        activity = MagicPointerVoiceActivity(silenceDuration: mode.pause, maximumDuration: .infinity)
    }

    mutating func ingest(_ input: [Float]) -> [Float]? {
        guard !input.isEmpty else { return nil }
        let duration = Double(input.count) / rate
        elapsed += duration
        let rms = sqrt(Double(input.reduce(Float(0)) { $0 + $1 * $1 }) / Double(input.count))
        let level = min(1, rms * 9)
        let smoothing = level > meter ? 0.045 : 0.19
        meter += (level - meter) * (1 - exp(-duration / smoothing))
        samples += input
        let boundary = activity.update(elapsed: elapsed, level: rms, powerDBFS: 20 * log10(max(rms, 0.000001)))
        if !speaking {
            let keep = Int(rate * 0.45)
            if samples.count > keep { samples.removeFirst(samples.count - keep) }
        }
        // A 30-second audio slice can end mid-sentence. Keep tracking
        // speech across slices and only finish after the full quiet period.
        if boundary == .recording {
            guard let start = lastCut ?? activity.firstSpeechAt, elapsed - start >= 30,
                  activity.lastVoiceAt == elapsed else { return nil }
            lastCut = elapsed
            defer { samples = [] }
            return samples
        }
        // An empty final slice closes a turn that ended exactly at a cut.
        let result = activity.lastVoiceAt == lastCut ? [] : samples
        lastCut = nil
        activity = MagicPointerVoiceActivity(silenceDuration: mode.pause, maximumDuration: .infinity)
        elapsed = 0
        samples = []
        return result
    }
}
