import Foundation
import SloppyConsoleProtocol

public typealias LocalSyncTransport = @Sendable (ConsoleMemoryRequest, Data?) async throws -> ConsoleMemoryPage

public enum LocalSyncSetup: Equatable, Sendable {
    case create
    case needsCode
    case available
}

public actor LocalSync {
    private let accountID: UUID
    private let library: LocalLibrary
    private let transport: LocalSyncTransport
    private let secrets = DeviceSecrets(service: "team.sloppy.local-agent.memory")
    private var key: LocalSyncKey?
    private var busy = false

    public init(library: LocalLibrary, transport: @escaping LocalSyncTransport) throws {
        guard let accountID = library.accountID else { throw LocalFailure.wrongAccount }
        self.accountID = accountID
        self.library = library
        self.transport = transport
        if let data = try secrets.read(accountID.uuidString) {
            key = try LocalSyncKey(accountID: accountID, secret: data)
        }
    }

    public func setup() async throws -> LocalSyncSetup {
        let status = try await transport(.init(action: .status, accountID: accountID), nil)
        guard status.generation != nil else { return .create }
        guard let key, status.publicKey == key.publicKey else { return .needsCode }
        return .available
    }

    public func recoveryCode() throws -> String {
        guard let key else { throw LocalFailure.recoveryKey }
        return key.recoveryCode
    }

    /// Store the key before creating the vault. If the reply is lost, the next setup
    /// discovers the same vault and can open it with the key already in Keychain.
    public func create() async throws {
        guard !busy else { throw LocalFailure.busy }
        busy = true
        defer { busy = false }
        let status = try await transport(.init(action: .status, accountID: accountID), nil)
        guard status.generation == nil else { throw LocalFailure.remoteReset }
        let secret = try LocalSyncKey.generate(for: accountID)
        let request = ConsoleMemoryRequest(
            action: .create, accountID: accountID, generation: UUID(), publicKey: secret.publicKey
        )
        try Task.checkCancellation()
        try secrets.write(accountID.uuidString, data: secret.secret)
        key = secret
        let page = try await transport(request, secret.sign(request))
        guard page.generation == request.generation, page.publicKey == secret.publicKey,
              let generation = page.generation else { throw LocalFailure.remoteReset }
        try await library.attach(generation, newVault: true)
    }

    public func connect(code: String? = nil) async throws {
        guard !busy else { throw LocalFailure.busy }
        busy = true
        defer { busy = false }
        let secret = try code.map { try LocalSyncKey(accountID: accountID, code: $0) } ?? key
        let status = try await transport(.init(action: .status, accountID: accountID), nil)
        guard let generation = status.generation else { throw LocalFailure.remoteReset }
        guard let secret, status.publicKey == secret.publicKey else { throw LocalFailure.recoveryKey }
        try Task.checkCancellation()
        try secrets.write(accountID.uuidString, data: secret.secret)
        key = secret
        try await library.attach(generation, newVault: false)
    }

    public func synchronize() async throws {
        guard !busy else { throw LocalFailure.busy }
        busy = true
        defer { busy = false }
        guard let key else { throw LocalFailure.recoveryKey }
        try await library.synchronize(key: key, transport: transport)
    }

    public func eraseCloudCopy() async throws {
        guard !busy else { throw LocalFailure.busy }
        busy = true
        defer { busy = false }
        guard let key else { throw LocalFailure.recoveryKey }
        let request = try await library.eraseRequest()
        let result = try await transport(request, key.sign(request))
        guard result.generation == nil else { throw LocalFailure.remoteReset }
        try await library.detach()
        self.key = nil
        try secrets.remove(accountID.uuidString)
    }

    public func removeDeviceCopy() async throws {
        guard !busy else { throw LocalFailure.busy }
        busy = true
        defer { busy = false }
        try await library.clearAccount()
        key = nil
        try secrets.remove(accountID.uuidString)
    }
}
