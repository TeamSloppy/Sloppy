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

/// Keep only a short pre-roll during silence. The activity meter is shared
/// with Magic Pointer, so neither activation nor a short sound sends a prompt.
struct LiveSpeechGate {
    let rate: Double
    private static let pause = 0.55
    private var activity = MagicPointerVoiceActivity(silenceDuration: Self.pause, maximumDuration: .infinity)
    private var elapsed: Double = 0
    private var samples: [Float] = []
    private(set) var meter: Double = 0
    var speaking: Bool { activity.firstSpeechAt != nil }
    // Only the on-device recognizer may work ahead of the actual turn boundary.
    var pendingSpeech: [Float]? {
        guard let last = activity.lastVoiceAt, elapsed - last >= 0.18 else { return nil }
        return samples
    }

    init(rate: Double) { self.rate = rate }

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
        // Count the duration limit from speech onset. An idle microphone
        // must never cut the next command in half at the 30-second mark.
        let atLimit = activity.firstSpeechAt.map { elapsed - $0 >= 30 } ?? false
        guard boundary != .recording || atLimit else { return nil }
        let result = speaking ? samples : nil
        activity = MagicPointerVoiceActivity(silenceDuration: Self.pause, maximumDuration: .infinity)
        elapsed = 0
        samples = []
        return result
    }
}
