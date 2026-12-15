import Foundation
import SloppyClientCore

enum LiveSpeechIssue: LocalizedError, Equatable {
    case microphone, speechPermission, dictation, language, whisper, voiceDetector

    static func identify(_ error: Error) -> Self? {
        if let issue = error as? Self { return issue }
        if case DictationRecorderError.microphonePermissionDenied = error { return .microphone }
        if case AppleSpeechTranscriberError.speechRecognitionPermissionDenied = error { return .speechPermission }
        let failure = error as NSError
        if failure.domain == "kLSRErrorDomain", failure.code == 201 { return .dictation }
        return nil
    }

    var errorDescription: String? {
        switch self {
        case .microphone: "Allow Sloppy Desktop Companion to use the microphone in Privacy & Security, then try again."
        case .speechPermission: "Allow Speech Recognition for Sloppy Desktop Companion in Privacy & Security, then try again."
        case .dictation: "Apple Dictation is off. Turn on Dictation in Keyboard settings or choose another speech engine in Companion."
        case .language: "On-device Apple Speech is unavailable for this language. Choose another language or transcription provider in Companion."
        case .whisper: "Local Whisper could not transcribe this phrase. Check the installed model or choose another speech engine in Companion."
        case .voiceDetector: "The local speech detector is missing. Reinstall Sloppy Desktop Companion or choose another speech engine."
        }
    }

    var settingsLink: (label: String, url: URL)? {
        let page: String
        let label: String
        switch self {
        case .microphone:
            page = "com.apple.preference.security?Privacy_Microphone"
            label = "Microphone settings"
        case .speechPermission:
            page = "com.apple.preference.security?Privacy_SpeechRecognition"
            label = "Speech settings"
        case .dictation:
            page = "com.apple.Keyboard-Settings.extension"
            label = "Keyboard settings"
        case .language, .whisper, .voiceDetector:
            return nil
        }
        guard let url = URL(string: "x-apple.systempreferences:" + page) else { return nil }
        return (label, url)
    }
}
