import Foundation
import SloppyClientCore
import Testing
@testable import SloppyFeatureChat

#if os(macOS)
import AppKit
import SwiftUI
#endif

@Suite("Chat dictation source")
struct ChatDictationSourceTests {
    private var viewModelSource: String {
        get throws {
            let packageRoot = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
            let sourceURL = packageRoot
                .appendingPathComponent("Sources")
                .appendingPathComponent("SloppyFeatureChat/Screens/Chat/ChatScreenViewModel.swift")
            return try String(chatSourceContentsOf: sourceURL, encoding: .utf8)
        }
    }

    private var apiClientSource: String {
        get throws {
            let packageRoot = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
            let sourceURL = packageRoot
                .appendingPathComponent("Sources")
                .appendingPathComponent("SloppyClientCore")
                .appendingPathComponent("SloppyAPIClient.swift")
            return try String(chatSourceContentsOf: sourceURL, encoding: .utf8)
        }
    }

    @Test("view model owns dictation state metering and transcript handoff")
    func viewModelOwnsDictationLifecycle() throws {
        let source = try viewModelSource

        #expect(source.contains("public internal(set) var dictationPhase: ChatComposerDictationPhase = .idle"))
        #expect(source.contains("public internal(set) var dictationLevels: [CGFloat]"))
        #expect(source.contains("public var isShowingDictationComposer: Bool"))
        #expect(source.contains("let dictationRecorder = DictationRecorder()"))
        #expect(source.contains("public func startDictation()"))
        #expect(source.contains("public func stopDictation()"))
        #expect(source.contains("private func beginDictationMetering()"))
        #expect(source.contains("private func appendDictationLevel("))
        #expect(source.contains("[composerDraft.text, transcript]"))
    }

    @Test("api client exposes voice transcription endpoint for dictation")
    func apiClientExposesVoiceTranscriptionEndpoint() throws {
        let source = try apiClientSource

        #expect(source.contains("public func transcribeVoice("))
        #expect(source.contains("try await voice.transcribe(request)"))
    }
}

@MainActor
@Test func dictationMeterDistinguishesQuietSpeechFromSilence() {
    let silence = ChatScreenViewModel.dictationDisplayLevel(for: .init(powerDBFS: -160))
    let quiet = ChatScreenViewModel.dictationDisplayLevel(for: .init(powerDBFS: -48))
    let loud = ChatScreenViewModel.dictationDisplayLevel(for: .init(powerDBFS: -18))
    let clipped = ChatScreenViewModel.dictationDisplayLevel(for: .init(powerDBFS: 0))
    #expect(silence == 0)
    #expect(quiet > 0.25)
    #expect(loud > quiet + 0.4)
    #expect(clipped == 1)
}

#if os(macOS)
@MainActor
@Test(arguments: [160, 880, 1800])
func dictationWaveformFillsItsWidthAndShowsChangesInLevel(width: Int) throws {
    let levels = Array(repeating: CGFloat(0.1), count: 240) + Array(repeating: CGFloat(0.9), count: 16)
    let renderer = ImageRenderer(content: DictationWaveform(levels: levels).frame(width: CGFloat(width)))
    let image = try #require(renderer.cgImage)
    let bitmap = NSBitmapImageRep(cgImage: image)

    let columnHeights = (0..<bitmap.pixelsWide).map { x in
        (0..<bitmap.pixelsHigh).count { y in
            guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
            return color.alphaComponent > 0.5 && color.redComponent > 0.6 && color.greenComponent < 0.35
        }
    }
    let first = try #require(columnHeights.firstIndex { $0 > 0 })
    let last = try #require(columnHeights.lastIndex { $0 > 0 })
    #expect(first <= 5)
    #expect(last >= width - 6)
    #expect((columnHeights.suffix(24).max() ?? 0) > (columnHeights.prefix(24).max() ?? 0) + 10)
}
#endif
