import Foundation
import Testing
@testable import SloppyElectronBridge

@Test func registrationOnlyExposesThePublicIdentity() throws {
    let device = try ElectronDevice()
    let owner = UUID()
    let registration = device.registration(for: owner)
    #expect(registration.id == device.deviceID)
    #expect(registration.accountID == owner)
    #expect(registration.certificateDER == device.identity.certificateDER)
    #expect(registration.signingPublicKey == device.identity.signingPublicKey)
    let encoded = try JSONEncoder().encode(registration)
    #expect(!String(decoding: encoded, as: UTF8.self).contains(device.privateKey.base64EncodedString()))
}
