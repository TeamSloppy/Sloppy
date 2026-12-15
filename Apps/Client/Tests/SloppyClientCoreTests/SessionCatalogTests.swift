import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import SloppyClientCore

private final class CatalogProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let status: Int
        let body: String
        switch (url.host, url.path) {
        case ("current.invalid", "/v1/agent-sessions") where url.query == nil:
            status = 200
            body = Self.session("all")
        case ("private.invalid", "/v1/agent-sessions"):
            status = 403
            body = "{}"
        case ("legacy.invalid", "/v1/agent-sessions"):
            status = 404
            body = "{}"
        case ("legacy.invalid", "/v1/agents"):
            status = 200
            let agents = (1...6).map { #"{"id":"\#($0)","displayName":"Agent","role":"assistant"}"# }
            body = "[" + agents.joined(separator: ",") + "]"
        case ("legacy.invalid", "/v1/agents/2/sessions"):
            status = 500
            body = "{}"
        case ("legacy.invalid", _) where url.path.hasSuffix("/sessions"):
            status = 200
            body = Self.session(url.deletingLastPathComponent().lastPathComponent)
        default:
            status = 400
            body = "{}"
        }
        if let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    private static func session(_ agent: String) -> String {
        #"[{"id":"chat","agentId":"\#(agent)","title":"Test","messageCount":1,"updatedAt":"2026-10-27T10:01:00.123Z","kind":"chat"}]"#
    }
}

@Suite("Session catalog")
struct SessionCatalogTests {
    private func client(_ host: String) throws -> SloppyAPIClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CatalogProtocol.self]
        let url = try #require(URL(string: "https://\(host).invalid"))
        return SloppyAPIClient(baseURL: url, session: URLSession(configuration: config))
    }

    @Test func loadsUnfilteredCatalogFromAggregateRoute() async throws {
        let result = try await client("current").fetchSessionCatalog()
        #expect(result.sessions.map(\.agentId) == ["all"])
        #expect(result.failedAgents.isEmpty)
    }

    @Test func legacyFailureKeepsOtherAgentsIncludingLaterBatches() async throws {
        let result = try await client("legacy").fetchSessionCatalog()
        #expect(result.sessions.map(\.agentId).sorted() == ["1", "3", "4", "5", "6"])
        #expect(result.failedAgents == ["2"])
    }

    @Test func accessDeniedDoesNotTriggerFallback() async throws {
        do {
            _ = try await client("private").fetchSessionCatalog()
            Issue.record("Expected an authorization failure")
        } catch let error as APIError {
            #expect(error.statusCode == 403)
        }
    }

    @Test func decodesDatesWithAndWithoutFractionalSeconds() throws {
        let decoder = JSONDecoder.sloppyAPI()
        let json = #"["2026-10-27T10:01:00Z","2026-10-27T13:01:00.123+03:00"]"#
        let dates = try decoder.decode([Date].self, from: Data(json.utf8))
        #expect(abs(dates[1].timeIntervalSince(dates[0]) - 0.123) < 0.00001)
        #expect(throws: DecodingError.self) {
            try decoder.decode(Date.self, from: Data(#""invalid""#.utf8))
        }
    }
}
