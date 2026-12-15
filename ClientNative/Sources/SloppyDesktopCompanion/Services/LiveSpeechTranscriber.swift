import Foundation
import AVFoundation
import Speech
import SloppyClientCore

enum LiveSpeechPreference: String, CaseIterable {
    case automatic, apple, core

    func engine(whisper: LiveLocalWhisper?) -> LiveSpeechEngine {
        switch self {
        case .core: return .core
        case .apple: return .apple
        case .automatic: return whisper.map(LiveSpeechEngine.whisper) ?? .apple
        }
    }
}

enum LiveSpeechEngine: Equatable {
    case whisper(LiveLocalWhisper)
    case apple
    case core

    var canPreviewLocally: Bool {
        if case .whisper = self { return true }
        return false
    }

    var title: String {
        switch self {
        case .whisper: "Whisper on this Mac"
        case .apple: "Apple Speech on this Mac"
        case .core: "Sloppy Core"
        }
    }
}

/// The default path never forwards audio off this Mac. Core transcription
/// must be selected explicitly, even when the language is unavailable locally.
@MainActor
enum LiveSpeechTranscriber {
    enum Failure: LocalizedError {
        case audioFormat
        var errorDescription: String? {
            switch self {
            case .audioFormat: "The microphone format is unsupported."
            }
        }
    }

    static func prepare(locale: String) async throws {
        guard SFSpeechRecognizer(locale: Locale(identifier: locale))?.supportsOnDeviceRecognition == true else {
            throw LiveSpeechIssue.language
        }
        let status = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { @Sendable in continuation.resume(returning: $0) }
        }
        guard status == .authorized else { throw AppleSpeechTranscriberError.speechRecognitionPermissionDenied }
    }

    static func local(_ samples: [Float], rate: Double, locale: String) async throws -> String {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: locale)),
              recognizer.supportsOnDeviceRecognition else { throw LiveSpeechIssue.language }
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let destination = buffer.floatChannelData?[0] else { throw Failure.audioFormat }
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { source in
            if let base = source.baseAddress { destination.update(from: base, count: source.count) }
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.taskHint = .dictation
        let (results, output) = AsyncThrowingStream<String, Error>.makeStream()
        let recognition = recognizer.recognitionTask(with: request) { @Sendable result, error in
            if let result, result.isFinal {
                output.yield(result.bestTranscription.formattedString)
                output.finish()
            } else if let error {
                output.finish(throwing: error)
            }
        }
        defer { recognition.cancel() }
        request.append(buffer)
        request.endAudio()
        for try await text in results { return text }
        throw CancellationError()
    }

    /// Mono PCM16. A WAV header lets the configured provider decode this
    /// short, voiced segment without a temporary recording on disk.
    nonisolated static func wave(_ samples: [Float], rate: Double) -> Data {
        var data = Data()
        let hz = UInt32(rate.rounded())
        let bytes = UInt32(samples.count * 2)
        func append<T: FixedWidthInteger>(_ number: T) {
            var little = number.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        append(bytes + 36)
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(hz)
        append(hz * 2)
        append(UInt16(2))
        append(UInt16(16))
        data.append(contentsOf: "data".utf8)
        append(bytes)
        let pcm = samples.map { Int16(max(-1, min(1, $0)) * 32767).littleEndian }
        pcm.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }
}
