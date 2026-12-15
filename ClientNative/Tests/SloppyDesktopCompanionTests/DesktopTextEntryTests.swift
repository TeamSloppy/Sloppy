import Foundation
import AppKit
import Testing
import SloppyComputerControl
@testable import SloppyDesktopCompanion

@MainActor
struct DesktopTextEntryTests {
    @Test func displayCaptureUsesQuartzPointsAndPreservesCroppedImageResolution() {
        let display = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let size = DesktopContextCapture.outputSize(frame: display, backingScale: 2, forClicking: true)
        #expect(size == CGSize(width: 1728, height: 1117))
        let previousPixel = CGPoint(x: 1450, y: 600)
        #expect(CGPoint(x: previousPixel.x * size.width / 3456, y: previousPixel.y * size.height / 2234)
            == CGPoint(x: 725, y: 300))
        let crop = CGRect(x: -1100, y: 300, width: 640, height: 480)
        #expect(DesktopContextCapture.outputSize(frame: crop, backingScale: 2, forClicking: false)
            == CGSize(width: 1280, height: 960))
    }

    @Test func singleClickPostsUnmodifiedDownAndUp() throws {
        var events: [CGEvent] = []
        try DesktopComputerInput(post: { events.append($0) }).click(.init(x: 725, y: 300))
        #expect(events.count == 2)
        #expect(events.allSatisfy { $0.getIntegerValueField(.mouseEventClickState) == 1 && $0.flags.isEmpty })
    }

    @Test func replacesSelectionInNativeEditorAndChecksUTF16Insertion() async throws {
        let editor = NSTextView(frame: .init(x: 0, y: 0, width: 400, height: 100))
        editor.string = "🎤 old tail"
        editor.setSelectedRange(NSRange(location: 3, length: 3))
        let target = DesktopTextEntry.Editor(
            focused: { true },
            selection: { editor.selectedRange() },
            read: { (editor.string as NSString).substring(with: $0) },
            replace: { editor.insertText($0, replacementRange: editor.selectedRange()) },
            post: { _ in Issue.record("Unexpected fallback") }
        )
        try await DesktopTextEntry.insert("Проверка ввода ✨", in: target) { true }
        #expect(editor.string == "🎤 Проверка ввода ✨ tail")
    }

    @Test func keyEventsWithoutAChangeAreNotSuccess() async {
        var posted = 0
        let target = DesktopTextEntry.Editor(
            focused: { true }, selection: { NSRange(location: 0, length: 0) },
            read: { _ in "" }, replace: nil, post: { _ in posted += 1 }
        )
        await #expect(throws: ComputerControlError.self) {
            try await DesktopTextEntry.insert("🙂", in: target) { true }
        }
        #expect(posted == 2)
    }

    @Test func stopsOnFocusLossAndNeverReplaysTheWrite() async {
        var posted = 0
        let target = DesktopTextEntry.Editor(
            focused: { posted == 0 }, selection: { NSRange(location: 0, length: 0) },
            read: { _ in nil }, replace: nil, post: { _ in posted += 1 }
        )
        await #expect(throws: CancellationError.self) {
            try await DesktopTextEntry.insert("абв", in: target) { true }
        }
        #expect(posted == 2)
    }

    @Test func missingFocusOrReadOnlyAndSecureFieldsDoNotAcceptInput() async {
        #expect(!DesktopTextEntry.acceptsText(role: "AXTextField", subrole: "AXSecureTextField", editable: true, protected: nil))
        #expect(!DesktopTextEntry.acceptsText(role: "AXTextArea", subrole: nil, editable: false, protected: nil))
        #expect(!DesktopTextEntry.acceptsText(role: "AXTextField", subrole: nil, editable: true, protected: true))
        #expect(!DesktopTextEntry.acceptsText(role: "AXButton", subrole: nil, editable: nil, protected: nil))
        let target = DesktopTextEntry.Editor(
            focused: { false }, selection: { nil }, read: { _ in nil },
            replace: { _ in Issue.record("Unexpected write") }, post: { _ in Issue.record("Unexpected event") }
        )
        await #expect(throws: ComputerControlError.self) {
            try await DesktopTextEntry.insert("test", in: target) { true }
        }
    }
}
