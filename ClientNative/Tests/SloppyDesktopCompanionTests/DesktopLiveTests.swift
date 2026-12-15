import Foundation
import SloppyClientCore
import Testing
@testable import SloppyDesktopCompanion

@MainActor
struct DesktopLiveTests {
    private func companion() throws -> DesktopCompanionModel {
        let defaults = try #require(UserDefaults(suiteName: "DesktopLive.\(UUID().uuidString)"))
        return DesktopCompanionModel(defaults: defaults)
    }

    @Test func onlyCurrentAssistantTextAppearsAndOpeningTwiceKeepsIt() throws {
        let model = try companion()
        model.messages = [.init(role: .assistant, segments: [.init(kind: .text, text: "Old")])]
        model.beginLive()
        #expect(model.liveVisible && !model.isRecording && !model.isSending)
        #expect(model.liveAnswer == nil)
        model.didSubmitPrompt("Question")
        model.messages.append(.init(role: .user, segments: [.init(kind: .text, text: "Question")]))
        #expect(model.liveAnswer == nil)
        model.messages.append(.init(role: .assistant, segments: [.init(kind: .text, text: "Partial")]))
        #expect(model.isWorking && model.liveAnswer == "Partial")
        model.messages[2].segments = [.init(kind: .text, text: "Final")]
        model.beginLive()
        #expect(model.liveAnswer == "Final")
        model.endLive(stop: false)
        #expect(model.liveAnswer == nil)
        model.beginLive()
        #expect(model.liveAnswer == nil)
    }

    @Test func replyArrivingBeforePostReturnsRemainsVisible() throws {
        let model = try companion()
        model.beginLive()
        model.messages = [.init(role: .assistant, segments: [.init(kind: .text, text: "Fast reply")])]
        model.didSubmitPrompt("Prompt", baseline: [])
        #expect(model.liveAnswer == "Fast reply")
    }

    @Test func liveShortcutDoesNotTriggerOtherModesOrRepeat() {
        let shortcut = DesktopPointerShortcut()
        var live = 0
        var other = 0
        shortcut.onLive = { live += 1 }
        shortcut.onPressed = { other += 1 }
        shortcut.onActionRing = { other += 1 }
        shortcut.onMagicPointer = { other += 1 }
        shortcut.handleLive(pressed: true)
        shortcut.handleLive(pressed: true)
        #expect(live == 1 && other == 0)
        shortcut.handleLive(pressed: false)
        shortcut.handleLive(pressed: true)
        #expect(live == 2 && other == 0)
    }
}
