#if os(macOS)
import AppKit
import Foundation
import SloppyClientCore
import Testing
import SloppyUITestSupport
@testable import SloppyClient

@Suite("Workspace browser connection", .serialized, .appKitIsolation)
@MainActor
struct WorkspaceBrowserSessionTests {
    @Test(.appKitUI) func pollsExecutesAndReturnsPageAndScreenshot() async throws {
        let site = try BrowserHTTPFixture()
        let url = try await site.start()
        let probe = BrowserBridgeProbe(url: url.absoluteString)
        BrowserBridgeURLProtocol.install { request, body in
            let data = await probe.respond(path: request.url?.path ?? "", token: request.value(forHTTPHeaderField: "Authorization"), body: body)
            return (200, data)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BrowserBridgeURLProtocol.self]
        let api = SloppyAPIClient(baseURL: try #require(URL(string: "https://browser-test.invalid")),
                                  authToken: "browser-test-token", session: URLSession(configuration: config))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 750),
                              styleMask: [.titled], backing: .buffered, defer: false)
        var browser: WorkspaceBrowserSession?
        var presentations = 0
        browser = WorkspaceBrowserSession(apiClient: api, agentID: "agent", sessionID: "session") {
            presentations += 1
            window.contentView = browser?.viewModel.browserRuntime?.webView
        }
        let active = try #require(browser)
        try site.allowHTTP(in: active.viewModel)
        active.start()
        defer {
            active.stop()
            window.orderOut(nil)
            browser = nil
            BrowserBridgeURLProtocol.install(nil)
        }
        for _ in 0..<600 {
            if await probe.results.count == 7 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let results = await probe.results
        #expect(results.count == 7)
        #expect(results.filter { $0.commandId != "evaluate-error" }.allSatisfy { $0.error == nil && $0.binding.bridgeId == active.binding.bridgeId })
        #expect(results.last?.data?.visibleText.contains("Verified: Sloppy") == true)
        #expect(results.first { $0.commandId == "evaluate" }?.data?.evaluation?.value == .object(["price": .number(120), "available": .bool(true)]))
        #expect(results.first { $0.commandId == "evaluate-null" }?.data?.evaluation?.value == .null)
        #expect(results.first { $0.commandId == "evaluate-error" }?.error?.contains("flight failed") == true)
        let screenshot = try #require(results.last?.imageBase64.flatMap { Data(base64Encoded: $0) })
        #expect(screenshot.starts(with: [137, 80, 78, 71]))
        #expect(presentations == 7)
        #expect(await probe.usedExpectedToken)
        let previousPage = active.viewModel
        #expect(previousPage.automationUses == 1)
        let newPage = WorkspaceWebViewModel()
        try site.allowHTTP(in: newPage)
        active.viewModel = newPage
        #expect(previousPage.automationUses == 0)
        #expect(newPage.automationUses == 1)
        active.stop()
        for _ in 0..<100 {
            if await probe.didDisconnect { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await probe.didDisconnect)
        await active.stopAndWait()
        #expect(newPage.automationUses == 0)
        withExtendedLifetime(site) {}
    }

    @Test func reconnectsAfterBridgeFailuresWithoutResendingCommands() async throws {
        let probe = BrowserBridgeRecoveryProbe()
        BrowserBridgeURLProtocol.install { request, body in
            await probe.respond(path: request.url?.path ?? "", body: body)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BrowserBridgeURLProtocol.self]
        let session = URLSession(configuration: config)
        let api = SloppyAPIClient(baseURL: try #require(URL(string: "https://browser-test.invalid")), session: session)
        let page = WorkspaceWebViewModel()
        let browser = WorkspaceBrowserSession(apiClient: api, agentID: "agent", sessionID: "session", viewModel: page) {}
        defer {
            browser.stop()
            session.invalidateAndCancel()
            BrowserBridgeURLProtocol.install(nil)
        }

        browser.start()
        for _ in 0..<240 {
            if await probe.polls >= 4 { break }
            try await Task.sleep(for: .milliseconds(50))
        }

        #expect(await probe.polls >= 4)
        #expect(await probe.completionIDs == ["before-reconnect", "after-reconnect"])
        let registrations = await probe.registrations
        #expect(registrations.count == 4)
        #expect(registrations.allSatisfy {
            $0.bridgeId == browser.binding.bridgeId && $0.sessionId == browser.binding.sessionId && $0.agentId == browser.binding.agentId
        })
        #expect(browser.viewModel === page)
        #expect(page.automationUses == 1)
        await browser.stopAndWait()
        #expect(await probe.disconnects == 1)
        #expect(page.automationUses == 0)
    }
}

private actor BrowserBridgeProbe {
    var results: [WorkspaceBrowserCompletion] = []
    var usedExpectedToken = true
    var didDisconnect = false
    private var sent = 0
    private let url: String

    init(url: String) { self.url = url }

    func respond(path: String, token: String?, body: Data) -> Data {
        usedExpectedToken = usedExpectedToken && token == "Bearer browser-test-token"
        if path.hasSuffix("/poll") {
            let commands: [[String: Any]] = [
                ["id": "open", "name": "open", "input": ["url": url]],
                ["id": "type", "name": "type", "input": ["selector": "#name", "text": "Sloppy"]],
                ["id": "click", "name": "click", "input": ["selector": "#check"]],
                ["id": "evaluate", "name": "evaluate", "input": ["expression": "Promise.resolve({ price: 120, available: true })"]],
                ["id": "evaluate-null", "name": "evaluate", "input": ["expression": "undefined"]],
                ["id": "evaluate-error", "name": "evaluate", "input": ["expression": "(() => { throw new Error('flight failed'); })()"]],
                ["id": "screenshot", "name": "screenshot", "input": [:]],
            ]
            let next = sent < commands.count ? [commands[sent]] : []
            sent += 1
            return (try? JSONSerialization.data(withJSONObject: ["commands": next])) ?? Data()
        }
        if path.hasSuffix("/disconnect") { didDisconnect = true }
        if path.hasSuffix("/complete"), let result = try? JSONDecoder().decode(WorkspaceBrowserCompletion.self, from: body) {
            results.append(result)
        }
        return Data("{}".utf8)
    }
}

private actor BrowserBridgeRecoveryProbe {
    private(set) var registrations: [WorkspaceBrowserBinding] = []
    private(set) var completionIDs: [String] = []
    private(set) var disconnects = 0
    private(set) var polls = 0

    func respond(path: String, body: Data) -> (Int, Data) {
        let empty = Data("{}".utf8)
        switch path {
        case "/v1/workspace-browser/register":
            guard let binding = try? JSONDecoder().decode(WorkspaceBrowserBinding.self, from: body) else { return (400, empty) }
            registrations.append(binding)
            return (registrations.count == 1 ? 503 : 200, empty)
        case "/v1/workspace-browser/poll":
            polls += 1
            switch polls {
            case 1: return (404, Data(#"{"error":"browser_binding_unavailable"}"#.utf8))
            case 2: return (200, Data(#"{"commands":[{"id":"before-reconnect","name":"devices","input":{}}]}"#.utf8))
            case 3: return (200, Data(#"{"commands":[{"id":"after-reconnect","name":"devices","input":{}}]}"#.utf8))
            default: return (200, Data(#"{"commands":[]}"#.utf8))
            }
        case "/v1/workspace-browser/complete":
            guard let result = try? JSONDecoder().decode(WorkspaceBrowserCompletion.self, from: body) else { return (400, empty) }
            completionIDs.append(result.commandId)
            return (result.commandId == "before-reconnect" ? 503 : 200, empty)
        case "/v1/workspace-browser/disconnect":
            disconnects += 1
            return (200, empty)
        default:
            return (404, empty)
        }
    }
}

private final class BrowserBridgeURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest, Data) async -> (Int, Data)
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: Handler?

    static func install(_ handler: Handler?) { lock.withLock { self.handler = handler } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let handler = Self.lock.withLock { Self.handler }
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(contentsOf: buffer.prefix(count))
            }
            stream.close()
        }
        let requestBody = body
        Task { @Sendable [self, handler, requestBody] in
            guard let handler, let url = request.url else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            let (status, data) = await handler(request, requestBody)
            guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"]) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() {}
}
#endif
