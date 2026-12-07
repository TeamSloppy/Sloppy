import Foundation
import Observation
import SloppyClientCore
import SloppyClientUI
import SwiftUI
import UniformTypeIdentifiers

extension ChatScreenViewModel {
    static let dictationLevelCapacity = 256

    var canStartDictation: Bool {
        dictationPhase == .idle && !shouldShowStopButton && !isSending
    }

    public func startDictation() {
        guard canStartDictation else { return }

        dismissComposerFocus()
        voiceReplyPlayer.stop()
        dictationPhase = .starting
        let cleanup = dictationTask
        dictationTask = Task { @MainActor in
            do {
                await cleanup?.value
                try Task.checkCancellation()
                try await dictationRecorder.start()
                guard !Task.isCancelled else { return }
                dictationPhase = .recording
                dictationDuration = 0
                dictationTask = nil
                beginDictationMetering()
            } catch {
                guard !Task.isCancelled else { return }
                resetDictationState()
                showSessionStatus(error.localizedDescription)
            }
        }
    }

    public func stopDictation() {
        guard dictationPhase == .recording else {
            return
        }

        dictationPhase = .transcribing
        dictationMeterTask?.cancel()
        dictationMeterTask = nil

        dictationTask = Task { @MainActor in
            do {
                let capture = try await dictationRecorder.stop()
                defer { try? FileManager.default.removeItem(at: capture.fileURL) }
                try Task.checkCancellation()
                dictationDuration = capture.duration
                let transcript = try await transcribeDictationCapture(capture)
                try Task.checkCancellation()
                composerDraft.text = [composerDraft.text, transcript].filter { !$0.isEmpty }.joined(separator: "\n")
                resetDictationState()
            } catch {
                guard !Task.isCancelled else { return }
                resetDictationState()
                showSessionStatus(error.localizedDescription)
            }
        }
    }

    private func beginDictationMetering() {
        dictationMeterTask?.cancel()
        dictationMeterTask = Task { @MainActor in
            while !Task.isCancelled, dictationPhase == .recording {
                let snapshot = await dictationRecorder.snapshot()
                guard !Task.isCancelled, dictationPhase == .recording else { return }
                dictationDuration = snapshot.elapsed
                appendDictationLevel(Self.dictationDisplayLevel(for: snapshot))
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    static func dictationDisplayLevel(for snapshot: DictationRecorderSnapshot) -> CGFloat {
        guard let power = snapshot.powerDBFS else { return CGFloat(snapshot.level).clamp(0, 1) }
        // Spread the speech range across the meter instead of displaying linear amplitude.
        return CGFloat((power + 65) / 53).clamp(0, 1)
    }

    private func appendDictationLevel(_ level: CGFloat) {
        dictationLevels.removeFirst()
        dictationLevels.append(level)
    }

    private func transcribeDictationCapture(_ capture: DictationCapture) async throws -> String {
        let audioData = try Data(contentsOf: capture.fileURL)
        guard !audioData.isEmpty else {
            throw DictationRecorderError.noCapture
        }
        let config = await resolvedVoiceConfig()
        do {
            let response = try await apiClient.transcribeVoice(
                VoiceTranscriptionRequest(
                    audioBase64: audioData.base64EncodedString(),
                    mimeType: capture.mimeType,
                    language: config?.transcriptionLanguage
                )
            )
            let text = response.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                throw DictationRecorderError.noSpeechDetected
            }
            return text
        } catch {
            try Task.checkCancellation()
            guard VoiceTranscriptionFallback.allowsOnDeviceRecognition(after: error) else {
                throw error
            }
            let fallback = try await AppleSpeechTranscriber.transcribe(
                fileURL: capture.fileURL,
                localeIdentifier: config?.transcriptionLanguage ?? Locale.current.identifier
            )
            let text = fallback.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                throw DictationRecorderError.noSpeechDetected
            }
            return text
        }
    }

    /// Core's voice settings (language, providers), fetched once per view model; nil if unreachable.
    private func resolvedVoiceConfig() async -> VoiceConfig? {
        if let voiceConfig { return voiceConfig }
        if let voiceConfigTask { return await voiceConfigTask.value }
        let client = apiClient
        let task = Task { try? await client.fetchVoiceConfig() }
        voiceConfigTask = task
        let config = await task.value
        voiceConfigTask = nil
        voiceConfig = config
        return config
    }

    public func toggleReadAloud() {
        isReadAloudEnabled.toggle()
        UserDefaults.standard.set(isReadAloudEnabled, forKey: "sloppy.chat.readAloud")
        if !isReadAloudEnabled {
            voiceReplyPlayer.stop()
        }
    }

    public func stopSpeakingReply() {
        voiceReplyPlayer.stop()
    }

    /// Speaks one assistant message on demand (message menu), regardless of the auto setting.
    public func speakReply(_ message: ChatMessage) {
        speak(message.textContent)
    }

    func speakFinishedReply(_ message: ChatMessage) {
        guard isReadAloudEnabled, dictationPhase == .idle,
              spokenReplyIDs.insert(message.id).inserted else {
            return
        }
        speak(message.textContent)
    }

    private func speak(_ markdown: String) {
        let client = apiClient
        Task { @MainActor in
            let config = await resolvedVoiceConfig()
            voiceReplyPlayer.speak(
                markdown: markdown,
                localeIdentifier: config?.transcriptionLanguage ?? Locale.current.identifier
            ) { request in
                try await client.synthesizeVoice(request)
            }
        }
    }

    private func resetDictationState() {
        dictationTask = nil
        dictationMeterTask?.cancel()
        dictationMeterTask = nil
        dictationPhase = .idle
        dictationDuration = 0
        dictationLevels = Array(repeating: 0, count: Self.dictationLevelCapacity)
    }

    func cancelDictationIfNeeded() {
        guard dictationPhase != .idle else {
            return
        }
        dictationTask?.cancel()
        let cleanup = Task {
            await dictationRecorder.cancel()
        }
        resetDictationState()
        dictationTask = cleanup
    }

    func cancelRecordingIfNeeded() {
        if dictationPhase == .starting || dictationPhase == .recording {
            cancelDictationIfNeeded()
        }
    }
}
