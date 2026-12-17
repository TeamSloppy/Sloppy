import Foundation
import CoreGraphics
import Testing
@testable import SloppyDesktopCompanion

@MainActor
struct LiveWindowKeyboardTests {
    @Test func recognizesOnlyCompleteArrowSequences() {
        #expect(LiveArrowCommand.parse("Вверх.", locale: "ru-RU") == [.up])
        #expect(LiveArrowCommand.parse("Вправо, вверх.", locale: "ru-RU") == [.right, .up])
        #expect(LiveArrowCommand.parse("Вправо. Вверх.", locale: "ru-RU") == [.right, .up])
        #expect(LiveArrowCommand.parse("влево вниз", locale: "ru-RU") == [.left, .down])
        #expect(LiveArrowCommand.parse("right, up", locale: "en-US") == [.right, .up])
        #expect(LiveArrowCommand.parse("найди стрелку вверх", locale: "ru-RU") == nil)
        #expect(LiveArrowCommand.parse("вверх, потом открой Safari", locale: "ru-RU") == nil)
        #expect(LiveArrowCommand.parse("вверх?", locale: "ru-RU") == nil)
    }

    @Test func dispatchesToSelectedWindowWithoutAgentAndRechecksFocusBetweenKeys() async throws {
        let defaults = try #require(UserDefaults(suiteName: "LiveKeyboard.\(UUID().uuidString)"))
        var frontWindow: CGWindowID = 42
        var permission = true
        var events: [CGKeyCode] = []
        var loseFocusAfterFirstKey = false
        let keyboard = LiveWindowKeyboard(canPost: { permission }, frontWindowID: { pid in
            #expect(pid == 123)
            return frontWindow
        }, post: { event, pid in
            #expect(pid == 123)
            events.append(CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode)))
            if loseFocusAfterFirstKey && event.type == .keyUp { frontWindow = 99 }
        })
        let model = DesktopCompanionModel(defaults: defaults, liveWindowKeyboard: keyboard)
        model.beginLive()
        model.liveWindow = LiveWindow(id: 42, pid: 123, name: "Safari", title: "2048")
        #expect(!model.isConnected)
        model.isSending = true

        try await model.submitLiveSpeech("вправо, вверх")
        #expect(events == [124, 124, 126, 126])
        #expect(model.liveAnswer == "Pressed → ↑")
        #expect(model.isSending)
        model.isSending = false

        events.removeAll()
        loseFocusAfterFirstKey = true
        try await model.submitLiveSpeech("вправо, вверх")
        #expect(events == [124, 124])
        #expect(model.liveAnswer == nil && model.error != nil)

        events.removeAll()
        try await model.submitLiveSpeech("вверх")
        #expect(events.isEmpty)

        frontWindow = 42
        permission = false
        try await model.submitLiveSpeech("вверх")
        #expect(events.isEmpty && model.error != nil)

        loseFocusAfterFirstKey = false
        permission = true
        try await model.submitLiveSpeech("вверх")
        #expect(events == [126, 126])
        #expect(model.liveAnswer == "Pressed ↑" && model.error == nil)

        model.liveWindow = nil
        await #expect(throws: LiveSpeechError.self) { try await model.submitLiveSpeech("вверх") }
        #expect(events == [126, 126])
    }
}
