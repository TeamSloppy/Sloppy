import Foundation
import Testing
@testable import SloppyLocalAgent

@Suite
struct PlanConnectionTests {
    @Test
    func requestsDirectPlanAccessWithLoopbackAndProofKey() throws {
        let url = ChatGPTPlanOAuthService.authorizationURL(
            clientID: nil, hostID: "urn:uuid:" + UUID().uuidString,
            redirectURI: "http://127.0.0.1:23456/auth/callback",
            state: "state", nonce: "nonce", verifier: "verifier"
        )
        let params = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(url.host == "auth.openai.com")
        #expect(params.contains(.init(name: "client_id", value: "dynamic_agent_client")))
        #expect(params.contains(.init(name: "code_challenge_method", value: "S256")))
        #expect(params.contains(.init(name: "resource", value: "https://api.openai.com/v1")))
        #expect(params.first { $0.name == "scope" }?.value?.contains("chatgpt.tokens.use.direct") == true)
        #expect(!url.absoluteString.contains("verifier"))
    }
}
