import Foundation
import AVFoundation
import CryptoKit
import SloppyClientCore
import Testing
@testable import SloppyDesktopCompanion

@MainActor
struct LiveSpeechSetupTests {
    @Test func includesPinnedSileroModel() throws {
        let url = try #require(LiveLocalWhisper.voiceDetector)
        let data = try Data(contentsOf: url)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(digest == "2aa269b785eeb53a82983a20501ddf7c1d9c48e33ab63a41391ac6c9f7fb6987")
    }

    @Test func disabledDictationIsIdentifiedByItsDomainAndCode() {
        let disabled = NSError(domain: "kLSRErrorDomain", code: 201)
        #expect(LiveSpeechIssue.identify(disabled) == .dictation)
        #expect(LiveSpeechIssue.identify(NSError(domain: "other", code: 201)) == nil)
        #expect(LiveSpeechIssue.identify(DictationRecorderError.microphonePermissionDenied) == .microphone)
        #expect(LiveSpeechIssue.identify(AppleSpeechTranscriberError.speechRecognitionPermissionDenied) == .speechPermission)
        #expect(LiveSpeechIssue.dictation.settingsLink?.url.absoluteString.contains("Keyboard") == true)
    }

    @Test func microphoneAccessPrecedesAppleSetupAndDenialShortCircuits() async throws {
        var calls: [String] = []
        try await LiveMicrophone.authorize(requestMicrophone: {
            calls.append("microphone")
            return true
        }, prepare: { calls.append("recognition") })
        #expect(calls == ["microphone", "recognition"])
        await #expect(throws: DictationRecorderError.microphonePermissionDenied) {
            try await LiveMicrophone.authorize(requestMicrophone: { false }, prepare: {
                Issue.record("Speech setup should not run after microphone denial")
            })
        }
    }

    @Test func automaticUsesOnlyInstalledLocalEngines() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let model = home.appendingPathComponent(".sloppy/models/whisper/ggml-small-q5_1.bin")
        try FileManager.default.createDirectory(at: model.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(LiveLocalWhisper.installed(home: home, binaries: ["/usr/bin/true"]) == nil)
        try Data([1]).write(to: model)
        let local = try #require(LiveLocalWhisper.installed(home: home, binaries: ["/usr/bin/true"]))
        #expect(LiveSpeechPreference.automatic.engine(whisper: local) == .whisper(local))
        #expect(LiveSpeechPreference.automatic.engine(whisper: nil) == .apple)
        #expect(LiveSpeechPreference.apple.engine(whisper: local) == .apple)
        #expect(LiveSpeechPreference.core.engine(whisper: local) == .core)
    }

    @Test func existingCoreOptInIsPreserved() throws {
        let suite = "LiveSpeechSetup.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "companion.live-core-transcription")
        let model = DesktopCompanionModel(defaults: defaults)
        #expect(model.liveSpeechPreference == .core)
        model.liveSpeechPreference = .automatic
        #expect(DesktopCompanionModel(defaults: defaults).liveSpeechPreference == .automatic)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SLOPPY_LIVE_RU_FIXTURE"] != nil))
    func sustainedHumFollowedBySpeechUsesOneMicrophoneSession() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["SLOPPY_LIVE_RU_FIXTURE"])
        let audio = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.length)))
        try audio.read(into: buffer)
        let channel = try #require(buffer.floatChannelData?[0])
        let rate = buffer.format.sampleRate
        let speech = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        let hum = (0..<Int(rate * 2)).map { Float(0.016 * sin(2 * Double.pi * 160 * Double($0) / rate)) }
        let engine = try #require(LiveLocalWhisper.installed())
        let whisper = LiveLocalWhisper.Session(engine: engine, locale: "ru-RU")
        let (stream, frames) = LiveMicrophone.Stream.makeStream()
        let live = LiveVoiceSession()
        defer { live.mute() }
        var recognized: [String] = []
        var submitted: [String] = []
        live.start(.init(
            open: { .init(rate: rate, stream: stream) },
            close: { frames.finish(); whisper.stop() },
            transcribe: { samples, rate in
                let result = try await whisper.transcribe(samples, rate: rate)
                try Task.checkCancellation()
                recognized.append(result)
                return result
            },
            submit: { submitted.append($0) },
            allowLocalPreview: true,
            prepareRecognition: { whisper.prepare() }
        ))
        for (index, input) in [hum, speech].enumerated() {
            let samples = input + [Float](repeating: 0, count: Int(rate * 1.6))
            let chunk = Int(rate / 50)
            for offset in stride(from: 0, to: samples.count, by: chunk) {
                frames.yield(Array(samples[offset..<min(offset + chunk, samples.count)]))
            }
            let deadline = ContinuousClock.now.advanced(by: .seconds(15))
            while (recognized.count <= index || live.transcribing) && live.enabled && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            try #require(live.error == nil && live.enabled)
            if index == 0 {
                try #require(recognized == [""])
                #expect(live.transcript == nil && submitted.isEmpty)
            }
        }
        #expect(submitted.count == 1)
        #expect(submitted.first?.lowercased().components(separatedBy: "список открытых окон").count == 2)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SLOPPY_LIVE_RU_FIXTURE"] != nil))
    func transcribesRussianFixtureWithInstalledWhisper() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["SLOPPY_LIVE_RU_FIXTURE"])
        let audio = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.length)))
        try audio.read(into: buffer)
        let channel = try #require(buffer.floatChannelData?[0])
        let samples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        let whisper = try #require(LiveLocalWhisper.installed())
        let result = try await whisper.transcribe(samples, rate: buffer.format.sampleRate, locale: "ru-RU")
        #expect(result.lowercased().components(separatedBy: "список открытых окон").count == 2)
    }
}
