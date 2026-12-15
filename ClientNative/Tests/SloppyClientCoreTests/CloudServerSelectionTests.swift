import Foundation
import Testing
import SloppyRemoteProtocol
@testable import SloppyClientCore

@Suite("Cloud server selection")
struct CloudServerSelectionTests {
    @Test @MainActor func cloudSignInAndMeshRefreshKeepTheOpenLocalWorkspace() throws {
        let settings = ClientSettings()
        let original = settings.instanceSelection
        defer { settings.instanceSelection = original }
        let url = URL(string: "http://localhost:25101")!
        let relay = URL(string: "https://relay.test")!
        let local = try localBinding()
        let other = instance()
        settings.installLocalInstance(baseURL: url)
        let localID = try #require(settings.discoveredInstances.first?.id)
        settings.instanceSelection = .instance(localID)

        settings.installConsoleInstances([local.binding, other], unverifiedHostIDs: [other.hostDeviceID],
            relayURL: relay, localProof: local.proof, challenge: local.challenge)
        let topology = ClientMeshTopology(networkId: "local", networkName: "Local Mesh",
            localNode: .init(id: "local-mesh-id", name: "This Mac"))
        settings.installMeshTopology(topology, coordinatorBaseURL: url)

        #expect(settings.discoveredInstances.map(\.endpoint) == [.direct(baseURL: url), .managed(relayURL: relay, targetDeviceID: other.hostDeviceID)])
        #expect(settings.instanceDirectoryKey == localID)
        #expect(settings.activeInstanceEndpoint == .direct(baseURL: url))
        #expect(settings.requiresConsoleVerification(settings.discoveredInstances[1]))
        settings.selectConsoleInstance(hostID: local.binding.hostDeviceID)
        #expect(settings.instanceSelection == .instance(localID))

        settings.clearConsoleDirectory()
        #expect(settings.discoveredInstances.map(\.id) == [localID])
        #expect(settings.activeInstanceEndpoint == .direct(baseURL: url))
    }

    @Test @MainActor func directoryKeepsCloudRowWhenLoopbackCannotProveItsIdentity() throws {
        let settings = ClientSettings()
        let original = settings.instanceSelection
        defer { settings.instanceSelection = original }
        let local = try localBinding()
        let url = URL(string: "http://localhost:25101")!
        let relay = URL(string: "https://relay.test")!
        settings.instanceSelection = .all
        settings.installLocalInstance(baseURL: url, name: local.binding.name)
        settings.installConsoleInstances([local.binding], unverifiedHostIDs: [],
            relayURL: relay, localProof: local.proof, challenge: UUID())
        #expect(settings.discoveredInstances.count == 2)

        var changed = local.binding
        changed.hostCertificateFingerprint = "replacement"
        settings.installConsoleInstances([changed], unverifiedHostIDs: [],
            relayURL: relay, localProof: local.proof, challenge: local.challenge)
        #expect(settings.discoveredInstances.count == 2)
        #expect(settings.activeInstanceEndpoint == .direct(baseURL: url))
    }

    @Test @MainActor func mergingDoesNotSwitchAnOpenRelayChatToLocalOwnerAccess() throws {
        let settings = ClientSettings()
        let original = settings.instanceSelection
        defer { settings.instanceSelection = original }
        let local = try localBinding()
        let url = URL(string: "http://localhost:25101")!
        let relay = URL(string: "https://relay.test")!
        let relayEndpoint = SloppyInstanceEndpoint.managed(relayURL: relay, targetDeviceID: local.binding.hostDeviceID)
        settings.instanceSelection = .all
        settings.installLocalInstance(baseURL: url)
        settings.installConsoleInstances([local.binding], unverifiedHostIDs: [], relayURL: relay)
        settings.selectConsoleInstance(hostID: local.binding.hostDeviceID)
        let selection = settings.instanceSelection

        settings.installConsoleInstances([local.binding], unverifiedHostIDs: [],
            relayURL: relay, localProof: local.proof, challenge: local.challenge)
        #expect(settings.discoveredInstances.map(\.endpoint) == [relayEndpoint])
        #expect(settings.instanceSelection == selection)
        #expect(settings.activeInstanceEndpoint == relayEndpoint)

        settings.instanceSelection = .all
        #expect(settings.discoveredInstances.map(\.endpoint) == [.direct(baseURL: url)])
    }

    @Test @MainActor func directoryKeepsBothComputersAndRequiresTrustForTheSecond() {
        let settings = ClientSettings()
        let original = settings.instanceSelection
        defer { settings.instanceSelection = original }
        let first = instance(), second = instance(), revoked = instance(status: .revoked)
        let relay = URL(string: "https://relay.test")!
        settings.instanceSelection = .all
        settings.installConsoleInstances([first, second, revoked], unverifiedHostIDs: [second.hostDeviceID], relayURL: relay)
        #expect(settings.discoveredInstances.count == 2)
        #expect(settings.instanceSelection == .all)
        #expect(settings.activeInstanceEndpoint == .managed(relayURL: relay, targetDeviceID: first.hostDeviceID))
        #expect(settings.discoveredInstances.map(\.name) == [first.name, second.name])
        #expect(!settings.requiresConsoleVerification(settings.discoveredInstances[0]))
        #expect(settings.requiresConsoleVerification(settings.discoveredInstances[1]))
        settings.instanceSelection = .instance(settings.discoveredInstances[0].id)
        settings.installConsoleInstances([first, second], unverifiedHostIDs: [], relayURL: relay)
        #expect(settings.discoveredInstances.count == 2)
        #expect(settings.selectedInstance?.endpoint == .managed(relayURL: relay, targetDeviceID: first.hostDeviceID))
        #expect(!settings.requiresConsoleVerification(settings.discoveredInstances[1]))
    }

    @Test("An account with only pending or revoked servers has an empty workspace")
    func unavailableServersDoNotOpenWorkspace() {
        #expect(CloudServerSelection.activeInstances([]).isEmpty)
        #expect(CloudServerSelection.activeInstances([
            instance(status: .pending), instance(status: .revoked)
        ]).isEmpty)
    }

    @Test("Reconnect prefers the last selected active host and keeps other servers available")
    func prefersPreviouslySelectedHost() {
        let first = instance(), preferred = instance(), third = instance()
        let result = CloudServerSelection.orderedInstances([first, preferred, third], preferredHostID: preferred.hostDeviceID)
        #expect(result.map(\.id) == [preferred.id, first.id, third.id])
    }

    @Test("A revoked preferred host cannot displace an active server")
    func ignoresRevokedPreference() {
        let revoked = instance(status: .revoked), active = instance()
        let result = CloudServerSelection.orderedInstances([revoked, active], preferredHostID: revoked.hostDeviceID)
        #expect(result.map(\.id) == [active.id])
    }

    @Test("Only the same active server and verified certificate can reconnect automatically")
    func reconnectRequiresUnchangedTrust() {
        let certificate = Data("verified certificate".utf8)
        var saved = instance()
        saved.hostCertificateFingerprint = ConsoleTrust.fingerprint(certificate)
        #expect(ConsoleRemoteClientRegistry.trustMatches(instance: saved, savedInstance: saved, certificate: certificate))

        var changed = saved
        changed.hostCertificateFingerprint = ConsoleTrust.fingerprint(Data("replacement".utf8))
        #expect(!ConsoleRemoteClientRegistry.trustMatches(instance: changed, savedInstance: saved, certificate: certificate))
        changed = saved
        changed.id = UUID()
        #expect(!ConsoleRemoteClientRegistry.trustMatches(instance: changed, savedInstance: saved, certificate: certificate))
        changed = saved
        changed.hostDeviceID = UUID()
        #expect(!ConsoleRemoteClientRegistry.trustMatches(instance: changed, savedInstance: saved, certificate: certificate))
        changed = saved
        changed.status = .revoked
        #expect(!ConsoleRemoteClientRegistry.trustMatches(instance: changed, savedInstance: saved, certificate: certificate))
        #expect(!ConsoleRemoteClientRegistry.trustMatches(instance: saved, savedInstance: saved, certificate: Data("replacement".utf8)))
    }

    private func instance(status: ConsoleStatus = .active) -> InstanceBinding {
        InstanceBinding(ownerID: UUID(), spaceID: UUID(), name: "Test server", authorityPublicKey: Data(), hostDeviceID: UUID(), status: status)
    }

    private func localBinding() throws -> (binding: InstanceBinding, proof: ConsoleLocalIdentityProof, challenge: UUID) {
        let keys = RemoteDeviceKeys()
        var binding = instance()
        binding.authorityPublicKey = keys.signingPublicKey
        binding.hostCertificateFingerprint = ConsoleTrust.fingerprint(Data("local certificate".utf8))
        let challenge = UUID()
        let proof = try ConsoleLocalIdentityProof(instanceID: binding.id, deviceID: binding.hostDeviceID,
            certificateFingerprint: binding.hostCertificateFingerprint, challenge: challenge, privateKey: keys.signingPrivateKey)
        return (binding, proof, challenge)
    }
}
