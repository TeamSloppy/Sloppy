#if os(macOS)
import AppKit
import SwiftUI
import Testing
import SloppyClientCore
import SloppyClientUI
import SloppyUITestSupport
@testable import SloppyFeatureChat

@Suite("Chat change summary interaction", .serialized, .appKitUI, .appKitIsolation)
@MainActor
struct ChatChangeSummaryInteractionTests {
    @Test func cleanTreeIsHiddenAndChangedTreeOpensReview() async throws {
        AppKitTestAccessibility.enable()
        var opened: ProjectWorkingTreeSourceControlResponse?
        func summary(_ sourceControl: ProjectWorkingTreeSourceControlResponse) -> AnyView {
            AnyView(ChatChangeSummaryView(sourceControl: sourceControl)
                .environment(\.workingTreeReviewHandler, { sourceControl, _, _ in opened = sourceControl })
                .theme(.sloppyDark))
        }
        let clean = ProjectWorkingTreeSourceControlResponse(providerId: "git", isRepository: true)
        let host = NSHostingView(rootView: summary(clean))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 180),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.contentView = nil; window.close() }
        try await Task.sleep(for: .milliseconds(150))
        #expect(AppKitTestAccessibility.element(in: host, identifier: "chat.change-summary") == nil)
        // File metadata changes can have zero changed lines and still need review.
        let changed = ProjectWorkingTreeSourceControlResponse(
            providerId: "git", isRepository: true,
            diff: "diff --git a/tool.sh b/tool.sh\nold mode 100644\nnew mode 100755\n"
        )
        #expect(changed.hasChanges)
        host.rootView = summary(changed)
        try await Task.sleep(for: .milliseconds(150))
        let button = try #require(AppKitTestAccessibility.element(in: host, identifier: "chat.change-summary"))
        #expect(AppKitTestAccessibility.press(button))
        #expect(opened == changed)
    }

    @Test func lastTurnReviewUsesOnlyVerifiedPatches() async throws {
        AppKitTestAccessibility.enable()
        let diff = try JSONDecoder().decode(ChatTurnDiff.self, from: Data(#"""
        {"truncated":true,"files":[
          {"path":"/repo/First File.swift","attribution":"verified","patch":"--- /repo/First File.swift\n+++ /repo/First File.swift\n@@ -1 +1 @@\n-old\n+new\n","additions":1,"deletions":1},
          {"path":"/repo/Second.swift","attribution":"verified","patch":"--- /dev/null\n+++ /repo/Second.swift\n@@ -0,0 +1 @@\n+new\n","additions":1,"deletions":0},
          {"path":"unrelated.swift","attribution":"interleaved","patch":"do not display","additions":100,"deletions":50},
          {"path":"too-large.swift","attribution":"limited","additions":0,"deletions":0}
        ]}
        """#.utf8))
        var opened: ProjectWorkingTreeSourceControlResponse?
        var title: String?
        let host = NSHostingView(rootView: ChatTurnDiffView(diff: diff, isLastTurn: true)
            .environment(\.workingTreeReviewHandler, { snapshot, name, _ in
                opened = snapshot
                title = name
            })
            .theme(.sloppyDark)
            .padding()
            .background(Theme.sloppyDark.colors.background))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 145),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.contentView = nil; window.close() }
        try await Task.sleep(for: .milliseconds(150))
        let button = try #require(AppKitTestAccessibility.element(in: host, identifier: "chat.change-summary"))
        #expect(AppKitTestAccessibility.press(button))
        let snapshot = try #require(opened)
        #expect(title == "Last Turn")
        #expect(snapshot.linesAdded == 2)
        #expect(snapshot.linesDeleted == 1)
        #expect(snapshot.diffTruncated)
        #expect(!snapshot.diff.contains("do not display"))
        #expect(snapshot.message?.contains("unrelated.swift") == true)
        #expect(snapshot.message?.contains("too-large.swift") == true)
        #expect(CodeReviewDiffParser.parse(snapshot.diff).map(\.displayPath) == ["/repo/First File.swift", "/repo/Second.swift"])
        if let path = ProcessInfo.processInfo.environment["SLOPPY_LAST_TURN_SCREENSHOT"] {
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try #require(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
        }
    }

}
#endif
