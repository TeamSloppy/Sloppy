import Foundation
import PluginSDK
import SloppyRuntime

public struct LocalModel: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
}

public struct LocalPlanStatus: Sendable {
    public let email: String?
    public let models: [LocalModel]
    public let waiting: Bool
    public let message: String?
    public var connected: Bool { !models.isEmpty }
}

public struct LocalPlanLogin: Identifiable, Sendable {
    public let id: UUID
    public let url: URL
}

/// Uses the same open-source client registration and Responses provider as Core.
/// Only the temporary OAuth callback listens on loopback. Chat never uses a local HTTP server.
public struct LocalPlanConnection: Sendable {
    public static let usageURL = ChatGPTPlanOAuthService.usageURL
    private let service: ChatGPTPlanOAuthService

    public init() {
        let vault = DeviceSecrets(service: "team.sloppy.local-agent.chatgpt")
        service = ChatGPTPlanOAuthService(
            workspaceRootURL: URL.applicationSupportDirectory,
            secureStorage: .init(read: vault.read, write: vault.write)
        )
    }

    init(service: ChatGPTPlanOAuthService) {
        self.service = service
    }

    public func status() async -> LocalPlanStatus {
        let status = await service.status()
        return LocalPlanStatus(
            email: status.email,
            models: status.models.map { LocalModel(id: $0.id, title: $0.title) },
            waiting: status.phase == .waiting,
            message: status.message
        )
    }

    public func signIn(newAccount: Bool = false) async throws -> LocalPlanLogin {
        let attempt = try await service.start(newAccount: newAccount) {}
        return LocalPlanLogin(id: attempt.id, url: attempt.authorizationURL)
    }

    public func cancel(_ login: LocalPlanLogin) async {
        await service.cancelLogin(id: login.id)
    }

    public func signOut() async throws {
        try await service.disconnect()
    }

    func provider(
        for modelID: String, session: URLSession? = nil, tools: [SloppyHostToolDefinition] = []
    ) async throws -> OpenAIModelProvider {
        try await service.ensureValidToken()
        let status = await service.status()
        guard status.models.contains(where: { $0.id == modelID }) else { throw LocalFailure.model }
        return OpenAIModelProvider(
            id: ChatGPTPlanOAuthService.providerID,
            supportedModels: [modelID],
            settings: .init(
                apiKey: { service.currentAccessToken() ?? "" },
                baseURL: ChatGPTPlanOAuthService.resource,
                refreshTokenIfNeeded: { try await service.ensureValidToken() },
                refreshTokenAfterInvalidToken: { try await service.ensureValidToken(forceRefresh: true) },
                session: session ?? URLSession(configuration: .ephemeral),
                modelIdentifierPrefix: ChatGPTPlanOAuthService.modelPrefix,
                matchesConfiguredModelsOnly: true,
                useChatGPTPlan: true
            ),
            tools: tools.map(\.modelTool),
            systemInstructions: "You are a personal assistant in Sloppy. Your only capabilities are the tools provided on this turn."
        )
    }
}
