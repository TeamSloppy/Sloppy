import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Crypto
import NIOCore
import Protocols

private final class ChatGPTPlanNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

actor ChatGPTPlanOAuthService {
    struct SecureStorage: Sendable {
        var read: @Sendable (_ name: String) throws -> Data?
        var write: @Sendable (_ name: String, _ data: Data) throws -> Void
    }

    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    static let providerID = "openai-chatgpt"
    static let modelPrefix = providerID + ":"
    static let resource = URL(string: "https://api.openai.com/v1")!
    static let usageURL = URL(string: "https://chatgpt.com/settings/usage")!
    static let issuer = "https://auth.openai.com"
    static let dynamicClientID = "dynamic_agent_client"
    static let planScope = "chatgpt.tokens.use.direct"
    static let callbackPath = "/auth/callback"
    static let loginDuration = 300

    struct Login: Codable, Sendable {
        let id: UUID
        let authorizationURL: URL
        let expiresIn: Int
    }

    struct Status: Codable, Sendable {
        enum Phase: String, Codable, Sendable {
            case waiting, connected, disconnected, failed
        }

        let phase: Phase
        let attemptID: UUID?
        let email: String?
        let models: [ProviderModelOption]
        let usageURL: URL
        let message: String?
    }

    private struct Credentials: Codable, Sendable {
        let clientID: String
        let subject: String
        let email: String?
        var accessToken: String?
        var refreshToken: String?
        var expiresAt: Date
        var scopes: [String]
        var models: [ProviderModelOption]
    }

    private struct Tokens: Decodable, Sendable {
        let accessToken: String
        let refreshToken: String?
        let idToken: String?
        let tokenType: String
        let expiresIn: TimeInterval
        let scope: String?
    }

    private struct Attempt {
        let id: UUID
        let state: String
        let verifier: String
        let nonce: String
        var listener: Channel?
        var redirectURI: String?
        var exchanging = false
    }

    enum Failure: LocalizedError {
        case inProgress, cancelled, callback, identity, permission, disconnected, emptyCatalog
        case upstream(Int)

        var errorDescription: String? {
            switch self {
            case .inProgress: "A ChatGPT sign-in is already in progress."
            case .cancelled: "ChatGPT sign-in was cancelled or expired."
            case .callback: "ChatGPT returned an invalid sign-in callback."
            case .identity: "Sloppy could not verify the ChatGPT account."
            case .permission: "Allow Sloppy to use your ChatGPT plan and try again."
            case .disconnected: "Connect your ChatGPT plan in Sloppy settings."
            case .emptyCatalog: "ChatGPT returned no models for this plan."
            case .upstream(let status): "OpenAI returned HTTP \(status). Reconnect your ChatGPT plan if the problem persists."
            }
        }
    }

    nonisolated let directory: URL
    private let secureStorage: SecureStorage?
    private let transport: Transport
    private var attempt: Attempt?
    private var timeout: Task<Void, Never>?
    private var lastAttemptID: UUID?
    private var lastError: String?
    private var refresh: Task<Void, Error>?
    private var disconnecting = false
    private var credentialVersion = UUID()

    init(workspaceRootURL: URL, secureStorage: SecureStorage? = nil, transport: Transport? = nil) {
        directory = Self.directory(workspaceRootURL)
        self.secureStorage = secureStorage
        if let transport {
            self.transport = transport
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 30
            configuration.timeoutIntervalForResource = 60
            let session = URLSession(configuration: configuration, delegate: ChatGPTPlanNoRedirect(), delegateQueue: nil)
            self.transport = { try await session.data(for: $0) }
        }
    }

    nonisolated static func directory(_ workspace: URL) -> URL {
        workspace.appendingPathComponent("auth/openai-chatgpt", isDirectory: true)
    }

    nonisolated static func models(workspaceRootURL: URL) -> [ProviderModelOption] {
        credentials(in: directory(workspaceRootURL))?.models ?? []
    }

    nonisolated func currentAccessToken() -> String? {
        guard let stored = storedCredentials(), stored.scopes.contains(Self.planScope) else { return nil }
        return stored.accessToken
    }

    private nonisolated func storedCredentials() -> Credentials? {
        guard let secureStorage else { return Self.credentials(in: directory) }
        guard let data = try? secureStorage.read("credentials.json") else { return nil }
        return try? JSONDecoder().decode(Credentials.self, from: data)
    }

    private nonisolated static func credentials(in directory: URL) -> Credentials? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("credentials.json")),
              let credentials = try? JSONDecoder().decode(Credentials.self, from: data) else { return nil }
        return credentials
    }

    func status() -> Status {
        let credentials = storedCredentials()
        let phase: Status.Phase
        if attempt != nil {
            phase = .waiting
        } else if lastError != nil {
            phase = .failed
        } else {
            phase = credentials?.accessToken == nil ? .disconnected : .connected
        }
        return .init(phase: phase, attemptID: attempt?.id ?? lastAttemptID, email: credentials?.email,
                     models: credentials?.models ?? [], usageURL: Self.usageURL, message: lastError)
    }

    func start(newAccount: Bool = false, onConnected: @escaping @Sendable () async -> Void) async throws -> Login {
        guard attempt == nil, !disconnecting else { throw Failure.inProgress }
        let hostID = try loadOrCreateHostID()
        let current = newAccount ? nil : storedCredentials()
        let id = UUID()
        let state = Self.randomValue()
        let verifier = Self.randomValue()
        let nonce = Self.randomValue()
        attempt = .init(id: id, state: state, verifier: verifier, nonce: nonce)
        lastError = nil

        do {
            let listener = try await ChatGPTPlanCallback.bind { [weak self] query in
                guard let self else { return nil }
                return await self.complete(id: id, query: query, registration: current, onConnected: onConnected)
            }
            guard attempt?.id == id else {
                listener.close(promise: nil)
                throw Failure.cancelled
            }
            guard let port = listener.localAddress?.port else {
                listener.close(promise: nil)
                throw Failure.callback
            }
            let redirectURI = "http://127.0.0.1:\(port)\(Self.callbackPath)"
            attempt?.listener = listener
            attempt?.redirectURI = redirectURI
            timeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.loginDuration))
                guard !Task.isCancelled else { return }
                await self?.finish(id: id, error: Failure.cancelled)
            }
            let authorizationURL = Self.authorizationURL(clientID: current?.clientID, hostID: hostID,
                redirectURI: redirectURI, state: state, nonce: nonce, verifier: verifier)
            return .init(id: id, authorizationURL: authorizationURL, expiresIn: Self.loginDuration)
        } catch {
            finish(id: id, error: error)
            throw error
        }
    }

    nonisolated static func authorizationURL(
        clientID: String?, hostID: String, redirectURI: String, state: String, nonce: String, verifier: String
    ) -> URL {
        var url = URLComponents(string: issuer + "/api/accounts/authorize")!
        url.queryItems = [
            .init(name: "client_id", value: clientID ?? dynamicClientID),
            .init(name: "ext_agent_host_id", value: hostID),
            .init(name: "redirect_uri", value: redirectURI),
            .init(name: "response_type", value: "code"),
            .init(name: "resource", value: resource.absoluteString),
            .init(name: "scope", value: "openid profile email offline_access resource.invoke " + planScope),
            .init(name: "state", value: state),
            .init(name: "nonce", value: nonce),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "code_challenge", value: base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))))
        ]
        if clientID == nil { url.queryItems?.append(.init(name: "agent_name_hint", value: "Sloppy")) }
        return url.url!
    }

    private func complete(
        id: UUID, query: [String: String], registration: Credentials?, onConnected: @Sendable () async -> Void
    ) async -> Bool? {
        guard let attempt, attempt.id == id, !attempt.exchanging, let redirectURI = attempt.redirectURI,
              query["state"] == attempt.state else { return nil }
        self.attempt?.exchanging = true
        do {
            guard query["error"] == nil else { throw Failure.permission }
            guard let code = query["code"], !code.isEmpty,
                  let clientID = query["client_id"] ?? registration?.clientID,
                  !clientID.isEmpty, clientID != Self.dynamicClientID,
                  registration == nil || registration?.clientID == clientID else { throw Failure.callback }
            let tokens = try await tokenRequest([
                "grant_type": "authorization_code", "client_id": clientID, "code": code,
                "code_verifier": attempt.verifier, "redirect_uri": redirectURI
            ])
            let scopes = try Self.grantedScopes(tokens, previous: [])
            guard let idToken = tokens.idToken else { throw Failure.identity }
            let jwks = try await request(URLRequest(url: URL(string: Self.issuer + "/.well-known/jwks.json")!))
            let identity = try ChatGPTPlanIdentity.verify(idToken, jwks: jwks, clientID: clientID, nonce: attempt.nonce)
            guard registration == nil || registration?.subject == identity.subject else { throw Failure.identity }
            let models = try await fetchModels(accessToken: tokens.accessToken)
            guard self.attempt?.id == id else { throw Failure.cancelled }
            let credentials = Credentials(clientID: clientID, subject: identity.subject, email: identity.email,
                accessToken: tokens.accessToken, refreshToken: tokens.refreshToken,
                expiresAt: Date().addingTimeInterval(tokens.expiresIn), scopes: scopes, models: models)
            try save(credentials)
            credentialVersion = UUID()
            refresh?.cancel()
            refresh = nil
            timeout?.cancel()
            await onConnected()
            guard self.attempt?.id == id else { return false }
            finish(id: id, error: nil)
            return true
        } catch {
            finish(id: id, error: error)
            return false
        }
    }

    func cancelLogin(id: UUID) {
        finish(id: id, error: Failure.cancelled)
    }

    func ensureValidToken(forceRefresh: Bool = false) async throws {
        guard !disconnecting else { throw Failure.disconnected }
        if let refresh { return try await refresh.value }
        guard let stored = storedCredentials(), stored.accessToken != nil,
              stored.scopes.contains(Self.planScope) else { throw Failure.disconnected }
        if !forceRefresh, stored.expiresAt.timeIntervalSinceNow > 60 { return }
        guard let refreshToken = stored.refreshToken else {
            if !forceRefresh, stored.expiresAt > Date() { return }
            throw Failure.disconnected
        }

        let version = credentialVersion
        let task = Task {
            defer { if credentialVersion == version { refresh = nil } }
            let tokens = try await tokenRequest([
                "grant_type": "refresh_token", "client_id": stored.clientID, "refresh_token": refreshToken
            ])
            guard credentialVersion == version else { throw Failure.cancelled }
            var updated = stored
            updated.scopes = try Self.grantedScopes(tokens, previous: stored.scopes)
            updated.accessToken = tokens.accessToken
            updated.refreshToken = tokens.refreshToken ?? stored.refreshToken
            updated.expiresAt = Date().addingTimeInterval(tokens.expiresIn)
            try save(updated)
        }
        refresh = task
        try await task.value
    }

    func disconnect() async throws {
        guard !disconnecting else { throw Failure.inProgress }
        disconnecting = true
        defer { disconnecting = false }
        if let id = attempt?.id { finish(id: id, error: nil) }
        // A refresh already in flight may have rotated the credential being revoked.
        if let refresh { try? await refresh.value }
        guard var stored = storedCredentials() else { return }

        lastError = nil
        if let token = stored.refreshToken {
            let url = URL(string: Self.issuer + "/api/accounts/oauth/revoke")!
            let revoke = Self.formRequest(url, [
                "token": token, "token_type_hint": "refresh_token", "client_id": stored.clientID
            ])
            do {
                _ = try await request(revoke)
            } catch {
                lastError = "Signed out of Sloppy. To confirm revocation, disconnect Sloppy in ChatGPT settings."
            }
        }
        stored.accessToken = nil
        stored.refreshToken = nil
        stored.expiresAt = .distantPast
        stored.scopes = []
        stored.models = []
        try save(stored)
        credentialVersion = UUID()
    }

    private func finish(id: UUID, error: (any Error)?) {
        guard let attempt, attempt.id == id else { return }
        attempt.listener?.close(promise: nil)
        self.attempt = nil
        timeout?.cancel()
        timeout = nil
        lastAttemptID = id
        lastError = error.map { ($0 as? Failure)?.errorDescription ?? "ChatGPT sign-in failed. Try connecting again." }
    }

    private func fetchModels(accessToken: String) async throws -> [ProviderModelOption] {
        struct Catalog: Decodable {
            struct Model: Decodable {
                let slug: String
                let displayName: String
                let visibility: String
            }
            let models: [Model]
        }

        var modelsRequest = URLRequest(url: Self.resource.appendingPathComponent("models"))
        modelsRequest.setValue("Bearer " + accessToken, forHTTPHeaderField: "Authorization")
        let data = try await request(modelsRequest)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        var seen = Set<String>()
        let models = try decoder.decode(Catalog.self, from: data).models
            .filter { $0.visibility == "list" && !$0.slug.isEmpty && seen.insert($0.slug).inserted }
            .map { ProviderModelOption(id: Self.modelPrefix + $0.slug, title: $0.displayName) }
        guard !models.isEmpty else { throw Failure.emptyCatalog }
        return models
    }

    private func tokenRequest(_ parameters: [String: String]) async throws -> Tokens {
        let url = URL(string: Self.issuer + "/api/accounts/oauth/token")!
        let form = parameters.merging(["resource": Self.resource.absoluteString]) { first, _ in first }
        let request = Self.formRequest(url, form)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let result = try decoder.decode(Tokens.self, from: await self.request(request))
        guard result.tokenType.lowercased() == "bearer", !result.accessToken.isEmpty,
              result.expiresIn.isFinite, result.expiresIn > 0 else { throw Failure.permission }
        return result
    }

    private static func formRequest(_ url: URL, _ form: [String: String]) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let pairs = form.map { key, value in
            key + "=" + (value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "")
        }
        request.httpBody = Data(pairs.joined(separator: "&").utf8)
        return request
    }

    private func request(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await transport(request)
        guard let http = response as? HTTPURLResponse else { throw Failure.upstream(0) }
        guard (200..<300).contains(http.statusCode) else { throw Failure.upstream(http.statusCode) }
        return data
    }

    private static func grantedScopes(_ tokens: Tokens, previous: [String]) throws -> [String] {
        let scopes = tokens.scope.map { $0.split(whereSeparator: \.isWhitespace).map(String.init) } ?? previous
        guard scopes.contains(planScope) else { throw Failure.permission }
        return scopes
    }

    private func loadOrCreateHostID() throws -> String {
        let file = directory.appendingPathComponent("host-id")
        let data: Data?
        if let secureStorage {
            data = try secureStorage.read(file.lastPathComponent)
        } else {
            data = try? Data(contentsOf: file)
        }
        if let data, let value = String(data: data, encoding: .utf8), value.hasPrefix("urn:uuid:"),
           UUID(uuidString: String(value.dropFirst("urn:uuid:".count))) != nil { return value }
        let value = "urn:uuid:" + UUID().uuidString.lowercased()
        try write(Data(value.utf8), to: file)
        return value
    }

    private func save(_ credentials: Credentials) throws {
        try write(JSONEncoder().encode(credentials), to: directory.appendingPathComponent("credentials.json"))
    }

    private func write(_ data: Data, to file: URL) throws {
        if let secureStorage { return try secureStorage.write(file.lastPathComponent, data) }
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        try data.write(to: file, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    nonisolated static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func randomValue() -> String {
        var generator = SystemRandomNumberGenerator()
        return base64URL(Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }))
    }
}
