import Foundation
import AVFoundation
import SloppyClientCore
import Testing
@testable import SloppyDesktopCompanion

@MainActor
struct LiveSpeechSetupTests {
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
    func transcribesRussianFixtureWithInstalledWhisper() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["SLOPPY_LIVE_RU_FIXTURE"])
        let audio = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.length)))
        try audio.read(into: buffer)
        let channel = try #require(buffer.floatChannelData?[0])
        let samples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        let whisper = try #require(LiveLocalWhisper.installed())
        let result = try await whisper.transcribe(samples, rate: buffer.format.sampleRate, locale: "ru-RU")
        #expect(result.lowercased().contains("список открытых окон"))
    }
}
