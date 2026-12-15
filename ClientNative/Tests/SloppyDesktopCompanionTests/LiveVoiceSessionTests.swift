import Foundation
import Testing
@testable import SloppyDesktopCompanion

@MainActor
struct LiveVoiceSessionTests {
    private final class Input {
        let (stream, frames) = LiveMicrophone.Stream.makeStream()
        var opens = 0
        var closes = 0
        var transcriptions = 0
        var prompts: [String] = []
        var holdFirst = false
        var release: CheckedContinuation<Void, Never>?

        func phrase() {
            for _ in 0..<4 { frames.yield([Float](repeating: 0.3, count: 100)) }
            for _ in 0..<16 { frames.yield([Float](repeating: 0, count: 100)) }
        }

        func dependencies() -> LiveVoiceSession.Dependencies {
            .init(open: {
                self.opens += 1
                return .init(rate: 1000, stream: self.stream)
            }, close: {
                self.closes += 1
                self.frames.finish()
            }, transcribe: { samples, rate in
                #expect(rate == 1000 && samples.contains(0.3))
                self.transcriptions += 1
                if self.holdFirst && self.transcriptions == 1 {
                    await withCheckedContinuation { self.release = $0 }
                }
                return "turn-\(self.transcriptions)"
            }, submit: { self.prompts.append($0) })
        }
    }

    private func wait(for condition: () -> Bool) async throws {
        for _ in 0..<10000 {
            if condition() { return }
            await Task.yield()
        }
        try #require(condition())
    }

    @Test func silenceAndNoiseNeverTriggerRecognition() {
        var gate = LiveSpeechGate(rate: 1000)
        for i in 0..<650 {
            let frame = [Float](repeating: i == 30 ? 0.3 : 0, count: 100)
            #expect(gate.ingest(frame) == nil)
        }
        #expect(!gate.speaking)
    }

    @Test(arguments: [false, true])
    func rejectedNoiseNeverSubmitsAndNextPhraseStillWorks(preview: Bool) async throws {
        let input = Input()
        var dependencies = input.dependencies()
        dependencies.allowLocalPreview = preview
        dependencies.transcribe = { _, _ in
            input.transcriptions += 1
            return input.transcriptions == 1 ? " \n" : "Да."
        }
        let live = LiveVoiceSession()
        defer { live.mute() }
        live.start(dependencies)
        input.phrase()
        try await wait { input.transcriptions == 1 && live.phase == .listening && !live.transcribing }
        #expect(input.prompts.isEmpty && live.transcript == nil && live.error == nil)
        input.phrase()
        try await wait { input.prompts == ["Да."] }
        #expect(live.enabled && live.transcript == "Да." && input.opens == 1)
    }

    @Test func twoPhrasesOneActivationOrderedWhileFirstRecognitionIsPending() async throws {
        let input = Input()
        input.holdFirst = true
        let live = LiveVoiceSession()
        defer { live.mute() }
        live.start(input.dependencies())
        live.start(input.dependencies())
        input.phrase()
        try await wait { input.release != nil }
        for _ in 0..<4 { input.frames.yield([Float](repeating: 0.3, count: 100)) }
        try await wait { live.phase == .speaking && live.transcribing }
        for _ in 0..<16 { input.frames.yield([Float](repeating: 0, count: 100)) }
        input.release?.resume()
        try await wait { input.prompts.count == 2 }
        #expect(input.prompts == ["turn-1", "turn-2"])
        #expect(live.phase == .listening && input.opens == 1 && live.transcript == "turn-2")
        live.mute()
        #expect(input.closes == 1 && !live.enabled && live.transcript == nil)
    }

    @Test func muteDropsLateResultsAndBufferedSpeech() async throws {
        let input = Input()
        input.holdFirst = true
        let live = LiveVoiceSession()
        live.start(input.dependencies())
        input.phrase()
        try await wait { input.release != nil }
        input.phrase()
        live.mute()
        input.release?.resume()
        let next = Input()
        live.start(next.dependencies())
        next.phrase()
        try await wait { next.prompts.count == 1 }
        #expect(input.prompts.isEmpty && input.transcriptions == 1)
        #expect(next.prompts == ["turn-1"])
        live.mute()
    }

    @Test func previewCannotSubmitBeforeTheBoundaryOrAfterSpeechResumes() async throws {
        let input = Input()
        var dependencies = input.dependencies()
        dependencies.allowLocalPreview = true
        var preparations = 0
        dependencies.prepareRecognition = { preparations += 1 }
        let live = LiveVoiceSession()
        defer { live.mute() }
        live.start(dependencies)
        let word = [Float](repeating: 0.3, count: 100)
        let silence = [Float](repeating: 0, count: 100)
        for _ in 0..<4 { input.frames.yield(word) }
        try await wait { preparations == 1 }
        #expect(input.transcriptions == 0)
        for _ in 0..<11 { input.frames.yield(silence) }
        try await wait { input.transcriptions == 1 && live.pauseProgress > 0.75 }
        #expect(input.prompts.isEmpty && live.transcript == nil)
        input.frames.yield(word)
        try await wait { live.pauseProgress == 0 }
        input.phrase()
        try await wait { !input.prompts.isEmpty }
        #expect(input.prompts == ["turn-2"])
        #expect(preparations == 2)
    }

    @Test func previewIsRestrictedToLocalWhisper() {
        #expect(!LiveSpeechEngine.apple.canPreviewLocally)
        #expect(!LiveSpeechEngine.core.canPreviewLocally)
    }

    @Test func failedSubmissionDoesNotRetryOrRecordFurtherTurns() async throws {
        let input = Input()
        let live = LiveVoiceSession()
        var dependencies = input.dependencies()
        dependencies.submit = { text in
            input.prompts.append(text)
            throw LiveSpeechError.unavailable
        }
        live.start(dependencies)
        input.phrase()
        input.phrase()
        try await wait { live.error != nil }
        #expect(input.prompts == ["turn-1"])
        #expect(!live.enabled && input.closes == 1)
    }

    @Test func closeLiveRevokesTheMicrophoneAndClearsWindowSharing() async throws {
        let defaults = try #require(UserDefaults(suiteName: "LiveVoiceTests.\(UUID().uuidString)"))
        let model = DesktopCompanionModel(defaults: defaults)
        let input = Input()
        model.beginLive()
        model.liveWindow = LiveWindow(id: 1, pid: 3, name: "Example", title: "Test")
        model.liveVoice.start(input.dependencies())
        try await wait { model.liveVoice.phase == .listening }
        model.endLive(stop: true)
        #expect(!model.liveVoice.enabled && model.liveWindow == nil)
        #expect(input.closes == 1 && input.prompts.isEmpty)
    }

    @Test func inputInterruptionShowsAnErrorAndReleasesTheDevice() async throws {
        let input = Input()
        let live = LiveVoiceSession()
        live.start(input.dependencies())
        try await wait { live.phase == .listening }
        input.frames.finish(throwing: LiveSpeechError.interrupted)
        try await wait { live.error != nil }
        #expect(!live.enabled && input.closes == 1)
    }

    @Test func coreAudioIsMonoBoundedPCM() {
        let data = LiveSpeechTranscriber.wave([0, 0.5, 1, -2], rate: 16000)
        #expect(data.count == 52)
        #expect(data.prefix(4) == Data("RIFF".utf8))
        #expect(data[24..<28] == Data([128, 62, 0, 0]))
        #expect(data[40..<44] == Data([8, 0, 0, 0]))
    }

    @Test func firstCommandAfterIdleIsNotSplitAndPauseIsBounded() throws {
        var gate = LiveSpeechGate(rate: 48000, mode: .fast)
        let silent = [Float](repeating: 0, count: 960)
        let voiced = [Float](repeating: 0.21, count: 960)
        for _ in 0..<1490 { _ = gate.ingest(silent) }
        for _ in 0..<40 { #expect(gate.ingest(voiced) == nil) }
        for _ in 0..<27 { #expect(gate.ingest(silent) == nil) }
        let boundary = gate.ingest(silent) ?? gate.ingest(silent)
        let phrase = try #require(boundary)
        #expect(phrase.count < 2 * 48000)
        #expect(phrase.filter { $0 != 0 }.count == 40 * 960)
    }

    @Test func aShortPauseAndReturningSyllableRemainOneRequest() throws {
        var gate = LiveSpeechGate(rate: 1000, mode: .fast)
        let word = [Float](repeating: 0.24, count: 20)
        let silence = [Float](repeating: 0, count: 20)
        for _ in 0..<12 { #expect(gate.ingest(word) == nil) }
        for _ in 0..<24 { #expect(gate.ingest(silence) == nil) }
        for _ in 0..<10 { #expect(gate.ingest(word) == nil) }
        for _ in 0..<27 { #expect(gate.ingest(silence) == nil) }
        let result = gate.ingest(silence)
        #expect(result?.filter { $0 != 0 }.count == 22 * 20)
    }

    @Test(arguments: LiveSendMode.allCases)
    func automaticPauseResetsOnContinuation(mode: LiveSendMode) {
        var gate = LiveSpeechGate(rate: 1000, mode: mode)
        let word = [Float](repeating: 0.24, count: 20)
        let silence = [Float](repeating: 0, count: 20)
        let frames = Int((mode.pause / 0.02).rounded(.up)) - 1
        for _ in 0..<16 { #expect(gate.ingest(word) == nil) }
        for _ in 0..<frames { #expect(gate.ingest(silence) == nil) }
        #expect(gate.pauseProgress > 0.9)
        #expect(gate.ingest(word) == nil)
        #expect(gate.pauseProgress == 0)
        for _ in 0..<frames { #expect(gate.ingest(silence) == nil) }
        let utterance = gate.ingest(silence) ?? gate.ingest(silence)
        #expect(utterance?.filter { $0 != 0 }.count == 17 * 20)
        #expect(!gate.speaking && gate.pauseProgress == 0)
    }

    @Test(arguments: [false, true])
    func continuousSpeechCrossesRecordingLimitWithoutAnEarlyMessage(continues: Bool) async throws {
        let input = Input()
        let live = LiveVoiceSession()
        defer { live.mute() }
        live.start(input.dependencies())
        let word = [Float](repeating: 0.3, count: 250)
        let silence = [Float](repeating: 0, count: 250)
        for _ in 0..<121 { input.frames.yield(word) }
        try await wait { input.transcriptions == 1 && !live.transcribing }
        #expect(input.prompts.isEmpty && live.transcript == nil && live.phase == .speaking)
        if continues { input.frames.yield(word) }
        for _ in 0..<6 { input.frames.yield(silence) }
        try await wait { !input.prompts.isEmpty }
        #expect(input.prompts == [continues ? "turn-1 turn-2" : "turn-1"])
    }

    @Test func pausePreferenceSurvivesRelaunch() throws {
        let suite = "LivePause.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = DesktopCompanionModel(defaults: defaults)
        #expect(model.liveSendMode.pause == 1.4)
        model.liveSendMode = .longPause
        #expect(DesktopCompanionModel(defaults: defaults).liveSendMode.pause == 2.5)
    }

    @Test func unchangedWindowSkipsPayloadButChangesAndMovesInvalidateIt() throws {
        let target = LiveWindow(id: 1, pid: 42, name: "Example", title: "Test")
        var image = DesktopImageCapture(png: Data([1, 2, 3]), frame: CGRect(x: 0, y: 120, width: 900, height: 600),
                                        displayId: "main", width: 900, height: 600)
        let first = LiveFrame(window: target, image: image)
        #expect(first == LiveFrame(window: target, image: image))
        image.frame.origin.x = -20
        #expect(first != LiveFrame(window: target, image: image))
        image.frame.origin.x = 0
        image.png.append(4)
        #expect(first != LiveFrame(window: target, image: image))
        let attachments = try LiveFrame.attachments(image)
        #expect(attachments.count == 2)
    }
}
