import Foundation
import Synchronization
import Testing
import WebKit
@testable import SloppyLocalAgent

/// Exercise the actual Sloppy loop, provider and SSE parser without real credentials or network.
private final class PlanFixture: URLProtocol, @unchecked Sendable {
    static let requests = Mutex<[Data]>([])
    static let nextField = Mutex<String?>(nil)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, url.absoluteString == "https://api.openai.com/v1/responses",
              request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-access",
              let response = HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/event-stream"]
              ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 8192)
            while true {
                let read = stream.read(&buffer, maxLength: 8192)
                if read <= 0 { break }
                body.append(contentsOf: buffer.prefix(read))
            }
        }
        let step = Self.requests.withLock { requests in
            requests.append(body)
            return requests.count
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        var events = [
            #"{"type":"response.output_text.delta","delta":"Hello"}"#,
            #"{"type":"response.output_text.delta","delta":" there"}"#,
            #"{"type":"response.completed","response":{"id":"fixture","status":"completed","usage":{"input_tokens":10,"output_tokens":2}}}"#
        ]
        if let payload = try? JSONSerialization.jsonObject(with: body) as? [String: Any], payload["tools"] != nil, step <= 2 {
            let ref = Self.nextField.withLock { $0 ?? "unknown" }
            let arguments = step == 1 ? "{}" : #"{"fields":[{"ref":"\#(ref)","value":"Tokyo"}]}"#
            let item: [String: Any] = [
                "type": "function_call", "namespace": "sloppy", "id": "fc_\(step)", "call_id": "call_\(step)",
                "name": step == 1 ? "browser_read" : "browser_fill", "arguments": arguments
            ]
            let event: [String: Any] = ["type": "response.output_item.done", "output_index": 0, "item": item]
            if let data = try? JSONSerialization.data(withJSONObject: event) {
                events = [String(decoding: data, as: UTF8.self),
                          #"{"type":"response.completed","response":{"id":"test_\#(step)","status":"completed"}}"#]
            }
        }
        for event in events {
            client?.urlProtocol(self, didLoad: Data("data: \(event)\n\n".utf8))
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite(.serialized)
struct PlanStreamingTests {
    @Test @MainActor
    func chatGPTToolLoopReadsAndFillsRealWebKitPage() async throws {
        PlanFixture.requests.withLock { $0.removeAll() }
        PlanFixture.nextField.withLock { $0 = nil }
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let page = WKWebView(frame: CGRect(x: 0, y: 0, width: 414, height: 840))
        let url = try #require(URL(string: "https://fixture.test/application"))
        page.loadHTMLString("<label>City<input name='city'></label>", baseURL: url)
        for _ in 0..<120 {
            if !page.isLoading && page.url == url { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let doc = LocalBrowserDocument(webView: page)
        let credentials = try JSONSerialization.data(withJSONObject: [
            "clientID": "fixture", "subject": "fixture-user", "accessToken": "fixture-access",
            "expiresAt": Date().addingTimeInterval(3600).timeIntervalSinceReferenceDate,
            "scopes": ["chatgpt.tokens.use.direct"],
            "models": [["id": "openai-chatgpt:fixture", "title": "Fixture", "capabilities": []]]
        ])
        let connection = LocalPlanConnection(service: .init(
            workspaceRootURL: root, secureStorage: .init(read: { _ in credentials }, write: { _, _ in }),
            transport: { _ in throw URLError(.unsupportedURL) }
        ))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PlanFixture.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let library = try LocalLibrary(directory: root)
        let agent = LocalProfile(name: "Travel")
        try await library.save(agent)
        let chat = try await library.newConversation(for: agent.id)
        let router = LocalToolRouter(
            library: library, profile: agent, catalog: try await library.catalog(),
            environment: .init(capabilities: [.browser, .skills], selectedSkill: "web-forms", perform: { call in
                let result = try await doc.run(call, expectedURL: url) { $0.detail.contains("Tokyo") }
                if let ref = result.asObject?["controls"]?.asArray?.first?.asObject?["ref"]?.asString {
                    PlanFixture.nextField.withLock { $0 = ref }
                }
                return result
            })
        )
        let modelID = "openai-chatgpt:fixture"
        let provider = try await connection.provider(for: modelID, session: session, tools: router.definitions())
        try await library.perform("Fill in Tokyo", in: chat) { turn in
            try await turn.run(provider: provider, modelID: modelID, tools: router) { _ in }
        }
        let bodies = PlanFixture.requests.withLock { $0 }
        try #require(bodies.count == 3)
        let first = try #require(JSONSerialization.jsonObject(with: bodies[0]) as? [String: Any])
        let namespace = (first["tools"] as? [[String: Any]])?.first
        let names = (namespace?["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
        #expect(names.contains("browser_fill") && !names.contains("memory_save"))
        #expect(String(decoding: bodies[1], as: UTF8.self).contains("City"))
        let value = try await page.evaluateJavaScript("document.querySelector('input').value") as? String
        #expect(value == "Tokyo")
        #expect(try await library.messages(in: chat).last?.text == "Hello there")
    }

    @Test
    func providerReceivesOnlyThisAgentsLatestMemoryAndCurrentConversation() async throws {
        PlanFixture.requests.withLock { $0.removeAll() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let modelID = "openai-chatgpt:fixture"
        let credentials = try JSONSerialization.data(withJSONObject: [
            "clientID": "fixture",
            "subject": "fixture-user",
            "accessToken": "fixture-access",
            "expiresAt": Date().addingTimeInterval(3600).timeIntervalSinceReferenceDate,
            "scopes": ["chatgpt.tokens.use.direct"],
            "models": [["id": modelID, "title": "Fixture", "capabilities": []]]
        ])
        let service = ChatGPTPlanOAuthService(
            workspaceRootURL: root, secureStorage: .init(read: { _ in credentials }, write: { _, _ in }),
            transport: { _ in throw URLError(.unsupportedURL) }
        )
        let connection = LocalPlanConnection(service: service)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PlanFixture.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let provider = try await connection.provider(for: modelID, session: session)
        let library = try LocalLibrary(directory: root)
        let profile = LocalProfile(name: "Travel", instructions: "Prefer short answers")
        let foreign = LocalProfile(name: "Other")
        try await library.save(profile)
        try await library.save(foreign)
        try await library.save(LocalNote(agentID: foreign.id, text: "Other note"))
        let note = LocalNote(agentID: profile.id, text: "Always take the train")
        try await library.save(note)
        let chat = try await library.newConversation(for: profile.id)
        let snapshots = Mutex<[String]>([])
        try await library.perform("Osaka", in: chat) { turn in
            try await turn.run(provider: provider, modelID: modelID) { value in
                snapshots.withLock { $0.append(value) }
            }
        }
        #expect(snapshots.withLock { $0.last } == "Hello there")
        #expect(try await library.messages(in: chat).last?.text == "Hello there")
        try await library.forget(note.id)
        try await library.perform("Kyoto", in: chat) { turn in
            try await turn.run(provider: provider, modelID: modelID) { _ in }
        }
        let bodies = PlanFixture.requests.withLock { $0 }
        try #require(bodies.count == 2)
        for data in bodies {
            let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(body["stream"] as? Bool == true)
            #expect(body["store"] as? Bool == false)
            #expect(body["model"] as? String == "fixture")
            let text = String(decoding: data, as: UTF8.self)
            #expect(text.contains("Prefer short answers"))
            #expect(!text.contains("Other note"))
            #expect(!text.contains("AdaScript"))
        }
        let first = String(decoding: bodies[0], as: UTF8.self)
        let second = String(decoding: bodies[1], as: UTF8.self)
        #expect(first.contains("Always take the train"))
        #expect(!second.contains("Always take the train"))
        #expect(second.contains("Osaka") && second.contains("Hello there") && second.contains("Kyoto"))
        #expect(second.components(separatedBy: "Kyoto").count == 2)
    }
}
