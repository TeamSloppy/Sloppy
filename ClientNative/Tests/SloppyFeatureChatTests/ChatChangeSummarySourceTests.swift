import Foundation
import Testing
@testable import SloppyFeatureChat

@Suite("Chat change summary source")
struct ChatChangeSummarySourceTests {
    private func source(_ path: String...) throws -> String {
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = path.reduce(packageRoot) { $0.appendingPathComponent($1) }
        return try String(chatSourceContentsOf: url, encoding: .utf8)
    }

    @Test("chat uses the review card for turn snapshots, not the working tree")
    func transcriptRendersTurnReview() throws {
        let pane = try source("Sources", "SloppyFeatureChat", "Screens", "Chat", "ChatTranscriptPane.swift")
        let turn = try source("Sources", "SloppyFeatureChat", "Screens", "Chat", "Views", "ChatTurnDiffView.swift")
        #expect(pane.contains("content: .turnChanges(diff,"))
        #expect(!pane.contains("workingTreeSourceControl"))
        #expect(turn.contains("ChatChangeSummaryView("))
        #expect(!turn.contains("DisclosureGroup"))
    }

    @Test("working-tree details live in workspace blocks instead of above the composer")
    func workspaceRendersChangeSummary() throws {
        let composer = try source("Sources", "SloppyFeatureChat", "Screens", "Chat", "ChatComposerOverlay.swift")
        let inspector = try source("Sources", "SloppyClient", "Workspace", "Panel", "DesktopWorkspaceInspector.swift")
        #expect(!composer.contains("ChatComposerChangeSummaryView("))
        #expect(inspector.contains("environment.desktopChangesCard"))
        #expect(inspector.contains("panel.synchronizeSourceControl(sourceControl)"))
    }

    @Test("compact summary title pluralizes changed files")
    @MainActor
    func compactSummaryPluralizesFiles() {
        #expect(ChatComposerChangeSummaryView.title(fileCount: 0) == "Files changed")
        #expect(ChatComposerChangeSummaryView.title(fileCount: 1) == "1 file changed")
        #expect(ChatComposerChangeSummaryView.title(fileCount: 6) == "6 files changed")
    }

    @Test("view model refreshes changes from typed terminal run statuses")
    func viewModelRefreshesAtTerminalRunStatus() throws {
        let viewModel = try source(
            "Sources", "SloppyFeatureChat", "Screens", "Chat", "ChatScreenViewModel+RunState.swift"
        )

        #expect(viewModel.contains("case .paused, .done, .interrupted:"))
        #expect(viewModel.contains("refreshWorkingTreeSourceControl()"))
        #expect(viewModel.contains("taskId: taskId"))
        #expect(viewModel.contains("workingTreeSourceControl = response"))
    }
}
