#if DEBUG
import Foundation
import SloppyConsoleProtocol
import SloppyRemoteProtocol
import Testing
@testable import SloppyElectronBridge

@Test(.timeLimit(.minutes(1)))
func pairedRelayVerifiesDeviceAndExchangesHTTPAndStreamFrames() async throws {
    let peer = try RelayPeer(host: ElectronDevice(), client: ElectronDevice())
    try await peer.start { packet in
        if packet.kind == "session.stream" {
            let frame = try ConsoleWire.decode(RemoteStreamFrame.self, from: packet.payload)
            let response = RemoteStreamFrame(streamID: frame.streamID, action: .data, data: Data("Updated".utf8))
            return ConsoleRemotePacket(kind: "session.stream.response", payload: try ConsoleWire.encode(response))
        }
        let request = try ConsoleWire.decode(RemoteCoreRequest.self, from: packet.payload)
        #expect(request.path == "/v1/auth/me")
        let response = RemoteCoreResponse(requestID: request.requestID, status: 200, body: Data("Owner".utf8))
        return ConsoleRemotePacket(kind: "core.http.response", payload: try ConsoleWire.encode(response))
    }
    let (replies, sink) = AsyncStream<BridgeReply>.makeStream()
    var iterator = replies.makeAsyncIterator()
    let bridge = RelayBridge(buildConnection: peer.clientConnection) { sink.yield($0) }
    await bridge.handle(BridgeCommand(id: UUID(), action: .device, accountID: peer.account, credential: peer.client))
    let deviceReply = await iterator.next()
    #expect(deviceReply?.registration?.id == peer.client.deviceID)
    let certificate = peer.host.identity.certificateDER
    var connection = BridgeCommand(
        id: UUID(), action: .connect, accountID: peer.account, hostID: peer.host.deviceID, instanceID: peer.instance,
        certificate: certificate, fingerprint: ConsoleTrust.fingerprint(certificate), proof: peer.proof
    )
    var wrong = connection
    wrong.instanceID = UUID()
    await bridge.handle(wrong)
    let rejected = await iterator.next()
    #expect(rejected?.error != nil)
    connection.id = UUID()
    await bridge.handle(connection)
    let connected = await iterator.next()
    try #require(connected?.error == nil && connected?.id == connection.id)
    let request = RemoteCoreRequest(method: "GET", path: "/v1/auth/me")
    await bridge.handle(BridgeCommand(id: request.requestID, action: .request, proof: peer.proof, request: request))
    let http = await iterator.next()
    #expect(http?.response?.requestID == request.requestID)
    #expect(http?.response?.body == Data("Owner".utf8))
    let frame = RemoteStreamFrame(streamID: UUID(), action: .open, path: "/v1/agents/avery/sessions/test/ws")
    let open = BridgeCommand(id: UUID(), action: .stream, proof: peer.proof, kind: "session.stream", frame: frame)
    await bridge.handle(open)
    let first = await iterator.next()
    let second = await iterator.next()
    #expect(first?.id == open.id || second?.id == open.id)
    let received = first?.frame ?? second?.frame
    #expect(received?.streamID == frame.streamID)
    #expect(received?.data == Data("Updated".utf8))
    sink.finish()
    await peer.hostConnection.disconnect()
}
#endif
