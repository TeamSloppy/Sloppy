import Foundation
import PluginSDK
import Protocols
import Testing
@testable import sloppy

@Suite("Pull request automation")
struct PullRequestAutomationTests {
    @Test func pollKeepsLinkedChatAndUsesUpdatedReviewRulesWithoutReplay() async throws {
        let service = CoreService(config: .test)
        let root = await service.workspaceRootURL
        let provider = FixturePullRequestSource()
        await service.registerSourceControlProvider(provider)
        do {
            let agent = try await service.createAgent(.init(id: "pr-agent", displayName: "PR Agent", role: "Test"))
            let project = try await service.createProject(.init(
                id: "pr-project", name: "PR Project", repoPath: root.path, sourceControlProviderId: provider.id
            )).project
            let existing = try await service.createAgentSession(
                agentID: agent.id, request: .init(title: "Current PR", separateChat: true, projectId: project.id)
            )
            let links = CodeReviewSessionStore(url: root.appendingPathComponent("code-review-sessions.json"))
            try links.link(provider.reference, session: existing)
            let initialRules = "Check API compatibility."
            let updatedRules = "Check migration coverage."
            var settings = PullRequestAutomationSettings(
                enabled: true, agentId: agent.id, account: "me", kinds: [.reviewRequested, .feedbackReceived],
                reviewInstructions: initialRules
            )
            _ = try await service.configurePullRequestAutomation(projectID: project.id, settings: settings)
            await service.runPullRequestAutomations(now: Date().addingTimeInterval(60))
            settings.reviewInstructions = updatedRules
            _ = try await service.configurePullRequestAutomation(projectID: project.id, settings: settings)
            await service.runPullRequestAutomations(now: Date().addingTimeInterval(180))
            await service.runPullRequestAutomations(now: Date().addingTimeInterval(300))
            let status = try await service.pullRequestAutomationStatus(projectID: project.id)
            #expect(status?.latestSession?.sessionId == existing.id)
            #expect(status?.pendingEvents == 0)
            #expect(status?.lastError == nil)
            let detail = try await service.getAgentSession(agentID: agent.id, sessionID: existing.id)
            let prompts = detail.events.compactMap(\.message)
                .filter { $0.userId == "pull-request-automation" }
                .map { $0.segments.compactMap(\.text).joined() }
            #expect(prompts.count == 2)
            let feedback = try #require(prompts.first { $0.contains("Automation event: comment-1") })
            #expect(feedback.contains(initialRules))
            #expect(feedback.contains("Please add a test"))
            let review = try #require(prompts.first { $0.contains("Automation event: review-1") })
            #expect(review.contains(updatedRules))
            #expect(!review.contains(initialRules))
            #expect(review.contains("Leave review and reply drafts in this chat for approval"))
        } catch {
            await service.shutdownChannelPlugins()
            try? FileManager.default.removeItem(at: root)
            throw error
        }
        await service.shutdownChannelPlugins()
        try? FileManager.default.removeItem(at: root)
    }

    @Test func reviewRulesRoundTripThroughSettingsAPI() async throws {
        let service = CoreService(config: .test, persistenceBuilder: InMemoryCorePersistenceBuilder())
        let root = await service.workspaceRootURL
        defer { try? FileManager.default.removeItem(at: root) }
        let project = try await service.createProject(.init(id: "pr-rules", name: "PR Rules")).project
        let router = CoreRouter(service: service)
        let path = "/v1/projects/\(project.id)/pr-automation"
        var settings = PullRequestAutomationSettings(enabled: false, agentId: "", account: "me", kinds: [.reviewRequested])

        let initial = await router.handle(method: "PUT", path: path, body: try JSONEncoder().encode(settings))
        #expect(initial.status == 200)
        #expect(try JSONDecoder().decode(PullRequestAutomationStatus.self, from: initial.body).settings.reviewInstructions == nil)

        settings.reviewInstructions = "  Check migrations.\nCheck public APIs.\n"
        let saved = await router.handle(method: "PUT", path: path, body: try JSONEncoder().encode(settings))
        #expect(saved.status == 200)
        settings.reviewInstructions = nil
        let olderClientSave = await router.handle(method: "PUT", path: path, body: try JSONEncoder().encode(settings))
        #expect(olderClientSave.status == 200)

        settings.reviewInstructions = String(repeating: "a", count: PullRequestAutomationSettings.reviewInstructionsLimit + 1)
        let rejected = await router.handle(method: "PUT", path: path, body: try JSONEncoder().encode(settings))
        #expect(rejected.status == 400)
        let loaded = await router.handle(method: "GET", path: path, body: nil)
        #expect(try JSONDecoder().decode(PullRequestAutomationStatus.self, from: loaded.body).settings.reviewInstructions == "Check migrations.\nCheck public APIs.")

        settings.reviewInstructions = " \n "
        let cleared = await router.handle(method: "PUT", path: path, body: try JSONEncoder().encode(settings))
        #expect(cleared.status == 200)
        #expect(try JSONDecoder().decode(PullRequestAutomationStatus.self, from: cleared.body).settings.reviewInstructions == nil)
        await service.shutdownChannelPlugins()
    }

    @Test func githubRejectsIssueNoiseAndCollapsesRedelivery() throws {
        let raw = """
        {"action":"created","repository":{"full_name":"Team/Repo"},"sender":{"login":"reviewer"},
         "issue":{"number":45,"title":"Fix","html_url":"https://github.com/team/repo/pull/45",
         "state":"open","user":{"login":"me"},"pull_request":{}},
         "comment":{"id":27,"body":"Please add a test","user":{"login":"reviewer"}}}
        """
        let payload = try JSONDecoder().decode(GitHubPullRequestEvents.self, from: Data(raw.utf8))
        let settings = PullRequestAutomationSettings(
            enabled: true, agentId: "agent", account: "me", kinds: [.feedbackReceived], githubRepository: "team/repo"
        )
        let event = try #require(payload.event(type: "issue_comment", deliveryID: "one", settings: settings))
        let redelivery = payload.event(type: "issue_comment", deliveryID: "two", settings: settings)
        #expect(event == redelivery)
        #expect(event.review.reviewId == "github:Team/Repo#45")
        #expect(event.comment?.id == "github-issue-comment-27")
        #expect(payload.event(type: "issues", deliveryID: "one", settings: settings) == nil)
    }

    @Test func githubReviewsReadyAuthoredPullRequestsOncePerRevision() throws {
        let settings = PullRequestAutomationSettings(
            enabled: true, agentId: "agent", account: "ME", kinds: [.authoredReady], githubRepository: "team/repo"
        )
        let opened = try githubPullRequest(action: "opened", author: "me")
        let ready = try githubPullRequest(action: "ready_for_review", author: "me")
        let draft = try githubPullRequest(action: "opened", author: "me", draft: true)
        let other = try githubPullRequest(action: "opened", author: "someone-else")
        let update = try githubPullRequest(action: "synchronize", author: "me")
        let event = try #require(opened.event(type: "pull_request", deliveryID: "opened", settings: settings))
        #expect(event.kind == .authoredReady)
        #expect(event.revision == "revision-1")
        #expect(ready.event(type: "pull_request", deliveryID: "ready", settings: settings) == event)
        #expect(draft.event(type: "pull_request", deliveryID: "draft", settings: settings) == nil)
        #expect(other.event(type: "pull_request", deliveryID: "other", settings: settings) == nil)
        #expect(update.event(type: "pull_request", deliveryID: "push", settings: settings) == nil)
    }

    @Test func githubReviewRequestIsIndependentOfAuthoredPullRequests() throws {
        let settings = PullRequestAutomationSettings(
            enabled: true, agentId: "agent", account: "me", kinds: [.reviewRequested], githubRepository: "team/repo"
        )
        let own = try githubPullRequest(action: "opened", author: "me")
        let requested = try githubPullRequest(action: "review_requested", author: "other", reviewer: "me")
        let unrelated = try githubPullRequest(action: "review_requested", author: "other", reviewer: "another")
        let event = requested.event(type: "pull_request", deliveryID: "request", settings: settings)
        #expect(event?.kind == .reviewRequested)
        #expect(own.event(type: "pull_request", deliveryID: "opened", settings: settings) == nil)
        #expect(unrelated.event(type: "pull_request", deliveryID: "other", settings: settings) == nil)
    }

    private func githubPullRequest(
        action: String, author: String, reviewer: String = "other", draft: Bool = false
    ) throws -> GitHubPullRequestEvents {
        let json = """
        {"action":"\(action)","repository":{"full_name":"team/repo"},"sender":{"login":"other"},
         "pull_request":{"number":45,"title":"Fix","html_url":"https://github.com/team/repo/pull/45",
         "state":"open","user":{"login":"\(author)"},"head":{"sha":"revision-1"},"draft":\(draft)},
         "requested_reviewer":{"login":"\(reviewer)"}}
        """
        return try JSONDecoder().decode(GitHubPullRequestEvents.self, from: Data(json.utf8))
    }
}

private struct FixturePullRequestSource: SourceControlPullRequestProvider {
    let id = "fixture-source"
    let capabilities: Set<SourceControlCapability> = [.pullRequestEvents, .pullRequestContext]
    let reference = CodeReviewReference(providerId: "fixture-review", reviewId: "45", repository: "repo")

    func pollPullRequestEvents(_ query: PullRequestEventQuery) async throws -> PullRequestEventPage {
        var events: [PullRequestEvent] = [.init(
            id: "comment-1", kind: .feedbackReceived, review: reference, title: "Fix",
            url: "https://example.test/pr/45", comment: .init(id: "1", body: "Please add a test")
        )]
        if query.cursor != nil {
            events.append(.init(id: "review-1", kind: .reviewRequested, review: reference, title: "Fix",
                                url: "https://example.test/pr/45"))
        }
        return .init(events: events, nextCursor: .string("cursor"))
    }

    func getPullRequestContext(_ request: PullRequestContextRequest) async throws -> CodeReviewDetail {
        .init(item: .init(id: reference.reviewId, providerId: reference.providerId, providerName: "Fixture",
                         repository: reference.repository, title: "Fix", url: "https://example.test/pr/45"))
    }
}
