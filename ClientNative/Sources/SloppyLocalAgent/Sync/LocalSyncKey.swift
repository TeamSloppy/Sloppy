import Foundation
import Crypto
import SloppyConsoleProtocol

/// The recovery code is randomly generated, never a user-chosen password.
/// A device must possess it as well as an authorized personal Console session.
struct LocalSyncKey: Sendable {
    let accountID: UUID
    let secret: Data
    private let signingKey: Curve25519.Signing.PrivateKey
    private let encryptionKey: SymmetricKey

    init(accountID: UUID, secret: Data) throws {
        guard secret.count == 32 else { throw LocalFailure.recoveryKey }
        self.accountID = accountID
        self.secret = secret
        func derive(_ label: String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(
                inputKeyMaterial: SymmetricKey(data: secret),
                salt: Data(accountID.uuidString.utf8), info: Data("sloppy.memory.v1/\(label)".utf8),
                outputByteCount: 32
            )
        }
        signingKey = try Curve25519.Signing.PrivateKey(rawRepresentation: derive("signing").withUnsafeBytes { Data($0) })
        encryptionKey = derive("encryption")
    }

    init(accountID: UUID, code: String) throws {
        let cleaned = code.filter { !$0.isWhitespace }
        guard let data = Data(base64Encoded: cleaned) else { throw LocalFailure.recoveryKey }
        try self.init(accountID: accountID, secret: data)
    }

    static func generate(for accountID: UUID) throws -> Self {
        try Self(accountID: accountID, secret: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
    }

    var publicKey: Data { signingKey.publicKey.rawRepresentation }
    var recoveryCode: String { secret.base64EncodedString() }

    func sign(_ request: ConsoleMemoryRequest) throws -> Data {
        guard request.accountID == accountID else { throw LocalFailure.wrongAccount }
        return try signingKey.signature(for: request.signatureData())
    }

    private func context(_ generation: UUID, _ id: UUID, _ operation: UUID, _ base: Int64, _ deleted: Bool) -> Data {
        Data("sloppy.memory.v1/\(accountID)/\(generation)/\(id)/\(operation)/\(base)/\(deleted)".utf8)
    }

    func seal(_ record: LocalRecord, generation: UUID) throws -> ConsoleMemoryChange {
        guard let operation = record.pending else { throw LocalFailure.invalidChange }
        let deleted = record.value == nil
        let box = try AES.GCM.seal(
            JSONEncoder().encode(record.value), using: encryptionKey,
            authenticating: context(generation, record.id, operation, record.version, deleted)
        )
        guard let sealed = box.combined else { throw LocalFailure.invalidChange }
        return ConsoleMemoryChange(
            recordID: record.id, operationID: operation, baseVersion: record.version,
            deleted: deleted, sealed: sealed
        )
    }

    func open(_ change: ConsoleMemoryChange, generation: UUID) throws -> LocalItem? {
        let aad = context(generation, change.recordID, change.operationID, change.baseVersion, change.deleted)
        guard let box = try? AES.GCM.SealedBox(combined: change.sealed),
              let data = try? AES.GCM.open(box, using: encryptionKey, authenticating: aad) else {
            throw LocalFailure.invalidChange
        }
        let item = try JSONDecoder().decode(LocalItem?.self, from: data)
        guard change.deleted ? item == nil : item?.id == change.recordID else { throw LocalFailure.invalidChange }
        try item?.validate()
        return item
    }
}
