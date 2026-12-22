import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import CryptoExtras
import Testing
@testable import sloppy

@Suite
struct ChatGPTPlanOAuthTests {
    @Test
    func dynamicAndReturningAuthorizationUsePKCE() throws {
        let arguments = (
            host: "urn:uuid:6ba7b814-9dad-11d1-80b4-00c04fd430c8",
            redirect: "http://127.0.0.1:1455/auth/callback",
            verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        )

        for clientID in [nil, "oaiapp_fixture"] as [String?] {
            let url = ChatGPTPlanOAuthService.authorizationURL(clientID: clientID, hostID: arguments.host,
                redirectURI: arguments.redirect, state: "state", nonce: "nonce", verifier: arguments.verifier)
            let fields = query(url)
            #expect(fields["client_id"] == (clientID ?? "dynamic_agent_client"))
            #expect(fields["agent_name_hint"] == (clientID == nil ? "Sloppy" : nil))
            #expect(fields["ext_agent_host_id"] == arguments.host)
            #expect(fields["redirect_uri"] == arguments.redirect)
            #expect(fields["state"] == "state" && fields["nonce"] == "nonce")
            #expect(fields["resource"] == "https://api.openai.com/v1")
            #expect(fields["code_challenge"] == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
            #expect(fields["code_challenge_method"] == "S256")
        }
    }

    @Test
    func loopbackBindsStateAndPersistsTheIssuedRegistration() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let fixture = try OpenAIFixture()
        let service = ChatGPTPlanOAuthService(workspaceRootURL: root, transport: { try await fixture.respond(to: $0) })
        let first = try await service.start {}
        let auth = query(first.authorizationURL)
        let redirect = try #require(auth["redirect_uri"])
        let state = try #require(auth["state"])
        let nonce = try #require(auth["nonce"])
        await fixture.setNonce(nonce)

        let wrong = try await callback(redirect, query: ["state": "unrelated", "error": "access_denied"])
        #expect(wrong == 400)
        let waiting = await service.status()
        #expect(waiting.phase == .waiting)

        let accepted = try await callback(redirect, query: [
            "state": state, "code": "fixture+code/=", "client_id": "oaiapp_fixture"
        ])
        #expect(accepted == 200)
        let status = await service.status()
        #expect(status.phase == .connected)
        #expect(status.email == "fixture@example.com")
        #expect(status.models.map(\.id) == ["openai-chatgpt:visible"])
        #expect(service.currentAccessToken() == "fixture-access")
        let credentialPath = service.directory.appendingPathComponent("credentials.json").path
        let permissions = try FileManager.default.attributesOfItem(atPath: credentialPath)[.posixPermissions] as? NSNumber
        #expect(permissions?.intValue == 0o600)

        try await service.disconnect()
        #expect(service.currentAccessToken() == nil)
        #expect(await fixture.revoked)
        let returning = try await service.start {}
        let returningAuth = query(returning.authorizationURL)
        #expect(returningAuth["client_id"] == "oaiapp_fixture")
        #expect(returningAuth["ext_agent_host_id"] == auth["ext_agent_host_id"])
        #expect(returningAuth["state"] != state)
        try await service.disconnect()
    }

    private func query(_ url: URL) -> [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    private func callback(_ uri: String, query: [String: String]) async throws -> Int {
        var url = try #require(URLComponents(string: uri))
        url.queryItems = query.map { .init(name: $0.key, value: $0.value) }
        let (_, response) = try await URLSession.shared.data(from: #require(url.url))
        return try #require((response as? HTTPURLResponse)?.statusCode)
    }
}

private actor OpenAIFixture {
    private let key: _RSA.Signing.PrivateKey
    private var nonce = ""
    private(set) var revoked = false

    init() throws {
        key = try _RSA.Signing.PrivateKey(keySize: .bits2048)
    }

    func setNonce(_ nonce: String) { self.nonce = nonce }

    func respond(to request: URLRequest) throws -> (Data, URLResponse) {
        let url = try #require(request.url)
        let data: Data
        switch url.path {
        case "/api/accounts/oauth/token":
            let body = try #require(request.httpBody)
            let form = try #require(URLComponents(string: "?" + String(decoding: body, as: UTF8.self))?.queryItems)
            let fields = Dictionary(uniqueKeysWithValues: form.map { ($0.name, $0.value ?? "") })
            #expect(fields["client_id"] == "oaiapp_fixture")
            #expect(fields["resource"] == "https://api.openai.com/v1")
            #expect(fields["code"] == "fixture+code/=")
            let jwt = try makeIDToken()
            data = try JSONSerialization.data(withJSONObject: [
                "access_token": "fixture-access", "refresh_token": "fixture-refresh", "id_token": jwt,
                "expires_in": 3600, "token_type": "Bearer", "scope": "openid chatgpt.tokens.use.direct"
            ])
        case "/.well-known/jwks.json":
            let rsa = try key.publicKey.getKeyPrimitives()
            data = try JSONSerialization.data(withJSONObject: ["keys": [
                ["kid": "fixture", "use": "sig", "kty": "RSA", "alg": "RS256",
                 "n": ChatGPTPlanOAuthService.base64URL(rsa.modulus),
                 "e": ChatGPTPlanOAuthService.base64URL(rsa.publicExponent)]
            ]])
        case "/v1/models":
            #expect(url.host == "api.openai.com")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-access")
            data = Data(#"{"models":[{"slug":"visible","display_name":"Visible","visibility":"list"},{"slug":"hidden","display_name":"Hidden","visibility":"hidden"}]}"#.utf8)
        case "/api/accounts/oauth/revoke":
            revoked = true
            data = Data()
        default:
            throw URLError(.unsupportedURL)
        }
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        return (data, response)
    }

    private func makeIDToken() throws -> String {
        let header = Data(#"{"alg":"RS256","kid":"fixture"}"#.utf8)
        let payload = try JSONSerialization.data(withJSONObject: [
            "iss": "https://auth.openai.com", "aud": "oaiapp_fixture", "nonce": nonce,
            "sub": "fixture-subject", "email": "fixture@example.com", "email_verified": true,
            "exp": Int(Date().addingTimeInterval(3600).timeIntervalSince1970)
        ])
        let input = ChatGPTPlanOAuthService.base64URL(header) + "." + ChatGPTPlanOAuthService.base64URL(payload)
        let signature = try key.signature(for: Data(input.utf8), padding: .insecurePKCS1v1_5)
        return input + "." + ChatGPTPlanOAuthService.base64URL(signature.rawRepresentation)
    }
}
