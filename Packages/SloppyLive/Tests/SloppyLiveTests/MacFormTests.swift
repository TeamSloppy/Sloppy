#if os(macOS)
import ApplicationServices
import Testing
@testable import SloppyLive

@MainActor
struct MacFormTests {
    @Test func appKitLeafNeverRequestsChildAtIndexZero() throws {
        let children = try MacForm.children(limit: 0, size: { count in
            count = 0
            return .success
        }, copy: { _, _ in
            Issue.record("Index zero is invalid on an AppKit leaf")
            return .illegalArgument
        })
        #expect(children.isEmpty)
    }

    @Test func failedInspectionDoesNotMasqueradeAsALeaf() {
        #expect(throws: (any Error).self) {
            try MacForm.children(limit: 3, size: { _ in .cannotComplete }, copy: { _, _ in .success })
        }
        #expect(throws: (any Error).self) {
            try MacForm.children(limit: 3, size: { count in
                count = 1
                return .success
            }, copy: { _, _ in .illegalArgument })
        }
    }
}
#endif
