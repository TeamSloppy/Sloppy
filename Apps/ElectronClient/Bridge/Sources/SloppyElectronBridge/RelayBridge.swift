import Foundation
import SloppyConsoleProtocol
import SloppyRemoteProtocol

// One child process belongs to exactly one account and one host. Only its
// parent (Electron's main process) can write the pipe or read the replies.
struct BridgeCommand: Decodable, Sendable {
    enum Action: String, Decodable { case device, connect, request, stream }
    var id: UUID
    var action: Action
    var accountID: UUID?
    var credential: ElectronDevice?
    var hostID: UUID?
    var instanceID: UUID?
    var certificate: Data?
    var fingerprint: String?
    var proof: SignedInstanceAccessProof?
    var request: RemoteCoreRequest?
    var kind: String?
    var frame: RemoteStreamFrame?
}

struct BridgeReply: Encodable, Sendable {
    var id: UUID?
    var error: String?
    var credential: ElectronDevice?
    var registration: ConsoleDevice?
    var response: RemoteCoreResponse?
    var frame: RemoteStreamFrame?
    var disconnected: Bool?
}

struct Target: Sendable {
    let host: UUID
    let instance: UUID
    let account: UUID
    let certificate: Data

    init(host: UUID, instance: UUID, account: UUID, certificate: Data, fingerprint: String) throws {
        guard !certificate.isEmpty, ConsoleTrust.fingerprint(certificate) == fingerprint.lowercased() else {
            throw ConsoleTrustError.invalidSignature
        }
        self.host = host
        self.instance = instance
        self.account = account
        self.certificate = certificate
    }

    func check(_ signed: SignedInstanceAccessProof?, for device: ElectronDevice) throws -> SignedInstanceAccessProof {
        guard let signed, signed.proof.deviceID == device.deviceID,
              signed.proof.accountID == account, signed.proof.instanceID == instance,
              signed.proof.certificateFingerprint == ConsoleTrust.fingerprint(device.identity.certificateDER),
              signed.proof.expiresAt > Date() else { throw ConsoleTrustError.wrongContext }
        // Core verifies the signed proof against its own trust store and grants.
        return signed
    }
}

actor RelayBridge {
    typealias ConnectionBuilder = @Sendable (ElectronDevice, Target) throws -> ConsoleRemoteConnection

    private var device: ElectronDevice?
    private var target: Target?
    private var remote: ConsoleRemoteConnection?
    private var streams: [UUID: String] = [:]
    private let send: @Sendable (BridgeReply) -> Void
    private let buildConnection: ConnectionBuilder

    init(buildConnection: @escaping ConnectionBuilder = RelayBridge.liveConnection,
         send: @escaping @Sendable (BridgeReply) -> Void) {
        self.buildConnection = buildConnection
        self.send = send
    }

    private static func liveConnection(device: ElectronDevice, target: Target) -> ConsoleRemoteConnection {
        ConsoleRemoteConnection(
            deviceID: device.deviceID,
            signingPrivateKey: device.privateKey,
            identity: device.identity,
            relayURL: ConsoleEnvironment.production.consoleURL.appendingPathComponent("relay"),
            pins: [target.host: target.certificate]
        )
    }

    func handle(_ command: BridgeCommand) async {
        do {
            switch command.action {
            case .device:
                guard device == nil, let owner = command.accountID else { throw ConsoleTrustError.invalidConfiguration }
                let identity = try command.credential ?? ElectronDevice()
                device = identity
                send(BridgeReply(id: command.id, credential: command.credential == nil ? identity : nil,
                                 registration: identity.registration(for: owner)))
            case .connect:
                try await connect(command)
                send(BridgeReply(id: command.id))
            case .request, .stream:
                guard let device, let remote, let target else { throw ConsoleTrustError.invalidConfiguration }
                let proof = try target.check(command.proof, for: device)
                if let request = command.request, command.action == .request, request.requestID == command.id {
                    let packet = ConsoleRemotePacket(kind: "core.http", payload: try ConsoleWire.encode(request), proof: proof)
                    try await remote.send(packet, to: target.host)
                    // The matching HTTP response arrives in receive(_:).
                } else if let frame = command.frame, let kind = command.kind, command.action == .stream {
                    if frame.action == .open {
                        guard streams.count < 20, streams[frame.streamID] == nil,
                              ["session.stream", "terminal.stream", "preview.stream"].contains(kind),
                              let path = frame.path, path.hasPrefix("/v1/") else { throw ConsoleTrustError.forbidden }
                        streams[frame.streamID] = kind
                    } else if streams[frame.streamID] != kind {
                        throw ConsoleTrustError.forbidden
                    }
                    let packet = ConsoleRemotePacket(kind: kind, payload: try ConsoleWire.encode(frame), proof: proof)
                    do { try await remote.send(packet, to: target.host) }
                    catch { streams[frame.streamID] = nil; throw error }
                    if frame.action == .close { streams[frame.streamID] = nil }
                    send(BridgeReply(id: command.id))
                } else { throw ConsoleTrustError.invalidConfiguration }
            }
        } catch {
            send(BridgeReply(id: command.id, error: "Could not reach this instance. Verify its identity, access and online status."))
        }
    }

    private func connect(_ command: BridgeCommand) async throws {
        guard let device, target == nil, let host = command.hostID, let instance = command.instanceID,
              let account = command.accountID, let certificate = command.certificate,
              let fingerprint = command.fingerprint else { throw ConsoleTrustError.invalidConfiguration }
        let target = try Target(host: host, instance: instance, account: account, certificate: certificate, fingerprint: fingerprint)
        _ = try target.check(command.proof, for: device)
        let connection = try buildConnection(device, target)
        await connection.setHandler { [weak self] sender, peer, packet in
            guard sender == host, peer == certificate else { throw ConsoleTrustError.forbidden }
            try await self?.receive(packet)
            return nil
        }
        await connection.setDisconnectHandler { [weak self] in await self?.disconnect() }
        await connection.setPeerDisconnectHandler { [weak self] peer in
            if peer == host { await self?.disconnect() }
        }
        try await connection.connect()
        self.target = target
        remote = connection
    }

    private func disconnect() {
        streams.removeAll()
        send(BridgeReply(disconnected: true))
    }

    private func receive(_ packet: ConsoleRemotePacket) throws {
        if packet.kind == "core.http.response" {
            let response = try ConsoleWire.decode(RemoteCoreResponse.self, from: packet.payload)
            send(BridgeReply(id: response.requestID, response: response))
        } else {
            let frame = try ConsoleWire.decode(RemoteStreamFrame.self, from: packet.payload)
            guard let kind = streams[frame.streamID] else { return }
            guard packet.kind == kind + ".response" else { throw ConsoleTrustError.forbidden }
            if frame.action == .close { streams[frame.streamID] = nil }
            send(BridgeReply(frame: frame))
        }
    }
}
