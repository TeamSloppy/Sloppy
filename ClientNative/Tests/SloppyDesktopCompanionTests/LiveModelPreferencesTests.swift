import Foundation
import SloppyClientCore
import SwiftUI
import Testing
@testable import SloppyDesktopCompanion

@MainActor
struct LiveModelPreferencesTests {
    private let terra = ChatModelOption(id: "openai-oauth:gpt-6.1-terra", title: "GPT-6.1 Terra",
                                       capabilities: ["tools", "reasoning"])
    private let claude = ChatModelOption(id: "claude-code:sonnet", title: "Sonnet", capabilities: ["tools"])
    private let gemini = ChatModelOption(id: "gemini:example", title: "Gemini", capabilities: ["reasoning"])
    private let suite = "LiveModelTests." + UUID().uuidString

    private func preferences(_ defaults: UserDefaults, scope: String = "instance.account.agent") -> LiveModelPreferences {
        let result = LiveModelPreferences(defaults: defaults)
        result.reset(scope: scope)
        return result
    }

    @Test func terraIsSuggestedOnlyWhenAvailableAndAppliesOnlyToLive() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = preferences(defaults)
        prefs.apply([claude, terra, gemini])
        #expect(prefs.selectedID == terra.id && prefs.reasoning == .low)
        #expect(!prefs.ready && prefs.route(forLive: true) == nil)
        #expect(prefs.save())
        #expect(prefs.route(forLive: true) == LiveModelRoute(model: terra.id, effort: "low"))
        #expect(prefs.route(forLive: false) == .agent)
        let reopened = preferences(defaults)
        reopened.apply([terra])
        #expect(reopened.ready && reopened.reasoning == .low)
        reopened.beginLoading()
        #expect(!reopened.ready && reopened.route(forLive: true) == nil)
        reopened.failed(URLError(.notConnectedToInternet))
        #expect(!reopened.ready && reopened.loadError != nil)
    }

    @Test func withoutGPTUserChoosesProviderAndReasoningFollowsCapabilities() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = preferences(defaults)
        prefs.apply([claude, gemini, gemini])
        #expect(prefs.options == [claude, gemini] && !prefs.canSave && !prefs.save())
        prefs.select(gemini.id)
        prefs.reasoning = .medium
        #expect(prefs.save())
        #expect(prefs.route(forLive: true) == .init(model: gemini.id, effort: "medium"))
        prefs.select(claude.id)
        #expect(!prefs.supportsEffort)
        #expect(prefs.save())
        #expect(prefs.route(forLive: true) == .init(model: claude.id, effort: nil))
        prefs.apply([terra, claude])
        #expect(prefs.ready && prefs.selectedID == claude.id)
        prefs.apply([terra])
        #expect(prefs.missingSelection && !prefs.canSave && prefs.route(forLive: true) == nil)
        prefs.select(ChatModelSelection.automaticJEVId)
        #expect(prefs.save())
        #expect(prefs.route(forLive: true) == .agent)
        prefs.apply([])
        #expect(prefs.ready && prefs.followsAgent)
    }

    @Test func selectionsAreScopedAndEmptyCatalogNeverSelectsAProvider() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = preferences(defaults)
        prefs.apply([gemini])
        prefs.select(gemini.id)
        #expect(prefs.save())
        for scope in ["other.account.agent", "instance.other.agent", "instance.account.other"] {
            prefs.reset(scope: scope)
            prefs.apply([gemini])
            #expect(!prefs.ready && prefs.selectedID.isEmpty)
        }
        prefs.apply([])
        #expect(prefs.options.isEmpty && !prefs.canSave)
        prefs.select(terra.id)
        #expect(!prefs.save())
    }

    @Test func firstRunDoesNotListenBeforeModelChoice() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = DesktopCompanionModel(defaults: defaults)
        model.isConnected = true
        model.liveModels.reset(scope: "local")
        model.liveModels.apply([terra, gemini, claude])
        model.beginLive()
        model.startLiveMicrophone()
        #expect(!model.liveVoice.enabled && model.needsLiveModel)
        model.draft = "Test"
        #expect(!model.canPerformComposerAction)
        if let file = ProcessInfo.processInfo.environment["SLOPPY_MODEL_PICKER_PREVIEW"] {
            let view = LiveModelPicker(model: model, onboarding: true)
                .padding(18).frame(width: 436)
                .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 22))
                .foregroundStyle(.white).environment(\.colorScheme, .dark)
            let host = NSHostingView(rootView: view)
            host.frame = CGRect(origin: .zero, size: host.fittingSize)
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: file))
        }
        model.confirmLiveModel(startListening: false)
        #expect(!model.liveVoice.enabled && !model.needsLiveModel && model.canPerformComposerAction)
    }
}

private final class LiveRoutingProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        do {
            let url = try #require(request.url)
            let live = url.path.hasSuffix("/sessions/live/messages")
            var body = request.httpBody ?? Data()
            if body.isEmpty, let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    guard count > 0 else { break }
                    body.append(buffer, count: count)
                }
            }
            let payload = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            guard request.httpMethod == "POST", payload["acknowledgeAfterPersistence"] as? Bool == true,
                  payload["selectedModel"] as? String == (live ? "openai-oauth:gpt-6.1-terra" : nil),
                  payload["reasoningEffort"] as? String == (live ? "low" : nil),
                  (payload["clientMessageId"] != nil) == live else { throw URLError(.badServerResponse) }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let summary = ChatSessionSummary(id: "a", agentId: "demo", title: "Test", messageCount: 1)
            let data = try encoder.encode(["summary": summary])
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
}

extension LiveModelPreferencesTests {
    @Test func wirePayloadHasOverrideOnlyInLive() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LiveRoutingProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let url = try #require(URL(string: "https://live.invalid"))
        let client = SloppyAPIClient(baseURL: url, session: session, authSessionStore: AuthSessionStore(persistence: .memory))
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = preferences(defaults)
        prefs.apply([terra])
        try #require(prefs.save())
        for live in [true, false] {
            let route = try #require(prefs.route(forLive: live))
            try await route.submit(using: client, agentID: "demo", sessionID: live ? "live" : "regular",
                                   content: "Demo", attachments: [], clientMessageID: live ? UUID().uuidString : nil)
        }
    }
}
