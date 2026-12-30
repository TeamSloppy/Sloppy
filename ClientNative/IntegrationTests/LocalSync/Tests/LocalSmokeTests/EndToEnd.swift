import Foundation
import Crypto
import ConsoleCore
import SloppyRemoteProtocol
import SloppyConsoleProtocol
import Testing
@testable import SloppyClientCore
@testable import SloppyLocalAgent

func client(_ name: String, _ token: String, _ router: ConsoleRouter) throws -> ConsoleAccountClient {
    let deviceID = UUID(), key = Curve25519.Signing.PrivateKey()
    let tls = try RemoteTLSIdentity(signingPrivateKey: key.rawRepresentation, deviceID: deviceID)
    let credential = ConsoleDeviceCredential(deviceID: deviceID, privateKey: key.rawRepresentation, tls: tls)
    return ConsoleAccountClient(token: token, deviceName: name, credential: credential) { request in
        let url = try #require(request.url)
        let headers = Dictionary(uniqueKeysWithValues: (request.allHTTPHeaderFields ?? [:]).map { ($0.key.lowercased(), $0.value) })
        let body = request.httpBody ?? Data()
        let display = String(decoding: body, as: UTF8.self)
        #expect(!display.contains("my private conversation"))
        #expect(!display.contains("Prefer trains"))
        #expect(!display.contains("Private agent name"))
        let response = await router.handle(method: request.httpMethod ?? "GET", uri: url.path, headers: headers, body: body, remoteAddress: "127.0.0.1")
        let http = try #require(HTTPURLResponse(url: url, statusCode: response.status, httpVersion: nil, headerFields: response.headers))
        return (response.body, http)
    }
}

@Test func twoNativeInstallationsWithConsoleAndPostgres() async throws {
    let scratch = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    var environment = ["CONSOLE_DEVELOPMENT": "1"]
    for name in ["CONSOLE_OIDC_CLIENT_SECRET", "CONSOLE_RELAY_SERVICE_SECRET", "CONSOLE_ENCRYPTION_KEY", "CONSOLE_PROOF_SIGNING_KEY"] {
        let file = scratch.appendingPathComponent(name)
        let value = name.hasSuffix("KEY") ? Data(repeating: 3, count: 32).base64EncodedString() : String(repeating: "s", count: 64)
        try value.write(to: file, atomically: true, encoding: .utf8)
        environment[name + "_FILE"] = file.path
    }
    let config = try ConsoleConfiguration(environment: environment)
    let raw = try #require(ProcessInfo.processInfo.environment["CONSOLE_TEST_DATABASE_URL"])
    let url = try #require(URL(string: raw))
    guard url.path.hasPrefix("/sloppy_console_integration") else { throw ConsoleError.forbidden }
    let db = try PostgresConsolePersistence(databaseURL: url)
    let runner = Task { await db.client.run() }
    defer { runner.cancel() }
    let repo = (0..<6).reduce(URL(fileURLWithPath: #filePath)) { path, _ in path.deletingLastPathComponent() }
    try await db.migrate(managedRelaySchemaURL: repo.appendingPathComponent("Sources/ManagedRelayCore/schema.sql"))
    let service = ConsoleService(state: try await db.load(), persistence: db, encryptionKey: config.encryptionKey, proofSigningKey: config.proofSigningKey)
    let router = ConsoleRouter(service: service, oidc: OIDCClient(config: config), config: config)
    let identity = ConsoleIdentity(issuer: "https://auth.test", subject: UUID().uuidString, email: "fixture@test", name: "Test", authenticationTime: Date(), methods: ["webauthn"])
    let phone = try client("iPhone", try await service.signInNative(identity).accessToken, router)
    let tablet = try client("iPad", try await service.signInNative(identity).accessToken, router)
    let first = try await phone.snapshot(), second = try await tablet.snapshot()
    try #require(first.account.id == second.account.id && first.devices.count == 1 && second.devices.count == 2)
    let account = first.account.id
    let epoch = UUID()
    let a = try LocalLibrary(directory: scratch.appendingPathComponent("iPhone"), accountID: account)
    let b = try LocalLibrary(directory: scratch.appendingPathComponent("iPad"), accountID: account)
    let key = try LocalSyncKey.generate(for: account)
    let recovered = try LocalSyncKey(accountID: account, code: key.recoveryCode)
    let create = ConsoleMemoryRequest(action: .create, accountID: account, generation: epoch, publicKey: key.publicKey)
    let started = try await phone.syncMemory(create, vaultSignature: key.sign(create))
    try #require(started.generation == epoch)
    try await a.attach(epoch, newVault: true)
    try await b.attach(epoch, newVault: false)
    let p: LocalSyncTransport = { try await phone.syncMemory($0, vaultSignature: $1) }
    let t: LocalSyncTransport = { try await tablet.syncMemory($0, vaultSignature: $1) }
    let agent = LocalProfile(name: "Private agent name")
    try await a.save(agent)
    let chat = try await a.newConversation(for: agent.id)
    try await a.perform("my private conversation", in: chat) { _ in "secret reply" }
    let note = LocalNote(agentID: agent.id, text: "Prefer trains")
    try await a.save(note)
    for i in 0..<38 { try await a.save(LocalNote(agentID: agent.id, text: "Test note \(i)")) }
    try await a.synchronize(key: key, transport: p)
    try await b.synchronize(key: recovered, transport: t)
    #expect(try await b.catalog().profiles == [agent])
    #expect(try await b.catalog().notes.count == 39)
    #expect(try await b.conversations(for: agent.id).isEmpty)
    var editing = note; editing.text = "Prefer ferries"
    try await b.save(editing)
    try await b.synchronize(key: recovered, transport: t)
    try await a.synchronize(key: key, transport: p)
    #expect(try await a.catalog().notes.first(where: { $0.id == note.id })?.text == "Prefer ferries")
    try await a.forget(note.id)
    try await a.synchronize(key: key, transport: p)
    try await b.synchronize(key: recovered, transport: t)
    #expect(try await b.catalog().notes.count == 38)
    #expect(try await b.catalog().pending == 0)
    try await tablet.revoke(deviceID: try #require(second.devices.first(where: { $0.name == "iPad" })?.id))
    await #expect(throws: ConsoleAccountError.accessDenied) { try await b.synchronize(key: recovered, transport: t) }
    let erase = try await a.eraseRequest()
    let deleted = try await phone.syncMemory(erase, vaultSignature: key.sign(erase))
    #expect(deleted.generation == nil)
}
