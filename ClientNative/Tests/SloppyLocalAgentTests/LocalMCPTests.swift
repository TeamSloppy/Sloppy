import Foundation
import Synchronization
import Testing
@testable import SloppyLocalAgent

private final class MCPFixture: URLProtocol, @unchecked Sendable {
    static let history = Mutex<[String]>([])
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, url.absoluteString == "https://fixture.test/mcp",
              request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture" else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let step = Self.history.withLock { history -> Int in
            let sessionID = request.value(forHTTPHeaderField: "Mcp-Session-Id") ?? "-"
            history.append((request.httpMethod ?? "?") + " " + sessionID)
            return history.count
        }
        let json: String
        var headers = ["Content-Type": "application/json"]
        switch step {
        case 1:
            headers["Mcp-Session-Id"] = "test-session"
            json = #"{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-06-18","capabilities":{}}}"#
        case 2, 4: json = ""
        case 3:
            headers["Content-Type"] = "text/event-stream"
            json = """
            data: {"jsonrpc":"2.0","method":"notifications/message","params":{}}

            data: {"jsonrpc":"2.0","id":2,"result":{"tools":[{"name":"forecast"}]}}

            """
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        guard let response = HTTPURLResponse(url: url, statusCode: step == 2 ? 202 : 200,
                                             httpVersion: nil, headerFields: headers) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

struct LocalMCPTests {
    @Test
    func onlyUsesConfiguredHTTPSAddressAndNegotiatedSession() async throws {
        for address in ["http://fixture.test/mcp", "https://user:pass@fixture.test/mcp", "https://fixture.test/?key=x"] {
            #expect(throws: LocalToolError.invalidURL) { try LocalMCPServer(name: "MCP", endpoint: address, bearer: "") }
        }
        MCPFixture.history.withLock { $0 = [] }
        let server = try LocalMCPServer(name: "Fixture", endpoint: "https://fixture.test/mcp", bearer: "fixture")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MCPFixture.self]
        let reply = try await MCPExchange(server: server).perform("tools/list", parameters: [:], configuration: config)
        #expect(reply.asObject?["tools"]?.asArray?.first?.asObject?["name"] == .string("forecast"))
        let history = MCPFixture.history.withLock { $0 }
        #expect(history == ["POST -", "POST test-session", "POST test-session", "DELETE test-session"])
    }

    @Test
    func ignoresUnrelatedAndServerInitiatedRequestsAndRejectsToolErrors() throws {
        #expect(try MCPExchange.result(Data(#"{"jsonrpc":"2.0","id":7,"result":{}}"#.utf8), id: 2) == nil)
        #expect(try MCPExchange.result(Data(#"{"jsonrpc":"2.0","id":2,"method":"sampling/createMessage"}"#.utf8), id: 2) == nil)
        #expect(throws: LocalToolError.operationFailed) {
            _ = try MCPExchange.result(Data(#"{"jsonrpc":"2.0","id":2,"result":{"isError":true}}"#.utf8), id: 2)
        }
    }
}
