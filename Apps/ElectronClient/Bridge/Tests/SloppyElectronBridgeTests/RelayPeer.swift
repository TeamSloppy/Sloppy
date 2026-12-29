#if DEBUG
import Foundation
import Crypto
import SloppyConsoleProtocol
@testable import SloppyRemoteProtocol
@testable import SloppyElectronBridge

// Local relay for the two TLS peers. Only the outer envelopes pass through here.
// The test has its own disposable devices, Console authority and grants.
private actor LocalRelay {
    typealias Stream = AsyncThrowingStream<Data, any Error>
    private var destinations: [UUID: Stream.Continuation] = [:]

    func register(_ id: UUID, _ continuation: Stream.Continuation) {
        destinations[id] = continuation
    }

    func deliver(_ data: Data, from id: UUID) throws {
        let envelope = try JSONDecoder().decode(RemoteSealedEnvelope.self, from: data)
        guard envelope.from == id, let destination = destinations[envelope.to],
              case .enqueued = destination.yield(data) else { throw RemoteTLSError.closed }
    }

    func close(_ id: UUID) {
        destinations.removeValue(forKey: id)?.finish()
    }
}

private struct LocalSocket: ConsoleRemoteTransport {
    let messages: LocalRelay.Stream
    let continuation: LocalRelay.Stream.Continuation
    let id: UUID
    let relay: LocalRelay

    init(id: UUID, relay: LocalRelay) {
        self.id = id
        self.relay = relay
        (messages, continuation) = LocalRelay.Stream.makeStream(bufferingPolicy: .bufferingOldest(128))
    }

    func connect(url: URL, token: String) async throws {
        guard token == id.uuidString else { throw RemoteTLSError.invalidPeer }
        await relay.register(id, continuation)
    }

    func send(_ data: Data) async throws { try await relay.deliver(data, from: id) }
    func close() async { await relay.close(id) }
}

struct RelayPeer: Sendable {
    let account: UUID
    let instance: UUID
    let host: ElectronDevice
    let client: ElectronDevice
    let proof: SignedInstanceAccessProof
    let grant: DeviceGrant
    let hostConnection: ConsoleRemoteConnection
    private let consoleKey: Data
    private let relay = LocalRelay()

    init(
        host: ElectronDevice, client: ElectronDevice, account: UUID = UUID(), instance: UUID = UUID(),
        authority: Curve25519.Signing.PrivateKey = .init()
    ) throws {
        self.account = account
        self.instance = instance
        self.host = host
        self.client = client
        let certificate = ConsoleTrust.fingerprint(client.identity.certificateDER)
        let grantID = UUID()
        let access = GrantRequest(
            deviceID: client.deviceID, accountID: account, signingPublicKey: client.identity.signingPublicKey,
            certificateFingerprint: certificate, permissions: [.administer]
        )
        let proposal = AccessProposal(
            kind: .deviceGrant, actorAccountID: account, instanceID: instance, targetID: grantID, version: 1,
            expiresAt: Date().addingTimeInterval(240), payload: try ConsoleWire.encode(access)
        )
        let signed = try ConsoleTrust.sign(proposal, privateKey: host.privateKey)
        grant = DeviceGrant(
            id: grantID, instanceID: instance, deviceID: client.deviceID, accountID: account, organizationID: nil,
            signingPublicKey: access.signingPublicKey, certificateFingerprint: certificate, permissions: access.permissions,
            projectIDs: [], version: proposal.version, signedProposal: signed
        )
        consoleKey = authority.publicKey.rawRepresentation
        proof = try ConsoleTrust.signProof(InstanceAccessProof(
            accountID: account, instanceID: instance, deviceID: client.deviceID, organizationID: nil,
            certificateFingerprint: certificate, grantVersion: grant.version, expiresAt: Date().addingTimeInterval(240)
        ), privateKey: authority.rawRepresentation)
        hostConnection = Self.connection(for: host, peer: client, relay: relay)
    }

    private static func connection(for device: ElectronDevice, peer: ElectronDevice, relay: LocalRelay) -> ConsoleRemoteConnection {
        let id = device.deviceID
        return ConsoleRemoteConnection(
            deviceID: id, signingPrivateKey: device.privateKey, identity: device.identity,
            relayURL: ConsoleEnvironment.test.relayURL, pins: [peer.deviceID: peer.identity.certificateDER],
            transportFactory: { LocalSocket(id: id, relay: relay) },
            authenticateDevice: {
                ManagedDeviceSession(device: RemoteDevice(
                    id: id, spaceID: UUID(), principalID: UUID(), kind: .host, name: "Test",
                    signingPublicKey: device.identity.signingPublicKey, encryptionPublicKey: Data(),
                    encryptionKeySignature: Data(), capabilities: []
                ), token: id.uuidString, expiresAt: Date().addingTimeInterval(300))
            }
        )
    }

    func clientConnection(_ device: ElectronDevice, _ target: Target) throws -> ConsoleRemoteConnection {
        guard target.account == account, target.instance == instance, target.host == host.deviceID,
              target.certificate == host.identity.certificateDER,
              client.deviceID == device.deviceID else { throw ConsoleTrustError.wrongContext }
        return Self.connection(for: device, peer: host, relay: relay)
    }

    func start(reply: @escaping @Sendable (ConsoleRemotePacket) async throws -> ConsoleRemotePacket?) async throws {
        let expected = client.deviceID
        let authority = host.identity.signingPublicKey
        await hostConnection.setHandler { [consoleKey, grant, instance] id, certificate, packet in
            guard id == expected, let proof = packet.proof else { throw ConsoleTrustError.forbidden }
            let context = try ConsoleAuthorizationContext(
                proof: proof, consolePublicKey: consoleKey, grant: grant, instanceAuthority: authority,
                instanceID: instance, peerCertificate: certificate, minimumVersion: 1
            )
            try context.require(.read)
            return try await reply(packet)
        }
        try await hostConnection.connect()
    }
}
#endif
