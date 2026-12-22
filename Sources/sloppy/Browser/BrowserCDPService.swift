import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Protocols

enum BrowserCDPError: Error, LocalizedError, Sendable, Equatable {
    case disabled
    case executableMissing
    case launchFailed(String)
    case startupTimedOut
    case noPage
    case pageNotFound
    case selectorNotFound(String)
    case invalidEndpoint(String)
    case cdpFailed(String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .disabled:
            return "Browser automation is disabled in runtime config."
        case .executableMissing:
            return "Browser executable path is empty."
        case .launchFailed(let message):
            return "Failed to launch browser: \(message)"
        case .startupTimedOut:
            return "Browser did not expose a DevTools port before startup timeout."
        case .noPage:
            return "No browser page is available."
        case .pageNotFound:
            return "Browser page not found."
        case .selectorNotFound(let selector):
            return "Selector not found: \(selector)"
        case .invalidEndpoint(let endpoint):
            return "Invalid browser CDP endpoint: \(endpoint)"
        case .cdpFailed(let message):
            return "Browser CDP command failed: \(message)"
        case .invalidResponse:
            return "Browser returned an invalid response."
        }
    }

    var code: String {
        switch self {
        case .disabled:
            return "browser_disabled"
        case .executableMissing:
            return "browser_executable_missing"
        case .launchFailed:
            return "browser_launch_failed"
        case .startupTimedOut:
            return "browser_startup_timed_out"
        case .noPage:
            return "browser_no_page"
        case .pageNotFound:
            return "browser_page_not_found"
        case .selectorNotFound:
            return "browser_selector_not_found"
        case .invalidEndpoint:
            return "browser_invalid_endpoint"
        case .cdpFailed:
            return "browser_cdp_failed"
        case .invalidResponse:
            return "browser_invalid_response"
        }
    }
}

struct BrowserPageSnapshot: Sendable, Equatable {
    var pageId: String
    var url: String
    var title: String
}

struct BrowserLaunchResult: @unchecked Sendable {
    var process: Process
    var port: Int
    var profilePath: String
}

struct BrowserCDPEndpoint: Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        case http(baseURL: URL)
        case webSocket(url: URL)
    }

    var kind: Kind

    var displayURL: URL {
        switch kind {
        case .http(let baseURL):
            return baseURL
        case .webSocket(let url):
            return url
        }
    }

    var httpBaseURL: URL {
        switch kind {
        case .http(let baseURL):
            return baseURL
        case .webSocket(let url):
            var components = URLComponents()
            components.scheme = url.scheme == "wss" ? "https" : "http"
            components.host = url.host
            components.port = url.port
            return components.url ?? url
        }
    }

    var webSocketURL: URL? {
        switch kind {
        case .http:
            return nil
        case .webSocket(let url):
            return url
        }
    }

    var port: Int {
        let url = displayURL
        return url.port ?? (url.scheme == "https" || url.scheme == "wss" ? 443 : 80)
    }

    static func parse(_ rawValue: String) throws -> BrowserCDPEndpoint {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw BrowserCDPError.invalidEndpoint(rawValue)
        }

        let withScheme: String
        if trimmed.contains("://") {
            withScheme = trimmed
        } else {
            withScheme = "http://\(trimmed)"
        }

        guard let rawURL = URL(string: withScheme),
              let rawScheme = rawURL.scheme?.lowercased(),
              let host = rawURL.host,
              !host.isEmpty
        else {
            throw BrowserCDPError.invalidEndpoint(rawValue)
        }

        switch rawScheme {
        case "http", "https":
            var components = URLComponents()
            components.scheme = rawScheme
            components.host = host
            components.port = rawURL.port
            guard let baseURL = components.url else {
                throw BrowserCDPError.invalidEndpoint(rawValue)
            }
            return BrowserCDPEndpoint(kind: .http(baseURL: baseURL))
        case "ws", "wss":
            return BrowserCDPEndpoint(kind: .webSocket(url: rawURL))
        default:
            throw BrowserCDPError.invalidEndpoint(rawValue)
        }
    }
}

protocol BrowserProcessLaunching: Sendable {
    func launch(config: CoreConfig.Browser, profileURL: URL) async throws -> BrowserLaunchResult
}

protocol BrowserCDPTransport: Sendable {
    func newPage(endpoint: BrowserCDPEndpoint, url: String) async throws -> BrowserPageSnapshot
    func command(pageID: String, method: String, params: JSONValue) async throws -> JSONValue
    func close(pageID: String) async
}

struct ChromiumProcessLauncher: BrowserProcessLaunching {
    func launch(config: CoreConfig.Browser, profileURL: URL) async throws -> BrowserLaunchResult {
        let executable = config.executablePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !executable.isEmpty else {
            throw BrowserCDPError.executableMissing
        }

        try FileManager.default.createDirectory(at: profileURL, withIntermediateDirectories: true)
        let activePortURL = profileURL.appendingPathComponent("DevToolsActivePort")
        try? FileManager.default.removeItem(at: activePortURL)

        let process = Process()
        var arguments = [
            "--remote-debugging-port=0",
            "--user-data-dir=\(profileURL.path)",
            "--no-first-run",
            "--no-default-browser-check",
        ]
        if config.headless {
            arguments.append("--headless=new")
        }
        arguments.append(contentsOf: config.additionalArguments.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        arguments.append("about:blank")

        if executable.hasPrefix("/") || executable.hasPrefix("./") || executable.hasPrefix("../") {
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = [executable] + arguments
        }
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.environment = childProcessEnvironment()

        do {
            try PlatformProcess.run(process)
        } catch {
            throw BrowserCDPError.launchFailed(error.localizedDescription)
        }

        let timeoutNs = UInt64(max(500, config.startupTimeoutMs)) * 1_000_000
        let startedAt = DispatchTime.now().uptimeNanoseconds
        while DispatchTime.now().uptimeNanoseconds - startedAt < timeoutNs {
            if !process.isRunning {
                throw BrowserCDPError.launchFailed("process exited with code \(process.terminationStatus)")
            }
            if let port = readDevToolsPort(at: activePortURL) {
                return BrowserLaunchResult(process: process, port: port, profilePath: profileURL.path)
            }
            try await Task.sleep(for: .milliseconds(100))
        }

        if process.isRunning {
            process.terminate()
        }
        throw BrowserCDPError.startupTimedOut
    }

    private func readDevToolsPort(at url: URL) -> Int? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            return nil
        }
        return text
            .split(whereSeparator: \.isNewline)
            .first
            .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }
}

actor URLSessionBrowserCDPTransport: BrowserCDPTransport {
    private var clients: [String: CDPWebSocketClient] = [:]

    func newPage(endpoint: BrowserCDPEndpoint, url: String) async throws -> BrowserPageSnapshot {
        if let webSocketURL = endpoint.webSocketURL {
            return try await newPage(webSocketURL: webSocketURL, url: url)
        }

        let encodedURL = url.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "about:blank"
        var components = URLComponents(url: endpoint.httpBaseURL.appendingPathComponent("json/new"), resolvingAgainstBaseURL: false)
        components?.percentEncodedQuery = encodedURL
        guard let requestURL = components?.url else {
            throw BrowserCDPError.invalidResponse
        }
        var request = URLRequest(url: requestURL)
        request.httpMethod = "PUT"
        let (data, response) = try await SloppyURLSessionFactory.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw BrowserCDPError.cdpFailed("new page returned HTTP \(http.statusCode)")
        }
        let target = try JSONDecoder().decode(DevToolsTarget.self, from: data)
        guard let ws = target.webSocketDebuggerURL, let wsURL = URL(string: ws) else {
            throw BrowserCDPError.invalidResponse
        }
        let client = CDPWebSocketClient(url: wsURL)
        try await client.connect()
        clients[target.id] = client
        let info = try await pageInfo(pageID: target.id, client: client)
        return BrowserPageSnapshot(pageId: target.id, url: info.url, title: info.title)
    }

    private func newPage(webSocketURL: URL, url: String) async throws -> BrowserPageSnapshot {
        if webSocketURL.path.contains("/devtools/page/") {
            return try await connectPage(webSocketURL: webSocketURL, url: url)
        }

        let browserClient = CDPWebSocketClient(url: webSocketURL)
        try await browserClient.connect()
        defer {
            Task {
                await browserClient.close()
            }
        }

        let response = try await browserClient.send(
            method: "Target.createTarget",
            params: .object(["url": .string(url)])
        )
        guard let targetID = response.asObject?["result"]?.asObject?["targetId"]?.asString,
              let pageURL = pageWebSocketURL(from: webSocketURL, targetID: targetID)
        else {
            throw BrowserCDPError.invalidResponse
        }
        return try await connectPage(webSocketURL: pageURL, url: nil)
    }

    private func connectPage(webSocketURL: URL, url: String?) async throws -> BrowserPageSnapshot {
        let targetID = webSocketURL.lastPathComponent
        guard !targetID.isEmpty else {
            throw BrowserCDPError.invalidResponse
        }

        let client = CDPWebSocketClient(url: webSocketURL)
        try await client.connect()
        clients[targetID] = client

        if let url, url != "about:blank" {
            _ = try await client.send(method: "Page.navigate", params: .object(["url": .string(url)]))
        }
        let info = try await pageInfo(pageID: targetID, client: client)
        return BrowserPageSnapshot(pageId: targetID, url: info.url, title: info.title)
    }

    private func pageWebSocketURL(from browserURL: URL, targetID: String) -> URL? {
        var components = URLComponents(url: browserURL, resolvingAgainstBaseURL: false)
        let pathComponents = browserURL.pathComponents.filter { $0 != "/" }
        guard pathComponents.count >= 2 else {
            return nil
        }

        var prefix = pathComponents
        prefix.removeLast(2)
        prefix.append(contentsOf: ["page", targetID])
        components?.path = "/" + prefix.joined(separator: "/")
        components?.query = nil
        components?.fragment = nil
        return components?.url
    }

    func command(pageID: String, method: String, params: JSONValue) async throws -> JSONValue {
        guard let client = client(pageID: pageID) else {
            throw BrowserCDPError.pageNotFound
        }
        return try await client.send(method: method, params: params)
    }

    func close(pageID: String) async {
        let client = clients.removeValue(forKey: pageID)
        await client?.close()
    }

    private func client(pageID: String) -> CDPWebSocketClient? {
        clients[pageID]
    }

    private func pageInfo(pageID: String, client: CDPWebSocketClient) async throws -> BrowserPageSnapshot {
        let expression = "({ url: location.href, title: document.title })"
        let result = try await client.send(
            method: "Runtime.evaluate",
            params: .object([
                "expression": .string(expression),
                "returnByValue": .bool(true),
            ])
        )
        let value = result.asObject?["result"]?.asObject?["result"]?.asObject?["value"]?.asObject ?? [:]
        return BrowserPageSnapshot(
            pageId: pageID,
            url: value["url"]?.asString ?? "",
            title: value["title"]?.asString ?? ""
        )
    }
}

public actor BrowserCDPService {
    nonisolated let workspaceBridge = WorkspaceBrowserBridgeService()
    private struct BrowserSession {
        var id: String
        var sessionID: String
        var process: Process?
        var endpoint: BrowserCDPEndpoint
        var port: Int
        var profilePath: String
        var pages: [String: BrowserPageSnapshot]
    }

    private var config: CoreConfig.Browser
    private var workspaceRootURL: URL
    private let launcher: any BrowserProcessLaunching
    private let transport: any BrowserCDPTransport
    private var sessionsByAgentSession: [String: BrowserSession] = [:]

    init(
        config: CoreConfig.Browser = CoreConfig.Browser(),
        workspaceRootURL: URL,
        launcher: any BrowserProcessLaunching = ChromiumProcessLauncher(),
        transport: any BrowserCDPTransport = URLSessionBrowserCDPTransport()
    ) {
        self.config = config
        self.workspaceRootURL = workspaceRootURL
        self.launcher = launcher
        self.transport = transport
    }

    func updateConfig(_ config: CoreConfig.Browser, workspaceRootURL: URL) async {
        self.config = config
        self.workspaceRootURL = workspaceRootURL
        if !config.enabled {
            closeCDPSessions()
        }
    }

    func open(sessionID: String, url: String?) async throws -> JSONValue {
        if await workspaceBridge.isAssigned(sessionID: sessionID) {
            return try await workspaceBridge.run(sessionID: sessionID, name: "open", input: .object(["url": .string(url ?? "about:blank")]))
        }
        let session = try await ensureSession(sessionID: sessionID)
        let page = try await transport.newPage(endpoint: session.endpoint, url: normalizedURL(url))
        var updated = session
        updated.pages[page.pageId] = page
        sessionsByAgentSession[sessionID] = updated
        return sessionPayload(updated, activePage: page)
    }

    func navigate(sessionID: String, pageID: String?, url: String) async throws -> JSONValue {
        if await workspaceBridge.isAssigned(sessionID: sessionID) {
            return try await workspaceBridge.run(sessionID: sessionID, name: "navigate", input: .object(["url": .string(url), "pageId": pageID.map(JSONValue.string) ?? .null]))
        }
        let pageID = try resolvePageID(sessionID: sessionID, pageID: pageID)
        _ = try await transport.command(
            pageID: pageID,
            method: "Page.navigate",
            params: .object(["url": .string(url)])
        )
        let page = try await pageInfo(pageID: pageID)
        updatePage(sessionID: sessionID, page: page)
        return pagePayload(page)
    }

    func evaluate(sessionID: String, pageID: String?, expression: String) async throws -> JSONValue {
        guard !expression.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              expression.utf8.count <= 65536 else {
            throw BrowserCDPError.cdpFailed("Expression must contain JavaScript and be at most 64 KiB.")
        }
        if await workspaceBridge.isAssigned(sessionID: sessionID) {
            return try await workspaceBridge.run(sessionID: sessionID, name: "evaluate", input: .object([
                "expression": .string(expression), "pageId": pageID.map(JSONValue.string) ?? .null,
            ]))
        }
        let pageID = try resolvePageID(sessionID: sessionID, pageID: pageID)
        let response = try await evaluate(pageID: pageID, expression: """
        (async () => {
        let timer;
        try {
          const value = await Promise.race([
            (async () => (
        \(expression)
            ))(),
            new Promise((_, reject) => { timer = setTimeout(() => reject(new Error('evaluation_timed_out')), 10000); })
          ]);
          const json = JSON.stringify(value ?? null);
          if (json === undefined) throw new Error('evaluation_result_not_json');
          if (new TextEncoder().encode(json).length > 65536) throw new Error('evaluation_result_too_large');
          return '{"value":' + json + '}';
        } catch (error) {
          return JSON.stringify({ error: String(error?.message ?? error) });
        } finally { clearTimeout(timer); }
        })()
        """)
        guard let json = response.asObject?["result"]?.asObject?["result"]?.asObject?["value"]?.asString else {
            throw BrowserCDPError.invalidResponse
        }
        let envelope = try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
        if let error = envelope.asObject?["error"]?.asString { throw BrowserCDPError.cdpFailed(error) }
        guard let value = envelope.asObject?["value"] else { throw BrowserCDPError.invalidResponse }
        guard var page = try await read(sessionID: sessionID, pageID: pageID).asObject else {
            throw BrowserCDPError.invalidResponse
        }
        page["evaluation"] = .object(["value": value])
        return .object(page)
    }

    func click(sessionID: String, pageID: String?, selector: String) async throws -> JSONValue {
        if await workspaceBridge.isAssigned(sessionID: sessionID) {
            return try await workspaceBridge.run(sessionID: sessionID, name: "click", input: .object(["selector": .string(selector), "pageId": pageID.map(JSONValue.string) ?? .null]))
        }
        let pageID = try resolvePageID(sessionID: sessionID, pageID: pageID)
        let result = try await evaluate(pageID: pageID, expression: clickExpression(selector: selector))
        try throwIfSelectorMissing(result, selector: selector)
        let page = try await pageInfo(pageID: pageID)
        updatePage(sessionID: sessionID, page: page)
        return pagePayload(page, extra: ["selector": .string(selector)])
    }

    func type(sessionID: String, pageID: String?, selector: String, text: String) async throws -> JSONValue {
        if await workspaceBridge.isAssigned(sessionID: sessionID) {
            return try await workspaceBridge.run(sessionID: sessionID, name: "type", input: .object(["selector": .string(selector), "text": .string(text), "pageId": pageID.map(JSONValue.string) ?? .null]))
        }
        let pageID = try resolvePageID(sessionID: sessionID, pageID: pageID)
        let result = try await evaluate(pageID: pageID, expression: typeExpression(selector: selector, text: text))
        try throwIfSelectorMissing(result, selector: selector)
        let page = try await pageInfo(pageID: pageID)
        updatePage(sessionID: sessionID, page: page)
        return pagePayload(page, extra: ["selector": .string(selector)])
    }

    func read(sessionID: String, pageID: String?) async throws -> JSONValue {
        if await workspaceBridge.isAssigned(sessionID: sessionID) {
            return try await workspaceBridge.run(sessionID: sessionID, name: "read", input: .object(["pageId": pageID.map(JSONValue.string) ?? .null]))
        }
        let pageID = try resolvePageID(sessionID: sessionID, pageID: pageID)
        let result = try await evaluate(pageID: pageID, expression: """
        (() => {
          const selector = node => {
            if (node.id && document.querySelectorAll('#' + CSS.escape(node.id)).length === 1) return '#' + CSS.escape(node.id);
            const parts = [];
            for (let current = node; current && current.nodeType === 1; current = current.parentElement) {
              const tag = current.tagName.toLowerCase();
              const siblings = current.parentElement ? [...current.parentElement.children].filter(n => n.tagName === current.tagName) : [current];
              parts.unshift(tag + ':nth-of-type(' + (siblings.indexOf(current) + 1) + ')');
            }
            return parts.join(' > ');
          };
          const elements = [...document.querySelectorAll('a,button,input,textarea,select,[role="button"],[role="link"],[contenteditable="true"]')]
            .filter(node => node.getClientRects().length && getComputedStyle(node).visibility !== 'hidden')
            .slice(0, 150).map(node => ({
              selector: selector(node),
              role: node.getAttribute('role') || node.tagName.toLowerCase(),
              name: (node.getAttribute('aria-label') || node.labels?.[0]?.innerText || node.innerText || node.getAttribute('placeholder') || node.getAttribute('name') || '').trim().slice(0, 200),
              disabled: node.matches(':disabled') || node.getAttribute('aria-disabled') === 'true'
            }));
          return { url: location.href, title: document.title || '', visibleText: (document.body?.innerText || '').trim().slice(0, 12000), elements };
        })();
        """)
        guard var snapshot = result.asObject?["result"]?.asObject?["result"]?.asObject?["value"]?.asObject else {
            throw BrowserCDPError.invalidResponse
        }
        snapshot["pageId"] = .string(pageID)
        return .object(snapshot)
    }

    func scroll(sessionID: String, pageID: String?, selector: String?, x: Double, y: Double) async throws -> JSONValue {
        guard x.isFinite, y.isFinite else { throw BrowserCDPError.invalidResponse }
        if await workspaceBridge.isAssigned(sessionID: sessionID) {
            return try await workspaceBridge.run(sessionID: sessionID, name: "scroll", input: .object([
                "pageId": pageID.map(JSONValue.string) ?? .null, "selector": selector.map(JSONValue.string) ?? .null,
                "x": .number(x), "y": .number(y),
            ]))
        }
        let pageID = try resolvePageID(sessionID: sessionID, pageID: pageID)
        let expression: String
        if let selector {
            let encoded = String(decoding: try JSONEncoder().encode(selector), as: UTF8.self)
            expression = "(() => { const node = document.querySelector(\(encoded)); if (!node) throw new Error('selector_not_found'); node.scrollIntoView({block:'center'}); return true; })()"
        } else {
            expression = "window.scrollTo(\(x), \(y)); true"
        }
        _ = try await evaluate(pageID: pageID, expression: expression)
        return pagePayload(try await pageInfo(pageID: pageID))
    }

    func screenshot(sessionID: String, pageID: String?, outputPath: String?) async throws -> JSONValue {
        if await workspaceBridge.isAssigned(sessionID: sessionID) {
            let result = try await workspaceBridge.run(sessionID: sessionID, name: "screenshot", input: .object(["pageId": pageID.map(JSONValue.string) ?? .null]))
            guard var data = result.asObject,
                  let base64 = data.removeValue(forKey: "imageBase64")?.asString,
                  let image = Data(base64Encoded: base64), !image.isEmpty else { throw BrowserCDPError.invalidResponse }
            let outputURL = URL(fileURLWithPath: outputPath ?? FileManager.default.temporaryDirectory.appendingPathComponent("sloppy-browser-\(UUID().uuidString).png").path)
            try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try image.write(to: outputURL, options: .atomic)
            data["path"] = .string(outputURL.path)
            data["bytes"] = .number(Double(image.count))
            return .object(data)
        }
        let pageID = try resolvePageID(sessionID: sessionID, pageID: pageID)
        let response = try await transport.command(
            pageID: pageID,
            method: "Page.captureScreenshot",
            params: .object(["format": .string("png"), "fromSurface": .bool(true)])
        )
        guard let base64 = response.asObject?["result"]?.asObject?["data"]?.asString,
              let imageData = Data(base64Encoded: base64)
        else {
            throw BrowserCDPError.invalidResponse
        }
        let outputURL = URL(fileURLWithPath: outputPath?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? FileManager.default.temporaryDirectory
                .appendingPathComponent("sloppy-browser-\(UUID().uuidString.lowercased()).png")
                .path)
        try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try imageData.write(to: outputURL, options: .atomic)
        return .object([
            "pageId": .string(pageID),
            "path": .string(outputURL.path),
            "bytes": .number(Double(imageData.count)),
        ])
    }

    func status(sessionID: String) async -> JSONValue {
        if await workspaceBridge.isAssigned(sessionID: sessionID) {
            return await workspaceBridge.status(sessionID: sessionID)
        }
        guard let session = sessionsByAgentSession[sessionID] else {
            return .object(["running": .bool(false), "pages": .array([])])
        }
        return sessionPayload(session, activePage: session.pages.values.sorted { $0.pageId < $1.pageId }.first)
    }

    func close(sessionID: String, pageID: String?) async throws -> JSONValue {
        if await workspaceBridge.isAssigned(sessionID: sessionID) {
            return try await workspaceBridge.run(sessionID: sessionID, name: "close", input: .object(["pageId": pageID.map(JSONValue.string) ?? .null]))
        }
        guard var session = sessionsByAgentSession[sessionID] else {
            return .object(["running": .bool(false)])
        }
        if let pageID, !pageID.isEmpty {
            session.pages.removeValue(forKey: pageID)
            await transport.close(pageID: pageID)
            sessionsByAgentSession[sessionID] = session
            return sessionPayload(session, activePage: nil)
        }
        for pageID in session.pages.keys {
            await transport.close(pageID: pageID)
        }
        if session.process?.isRunning == true {
            session.process?.terminate()
        }
        sessionsByAgentSession.removeValue(forKey: sessionID)
        return .object(["running": .bool(false), "browserSessionId": .string(session.id)])
    }

    func cleanup(sessionID: String) async {
        if await workspaceBridge.isAssigned(sessionID: sessionID) {
            await workspaceBridge.cleanup(sessionID: sessionID)
            return
        }
        _ = try? await close(sessionID: sessionID, pageID: nil)
    }

    func shutdown() async {
        await workspaceBridge.shutdown()
        closeCDPSessions()
    }

    private func closeCDPSessions() {
        for (_, session) in sessionsByAgentSession {
            if session.process?.isRunning == true {
                session.process?.terminate()
            }
        }
        sessionsByAgentSession.removeAll()
    }

    private func ensureSession(sessionID: String) async throws -> BrowserSession {
        if let session = sessionsByAgentSession[sessionID], sessionIsRunning(session) {
            return session
        }
        guard config.enabled else {
            throw BrowserCDPError.disabled
        }

        if let externalEndpoint = try configuredEndpoint() {
            let session = BrowserSession(
                id: "browser-\(UUID().uuidString.lowercased())",
                sessionID: sessionID,
                process: nil,
                endpoint: externalEndpoint,
                port: externalEndpoint.port,
                profilePath: "",
                pages: [:]
            )
            sessionsByAgentSession[sessionID] = session
            return session
        }

        guard !config.executablePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw BrowserCDPError.executableMissing
        }
        let profileURL = resolvedProfileURL(config: config)
        let launch = try await launcher.launch(config: config, profileURL: profileURL)
        let endpoint = try BrowserCDPEndpoint.parse("http://127.0.0.1:\(launch.port)")
        let session = BrowserSession(
            id: "browser-\(UUID().uuidString.lowercased())",
            sessionID: sessionID,
            process: launch.process,
            endpoint: endpoint,
            port: launch.port,
            profilePath: launch.profilePath,
            pages: [:]
        )
        sessionsByAgentSession[sessionID] = session
        return session
    }

    private func configuredEndpoint() throws -> BrowserCDPEndpoint? {
        let rawEndpoint = config.cdpEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawEndpoint.isEmpty else {
            return nil
        }
        return try BrowserCDPEndpoint.parse(rawEndpoint)
    }

    private func sessionIsRunning(_ session: BrowserSession) -> Bool {
        session.process?.isRunning ?? true
    }

    private func resolvedProfileURL(config: CoreConfig.Browser) -> URL {
        let override = config.profilePath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !override.isEmpty {
            return resolvePath(override, base: workspaceRootURL)
        }
        let safeName = config.profileName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty ?? "default"
        return workspaceRootURL
            .appendingPathComponent(".browser-profiles", isDirectory: true)
            .appendingPathComponent(safeName, isDirectory: true)
    }

    private func resolvePath(_ raw: String, base: URL) -> URL {
        if raw == "~" || raw.hasPrefix("~/") {
            let home = FileManager.default.homeDirectoryForCurrentUser
            let suffix = raw == "~" ? "" : String(raw.dropFirst(2))
            return suffix.isEmpty ? home : home.appendingPathComponent(suffix)
        }
        if raw.hasPrefix("/") {
            return URL(fileURLWithPath: raw, isDirectory: true)
        }
        return base.appendingPathComponent(raw, isDirectory: true)
    }

    private func resolvePageID(sessionID: String, pageID: String?) throws -> String {
        guard let session = sessionsByAgentSession[sessionID] else {
            throw BrowserCDPError.noPage
        }
        if let pageID = pageID?.trimmingCharacters(in: .whitespacesAndNewlines), !pageID.isEmpty {
            guard session.pages[pageID] != nil else {
                throw BrowserCDPError.pageNotFound
            }
            return pageID
        }
        guard let first = session.pages.values.sorted(by: { $0.pageId < $1.pageId }).first else {
            throw BrowserCDPError.noPage
        }
        return first.pageId
    }

    private func pageInfo(pageID: String) async throws -> BrowserPageSnapshot {
        let result = try await evaluate(pageID: pageID, expression: "({ url: location.href, title: document.title })")
        let value = result.asObject?["result"]?.asObject?["result"]?.asObject?["value"]?.asObject ?? [:]
        return BrowserPageSnapshot(
            pageId: pageID,
            url: value["url"]?.asString ?? "",
            title: value["title"]?.asString ?? ""
        )
    }

    private func evaluate(pageID: String, expression: String) async throws -> JSONValue {
        let response = try await transport.command(
            pageID: pageID,
            method: "Runtime.evaluate",
            params: .object([
                "expression": .string(expression),
                "returnByValue": .bool(true),
                "awaitPromise": .bool(true),
            ])
        )
        if let exception = response.asObject?["result"]?.asObject?["exceptionDetails"] {
            throw BrowserCDPError.cdpFailed(String(describing: exception))
        }
        return response
    }

    private func updatePage(sessionID: String, page: BrowserPageSnapshot) {
        guard var session = sessionsByAgentSession[sessionID] else {
            return
        }
        session.pages[page.pageId] = page
        sessionsByAgentSession[sessionID] = session
    }

    private func throwIfSelectorMissing(_ response: JSONValue, selector: String) throws {
        let value = response.asObject?["result"]?.asObject?["result"]?.asObject?["value"]?.asObject
        if value?["ok"]?.asBool == false {
            throw BrowserCDPError.selectorNotFound(selector)
        }
    }

    private func normalizedURL(_ url: String?) -> String {
        let trimmed = url?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "about:blank" : trimmed
    }

    private func sessionPayload(_ session: BrowserSession, activePage: BrowserPageSnapshot?) -> JSONValue {
        .object([
            "browserSessionId": .string(session.id),
            "running": .bool(sessionIsRunning(session)),
            "pid": session.process.map { .number(Double($0.processIdentifier)) } ?? .null,
            "port": .number(Double(session.port)),
            "cdpEndpoint": .string(session.endpoint.displayURL.absoluteString),
            "profilePath": .string(session.profilePath),
            "pageId": activePage.map { .string($0.pageId) } ?? .null,
            "url": activePage.map { .string($0.url) } ?? .null,
            "title": activePage.map { .string($0.title) } ?? .null,
            "pages": .array(session.pages.values.sorted { $0.pageId < $1.pageId }.map { pagePayload($0) }),
        ])
    }

    private func pagePayload(_ page: BrowserPageSnapshot, extra: [String: JSONValue] = [:]) -> JSONValue {
        var payload = extra
        payload["pageId"] = .string(page.pageId)
        payload["url"] = .string(page.url)
        payload["title"] = .string(page.title)
        return .object(payload)
    }

    private func clickExpression(selector: String) -> String {
        """
        (() => {
          const el = document.querySelector(\(jsString(selector)));
          if (!el) return { ok: false };
          el.scrollIntoView({ block: "center", inline: "center" });
          const rect = el.getBoundingClientRect();
          const x = rect.left + rect.width / 2;
          const y = rect.top + rect.height / 2;
          const opts = { bubbles: true, cancelable: true, clientX: x, clientY: y, view: window };
          el.dispatchEvent(new MouseEvent("mouseover", opts));
          el.dispatchEvent(new MouseEvent("mousedown", opts));
          el.dispatchEvent(new MouseEvent("mouseup", opts));
          el.click();
          return { ok: true, x, y, url: location.href, title: document.title };
        })()
        """
    }

    private func typeExpression(selector: String, text: String) -> String {
        """
        (() => {
          const el = document.querySelector(\(jsString(selector)));
          if (!el) return { ok: false };
          el.focus();
          const value = \(jsString(text));
          if ("value" in el) {
            const start = typeof el.selectionStart === "number" ? el.selectionStart : el.value.length;
            const end = typeof el.selectionEnd === "number" ? el.selectionEnd : el.value.length;
            el.value = el.value.slice(0, start) + value + el.value.slice(end);
            const caret = start + value.length;
            if (typeof el.setSelectionRange === "function") el.setSelectionRange(caret, caret);
            el.dispatchEvent(new InputEvent("input", { bubbles: true, data: value, inputType: "insertText" }));
            el.dispatchEvent(new Event("change", { bubbles: true }));
          } else {
            document.execCommand("insertText", false, value);
          }
          return { ok: true, url: location.href, title: document.title };
        })()
        """
    }

    private func jsString(_ value: String) -> String {
        let data = (try? JSONEncoder().encode(value)) ?? Data("\"\"".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}

private struct DevToolsTarget: Decodable {
    var id: String
    var webSocketDebuggerURL: String?

    private enum CodingKeys: String, CodingKey {
        case id
        case webSocketDebuggerURL = "webSocketDebuggerUrl"
    }
}

private actor CDPWebSocketClient {
    private let url: URL
    private var task: URLSessionWebSocketTask?
    private var nextID = 1

    init(url: URL) {
        self.url = url
    }

    func connect() async throws {
        let task = URLSession.shared.webSocketTask(with: url)
        self.task = task
        task.resume()
    }

    func send(method: String, params: JSONValue) async throws -> JSONValue {
        guard let task else {
            throw BrowserCDPError.cdpFailed("websocket is not connected")
        }
        let id = nextID
        nextID += 1
        let payload: JSONValue = .object([
            "id": .number(Double(id)),
            "method": .string(method),
            "params": params,
        ])
        let data = try JSONEncoder().encode(payload)
        try await task.send(.string(String(decoding: data, as: UTF8.self)))

        while true {
            let message = try await task.receive()
            let text: String
            switch message {
            case .string(let value):
                text = value
            case .data(let data):
                text = String(decoding: data, as: UTF8.self)
            @unknown default:
                continue
            }
            guard let responseData = text.data(using: .utf8),
                  let response = try? JSONDecoder().decode(JSONValue.self, from: responseData),
                  response.asObject?["id"]?.asInt == id
            else {
                continue
            }
            if let error = response.asObject?["error"] {
                throw BrowserCDPError.cdpFailed(String(describing: error))
            }
            return response
        }
    }

    func close() {
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
