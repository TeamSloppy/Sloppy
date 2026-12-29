import Foundation
import Crypto
import SloppyConsoleProtocol
import SloppyRemoteProtocol

struct ElectronDevice: Codable, Sendable {
    let deviceID: UUID
    let privateKey: Data
    let identity: RemoteTLSIdentity

    init() throws {
        let key = Curve25519.Signing.PrivateKey()
        deviceID = UUID()
        privateKey = key.rawRepresentation
        identity = try RemoteTLSIdentity(signingPrivateKey: privateKey, deviceID: deviceID)
    }

    func registration(for accountID: UUID) -> ConsoleDevice {
        ConsoleDevice(id: deviceID, accountID: accountID, name: "Sloppy Electron",
                      signingPublicKey: identity.signingPublicKey, certificateDER: identity.certificateDER)
    }
}
