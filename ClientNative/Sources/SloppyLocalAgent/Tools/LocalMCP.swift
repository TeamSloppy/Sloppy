import Foundation

/// Only user-configured servers are eligible. Configuration and bearer tokens live in
/// the device keychain and never enter the agent's prompt, synced catalog or model arguments.
public struct LocalMCPServer: Identifiable, Codable, Sendable {
    public let id: UUID
    public let name: String
    public let endpoint: URL
    fileprivate let bearer: String

    public init(name: String, endpoint: String, bearer: String) throws {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.count <= 64,
              let url = URL(string: endpoint), url.scheme?.lowercased() == "https",
              url.host?.isEmpty == false, url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              bearer.rangeOfCharacter(from: .newlines) == nil else { throw LocalToolError.invalidURL }
        self.id = UUID()
        self.name = cleaned
        self.endpoint = url
        self.bearer = bearer.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public enum LocalMCP {
    private static let vault = DeviceSecrets(service: "team.sloppy.local-agent.mcp")

    private static func key(_ agent: UUID, _ account: UUID?) -> String {
        (account?.uuidString ?? "device") + "." + agent.uuidString
    }

    public static func servers(agent: UUID, account: UUID?) throws -> [LocalMCPServer] {
        guard let data = try vault.read(key(agent, account)) else { return [] }
        return try JSONDecoder().decode([LocalMCPServer].self, from: data)
    }

    public static func save(_ servers: [LocalMCPServer], agent: UUID, account: UUID?) throws {
        if servers.isEmpty {
            try vault.remove(key(agent, account))
        } else {
            try vault.write(key(agent, account), data: JSONEncoder().encode(servers))
        }
    }

    public static func run(
        _ call: LocalDeviceCall, agent: UUID, account: UUID?, approve: LocalToolEnvironment.Approval
    ) async throws -> LocalValue {
        let servers = try servers(agent: agent, account: account)
        if call.name == "mcp.list_servers" {
            return .array(servers.map { .object(["name": .string($0.name), "id": .string($0.id.uuidString)]) })
        }
        let id = try call.id("server")
        guard let server = servers.first(where: { $0.id == id }) else { throw LocalToolError.missing }
        let method: String
        var parameters: [String: LocalValue] = [:]
        switch call.name {
        case "mcp.list_tools": method = "tools/list"
        case "mcp.list_resources": method = "resources/list"
        case "mcp.read_resource":
            method = "resources/read"
            parameters["uri"] = .string(try call.string("uri"))
        case "mcp.list_prompts": method = "prompts/list"
        case "mcp.call_tool", "mcp.get_prompt":
            method = call.name == "mcp.call_tool" ? "tools/call" : "prompts/get"
            parameters["name"] = .string(try call.string("name"))
            let arguments = call.arguments["arguments"]?.asString ?? "{}"
            guard arguments.utf8.count <= 24_000, let value = try? JSONDecoder().decode(LocalValue.self, from: Data(arguments.utf8)),
                  value.asObject != nil else { throw LocalToolError.invalid }
            parameters["arguments"] = value
        default: throw LocalToolError.unavailable
        }
        let json = JSONEncoder()
        json.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let preview = String(decoding: try json.encode(parameters), as: UTF8.self)
        let detail = "\(server.endpoint.absoluteString)\n\(method)\n\(preview)\n\nThe result will be shared with ChatGPT."
        guard await approve(.init("Use \(server.name)?", detail, action: "Send request")) else { throw LocalToolError.denied }
        try Task.checkCancellation()
        return try await MCPExchange(server: server).perform(method, parameters: parameters)
    }
}

private final class NoMCPRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) { completionHandler(nil) }
}

/// Each approved action has its own short-lived Streamable HTTP session. No server-initiated
/// requests are executed, and failed mutations are never retried automatically.
struct MCPExchange: Sendable {
    let server: LocalMCPServer

    func perform(_ method: String, parameters: [String: LocalValue], configuration: URLSessionConfiguration = .ephemeral) async throws -> LocalValue {
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 45
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        let session = URLSession(configuration: configuration, delegate: NoMCPRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var sessionID: String?
        var version = "2025-06-18"

        func request(_ verb: String) -> URLRequest {
            var request = URLRequest(url: server.endpoint)
            request.httpMethod = verb
            request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id")
            request.setValue(version, forHTTPHeaderField: "MCP-Protocol-Version")
            if !server.bearer.isEmpty {
                request.setValue("Bearer " + server.bearer, forHTTPHeaderField: "Authorization")
            }
            return request
        }

        func post(_ method: String, id: Int?, params: [String: LocalValue]) async throws -> LocalValue {
            var payload: [String: LocalValue] = [
                "jsonrpc": .string("2.0"), "method": .string(method), "params": .object(params)
            ]
            if let id { payload["id"] = .number(Double(id)) }
            var outgoing = request("POST")
            outgoing.httpBody = try JSONEncoder().encode(payload)
            let (bytes, response) = try await session.bytes(for: outgoing)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw LocalToolError.invalidResponse
            }
            if method == "initialize" { sessionID = http.value(forHTTPHeaderField: "Mcp-Session-Id") }
            guard let id else { return .null }
            var data = Data()
            if response.mimeType == "text/event-stream" {
                var total = 0
                for try await line in bytes.lines {
                    total += line.utf8.count
                    guard total < 1_000_000 else { throw LocalToolError.tooLarge }
                    guard line.hasPrefix("data:") else { continue }
                    let message = Data(line.dropFirst(5).utf8)
                    if let result = try Self.result(message, id: id) { return result }
                }
            } else {
                for try await byte in bytes {
                    guard data.count < 1_000_000 else { throw LocalToolError.tooLarge }
                    data.append(byte)
                }
                if let result = try Self.result(data, id: id) { return result }
            }
            throw LocalToolError.invalidResponse
        }
        let handshake = try await post("initialize", id: 1, params: [
            "protocolVersion": .string(version), "capabilities": .object([:]),
            "clientInfo": .object(["name": .string("sloppy-mobile"), "version": .string("1")])
        ])
        guard let negotiated = handshake.asObject?["protocolVersion"]?.asString,
              ["2025-03-26", "2025-06-18", "2025-11-25"].contains(negotiated) else { throw LocalToolError.invalidResponse }
        version = negotiated
        _ = try await post("notifications/initialized", id: nil, params: [:])
        let value = try await post(method, id: 2, params: parameters)
        if sessionID != nil { _ = try? await session.bytes(for: request("DELETE")) }
        let encoded = try JSONEncoder().encode(value)
        if encoded.count > 30_000 {
            return .object(["truncated": .bool(true), "preview": .string(String(decoding: encoded.prefix(30_000), as: UTF8.self))])
        }
        return value
    }

    static func result(_ data: Data, id: Int) throws -> LocalValue? {
        let value = try JSONDecoder().decode(LocalValue.self, from: data)
        guard let body = value.asObject, body["jsonrpc"] == .string("2.0"), body["id"] == .number(Double(id)),
              body["method"] == nil else { return nil }
        guard let result = body["result"], body["error"] == nil,
              result.asObject?["isError"] != .bool(true) else { throw LocalToolError.operationFailed }
        return result
    }
}
