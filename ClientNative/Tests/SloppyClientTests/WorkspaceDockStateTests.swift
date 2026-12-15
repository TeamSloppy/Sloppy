import Foundation
import SloppyClientCore
import Testing
@testable import SloppyClient

@Suite("Workspace dock state")
@MainActor
struct WorkspaceDockStateTests {
    @Test func openingEmptyDockStartsWithBrowserAndReopenKeepsItsPage() {
        let dock = WorkspaceDockState()
        dock.toggleVisibility()
        #expect(dock.isPresented)
        #expect(dock.tabs.count == 1)
        #expect(dock.selectedTab?.kind == .browser)
        let browser = dock.selectedTab
        browser?.browser?.currentURL = URL(string: "https://example.com/docs")
        dock.toggleVisibility()
        #expect(!dock.isPresented)
        dock.toggleVisibility()
        #expect(dock.selectedTab === browser)
        #expect(dock.tabs.count == 1)
        #expect(dock.selectedTab?.browser?.currentURL?.absoluteString == "https://example.com/docs")
    }

    @Test func preparingReviewChatDoesNotPresentAnEmptyPanel() {
        let dock = WorkspaceDockState()
        let tab = dock.open(.sideChat, present: false)
        #expect(dock.tabs.count == 1)
        #expect(dock.selectedID == nil)
        #expect(!dock.isPresented)
        dock.select(tab)
        #expect(dock.isPresented)
        #expect(dock.selectedID == tab.id)
    }

    @Test func browserTabTitleFollowsThePageAndResetsForBlankPages() {
        let dock = WorkspaceDockState()
        let tab = dock.open(.browser)
        #expect(tab.title == "New tab")
        tab.browser?.currentURL = URL(string: "https://example.com/docs")
        #expect(tab.title == "example.com")
        tab.browser?.pageTitle = "Documentation"
        #expect(tab.title == "Documentation")
        tab.browser?.pageTitle = "  "
        tab.browser?.currentURL = URL(string: "about:blank")
        #expect(tab.title == "New tab")
        #expect(dock.open(.terminal).title == "Terminal")
    }

    @Test func hideAndReopenPreservesTabsSelectionAndWidth() {
        let dock = WorkspaceDockState()
        let browser = dock.open(.browser)
        browser.browser?.addressText = "https://example.com"
        let terminal = dock.open(.terminal)
        let chat = dock.open(.sideChat)
        dock.preferredWidth = 730
        dock.select(terminal)
        dock.toggleVisibility()
        #expect(!dock.isPresented)
        dock.toggleVisibility()
        #expect(dock.tabs.map(\.id) == [browser.id, terminal.id, chat.id])
        #expect(dock.selectedID == terminal.id)
        #expect(dock.preferredWidth == 730)
        #expect(browser.browser?.addressText == "https://example.com")
    }

    @Test func projectsKeepIndependentStateAcrossNavigation() {
        let store = WorkspaceDockStore()
        let first = store.state(server: "local", projectID: "a", fallbackID: "1", context: nil)
        let browser = first.open(.browser)
        first.preferredWidth = 650
        first.hide()
        let second = store.state(server: "local", projectID: "b", fallbackID: "1", context: nil)
        second.open(.sideChat)
        let restored = store.state(server: "local", projectID: "a", fallbackID: "different-main-tab", context: nil)
        #expect(restored === first)
        #expect(restored.selectedID == browser.id)
        #expect(restored.preferredWidth == 650)
        #expect(!restored.isPresented)
        #expect(second.tabs.count == 1)
        #expect(store.state(server: "remote", projectID: "a", fallbackID: "1", context: nil) !== first)
    }

    @Test func multipleBrowsersKeepSeparatePagesAndAgentRevealReusesItsPage() {
        let dock = WorkspaceDockState()
        let first = dock.open(.browser)
        let second = dock.open(.browser)
        #expect(first.browser !== second.browser)
        first.browser?.addressText = "first.example"
        second.browser?.addressText = "second.example"
        let revealed = dock.open(.browser, browser: first.browser)
        #expect(revealed === first)
        #expect(dock.tabs.count == 2)
        #expect(dock.selectedID == first.id)
        #expect(second.browser?.addressText == "second.example")
    }

    @Test func closingOneTabSelectsNeighbourAndDoesNotCloseOthers() {
        let dock = WorkspaceDockState()
        let first = dock.open(.browser)
        let second = dock.open(.sideChat)
        let third = dock.open(.terminal)
        dock.select(second)
        dock.close(second.id)
        #expect(dock.selectedID == third.id)
        #expect(dock.tabs.map(\.id) == [first.id, third.id])
        dock.close(first.id)
        #expect(dock.selectedID == third.id)
    }

    @Test func closingSelectedSidePanelTabsHidesPanelAfterLastTab() {
        let dock = WorkspaceDockState()
        let first = dock.open(.browser)
        dock.open(.sideChat)

        dock.closeSelectedTabOrHide()
        #expect(dock.tabs.map(\.id) == [first.id])
        #expect(dock.selectedID == first.id)
        #expect(dock.isPresented)

        dock.closeSelectedTabOrHide()
        #expect(dock.tabs.isEmpty)
        #expect(dock.selectedID == nil)
#if os(macOS)
        #expect(!dock.isPresented)
        dock.toggleVisibility()
        #expect(dock.isPresented)
        #expect(dock.tabs.count == 1)
        #expect(dock.selectedTab?.kind == .browser)
        #expect(dock.selectedID != first.id)
#else
        #expect(dock.isPresented)
        dock.closeSelectedTabOrHide()
        #expect(!dock.isPresented)
#endif
    }

    @Test func inspectorYieldsBeforeChatAndSplitPanesBecomeTooNarrow() {
        for split in [false, true] {
            for width in stride(from: CGFloat(320), through: 1800, by: 4) {
                let layout = DesktopWorkspaceLayout(width: width, dockPresented: true, split: split)
                let available = width - layout.inspector
                let dock = WorkspaceDockState.visibleWidth(preferred: 900, available: available,
                    minimum: DesktopWorkspaceLayout.minimumDockWidth, contentMinimum: layout.contentMinimum)
                if width >= 800 {
                    #expect(dock >= 320)
                    #expect(available - dock >= 480)
                } else {
                    #expect(layout.inspector == 0)
                }
                if split && width >= 984 {
                    let chat = available - dock
                    for fraction in [0.12, 0.5, 0.88] {
                        let first = DesktopWorkspaceLayout.primaryWidth(in: chat, fraction: fraction)
                        #expect(first >= 320)
                        #expect(chat - first - DesktopWorkspaceLayout.splitHandleWidth >= 320)
                    }
                }
            }
        }
        #expect(DesktopWorkspaceLayout(width: 1080, dockPresented: false, split: false).inspector == 304)
        #expect(DesktopWorkspaceLayout(width: 1080, dockPresented: true, split: false).inspector == 280)
        #expect(DesktopWorkspaceLayout(width: 1320, dockPresented: true, split: true).inspector == 304)
    }

    @Test func widthCanGrowBeyondOldLimitAndFitsSmallWindows() {
        #expect(WorkspaceDockState.visibleWidth(preferred: 900, available: 1600) == 900)
        #expect(WorkspaceDockState.visibleWidth(preferred: 900, available: 700) < 700)
        #expect(WorkspaceDockState.visibleWidth(preferred: 200, available: 1600) == 240)
        #expect(WorkspaceDockState.visibleWidth(preferred: 900, available: 0) == 0)
    }
}
