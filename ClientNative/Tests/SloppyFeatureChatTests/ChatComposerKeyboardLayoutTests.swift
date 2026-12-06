import Foundation
import SloppyClientCore
import Testing

@testable import SloppyFeatureChat

@Suite("Chat composer keyboard layout")
struct ChatComposerKeyboardLayoutTests {
    @Test("phone composer keeps only a tight gap above the keyboard")
    func phoneComposerKeepsOnlyTightGapAboveKeyboard() {
        let inset = ChatComposerKeyboardLayout.phoneBottomInset(
            rootSafeAreaBottom: 34,
            effectiveSafeAreaBottom: 336,
            normalMinimumSpacing: 12,
            keyboardSpacing: 8
        )

        #expect(inset == 8)
    }

    @Test("phone composer preserves home indicator clearance without keyboard")
    func phoneComposerPreservesHomeIndicatorClearanceWithoutKeyboard() {
        let inset = ChatComposerKeyboardLayout.phoneBottomInset(
            rootSafeAreaBottom: 34,
            effectiveSafeAreaBottom: 34,
            normalMinimumSpacing: 12,
            keyboardSpacing: 8
        )

        #expect(inset == 42)
    }

    @Test("phone composer keeps minimum spacing on flat-bottom screens")
    func phoneComposerKeepsMinimumSpacingOnFlatBottomScreens() {
        let inset = ChatComposerKeyboardLayout.phoneBottomInset(
            rootSafeAreaBottom: 0,
            effectiveSafeAreaBottom: 0,
            normalMinimumSpacing: 12,
            keyboardSpacing: 8
        )

        #expect(inset == 12)
    }
}

@Suite("Mobile composer presentation")
@MainActor
struct MobileComposerPresentationTests {
    @Test func draftsSurviveARecreatedComposerAndStayScopedToTheirChatAndServer() throws {
        let baseURL = try #require(URL(string: "https://draft-\(UUID().uuidString).invalid"))
        let otherURL = try #require(URL(string: "https://draft-\(UUID().uuidString).invalid"))
        let writer = makeModel(baseURL: baseURL)
        let reference = ChatComposerReference(rawText: "@src", title: "src",
                                               target: .file(projectId: "project", path: "src"))
        writer.syncComposerDraft(toSessionId: "first", projectId: "project", taskId: nil, agentId: "agent")
        writer.composerDraft.text = "Keep @src\n"
        writer.composerDraft.registerReferences([reference])
        writer.attachData(Data([0x01, 0x02]), suggestedName: "draft.bin", mimeType: "application/octet-stream")
        writer.addQuoteToComposer("Quoted text")
        let quote = try #require(writer.composerQuotes.first)
        writer.updateComposerQuote(id: quote.id, comment: "Unsent comment")

        let reopened = makeModel(baseURL: baseURL)
        reopened.syncComposerDraft(toSessionId: "other", projectId: "project", taskId: nil, agentId: "agent")
        #expect(reopened.composerDraft.text.isEmpty)
        reopened.syncComposerDraft(toSessionId: "first", projectId: "project", taskId: nil, agentId: "agent")
        #expect(reopened.composerDraft.text == "Keep @src\n")
        #expect(reopened.composerDraft.references == [reference])
        #expect(reopened.composerAttachments == writer.composerAttachments)
        #expect(reopened.composerQuotes == writer.composerQuotes)

        let otherServer = makeModel(baseURL: otherURL)
        otherServer.syncComposerDraft(toSessionId: "first", projectId: "project", taskId: nil, agentId: "agent")
        #expect(otherServer.composerDraft.text.isEmpty)
        #expect(otherServer.composerAttachments.isEmpty)
        #expect(otherServer.composerQuotes.isEmpty)

        reopened.clearActiveComposerDraft()
        let afterSending = makeModel(baseURL: baseURL)
        afterSending.syncComposerDraft(toSessionId: "first", projectId: "project", taskId: nil, agentId: "agent")
        #expect(afterSending.composerDraft.text.isEmpty)
        #expect(afterSending.composerDraft.references.isEmpty)
        #expect(afterSending.composerAttachments.isEmpty)
        #expect(afterSending.composerQuotes.isEmpty)
    }

    @Test func attachmentAndQuoteOnlyDraftMigratesWhenAgentLoads() throws {
        let baseURL = try #require(URL(string: "https://draft-\(UUID().uuidString).invalid"))
        let writer = makeModel(baseURL: baseURL)
        writer.syncComposerDraft(toSessionId: nil, projectId: "project", taskId: nil, agentId: nil)
        writer.attachData(Data([42]), suggestedName: "only.bin", mimeType: "application/octet-stream")
        writer.addQuoteToComposer("Only a quote")

        let reopened = makeModel(baseURL: baseURL)
        reopened.syncComposerDraft(toSessionId: nil, projectId: "project", taskId: nil, agentId: "agent")
        #expect(reopened.composerDraft.text.isEmpty)
        #expect(reopened.composerAttachments == writer.composerAttachments)
        #expect(reopened.composerQuotes == writer.composerQuotes)
        reopened.clearActiveComposerDraft()

        let afterClearing = makeModel(baseURL: baseURL)
        afterClearing.syncComposerDraft(toSessionId: nil, projectId: "project", taskId: nil, agentId: "agent")
        #expect(afterClearing.composerAttachments.isEmpty)
        #expect(afterClearing.composerQuotes.isEmpty)
    }

    @Test func composerFocusRequestsAreConsumedOnceAndCancelledOnContextSwitch() {
        let model = makeModel(baseURL: URL(string: "http://localhost:9")!)
        model.requestComposerFocus()
        let request = model.composerFocusRequestToken
        #expect(model.consumeComposerFocusRequest(request))
        #expect(!model.consumeComposerFocusRequest(request))

        model.requestComposerFocus()
        let pendingRequest = model.composerFocusRequestToken
        model.disconnectCurrentSession()
        #expect(!model.consumeComposerFocusRequest(pendingRequest))
    }

    @Test func projectDraftSurvivesAgentBootstrapAndProjectSwitching() throws {
        let baseURL = try #require(URL(string: "https://draft-\(UUID().uuidString).invalid"))
        let first = makeModel(baseURL: baseURL)
        first.syncComposerDraft(toSessionId: nil, projectId: "one", taskId: nil, agentId: nil)
        first.composerDraft.text = "Draft before the agent loads"

        let reopened = makeModel(baseURL: baseURL)
        reopened.syncComposerDraft(toSessionId: nil, projectId: "one", taskId: nil, agentId: "agent")
        #expect(reopened.composerDraft.text == "Draft before the agent loads")
        reopened.syncComposerDraft(toSessionId: nil, projectId: "two", taskId: nil, agentId: "agent")
        #expect(reopened.composerDraft.text.isEmpty)
        reopened.composerDraft.text = "Another project"
        reopened.syncComposerDraft(toSessionId: nil, projectId: "one", taskId: nil, agentId: "agent")
        #expect(reopened.composerDraft.text == "Draft before the agent loads")
        reopened.clearActiveComposerDraft()
        reopened.syncComposerDraft(toSessionId: nil, projectId: "two", taskId: nil, agentId: "agent")
        #expect(reopened.composerDraft.text == "Another project")
        reopened.clearActiveComposerDraft()
    }

    @Test func selectingTranscriptTextBeforeTheComposerIsBoundKeepsItOnce() throws {
        let baseURL = try #require(URL(string: "https://draft-\(UUID().uuidString).invalid"))
        let model = makeModel(baseURL: baseURL)
        model.composerDraft.text = "Existing draft"
        model.addTextSelectionToComposer("Selected transcript")
        model.syncComposerDraft(toSessionId: nil, projectId: "project", taskId: nil, agentId: "agent")
        #expect(model.composerDraft.text == "Existing draft\nSelected transcript")
        model.clearActiveComposerDraft()
    }

    @Test func fullScreenExpansionRequiresFocusAndCollapsePreservesTheDraft() {
        let model = makeModel(baseURL: URL(string: "http://localhost:9")!)
        model.composerDraft.text = "Keep this draft"
        model.expandMobileComposerFullscreen()
        #expect(!model.isMobileComposerFullscreen)

        model.updateMobileComposerExpansion(true)
        model.expandMobileComposerFullscreen()
        #expect(model.isMobileComposerExpanded)
        #expect(model.isMobileComposerFullscreen)

        let previousReset = model.composerFocusResetToken
        model.dismissComposerFocus()
        #expect(!model.isMobileComposerExpanded)
        #expect(!model.isMobileComposerFullscreen)
        #expect(model.composerFocusResetToken == previousReset + 1)
        #expect(model.composerDraft.text == "Keep this draft")

        model.updateMobileComposerExpansion(true)
        #expect(model.isMobileComposerExpanded)
        #expect(!model.isMobileComposerFullscreen)
    }

    private func makeModel(baseURL: URL) -> ChatScreenViewModel {
        ChatScreenViewModel(
            apiClient: SloppyAPIClient(baseURL: baseURL),
            cacheStore: ClientCacheStore(path: ":memory:"),
            settings: ClientSettings(),
            connectionMonitor: ConnectionMonitor(baseURL: baseURL),
            responseNotificationScheduler: MobileComposerNotifications(),
            onOpenSettings: { _ in }
        )
    }
}

@MainActor
private final class MobileComposerNotifications: AgentResponseNotificationScheduling {
    func prepareAuthorization() async {}
    func schedule(_ notification: AgentResponseCompletionNotification) async {}
}
