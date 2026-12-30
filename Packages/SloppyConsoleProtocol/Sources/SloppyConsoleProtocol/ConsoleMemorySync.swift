import Foundation
import Crypto

/// Console only handles opaque records. A deletion keeps its record ID and version permanently.
public struct ConsoleMemoryChange: Codable, Equatable, Sendable {
    public let recordID: UUID
    public let operationID: UUID
    public let baseVersion: Int64
    public let deleted: Bool
    public let sealed: Data

    public init(recordID: UUID, operationID: UUID, baseVersion: Int64, deleted: Bool, sealed: Data) {
        self.recordID = recordID
        self.operationID = operationID
        self.baseVersion = baseVersion
        self.deleted = deleted
        self.sealed = sealed
    }
}

public struct ConsoleMemoryRecord: Codable, Equatable, Sendable {
    public let version: Int64
    public let change: ConsoleMemoryChange

    public init(version: Int64, change: ConsoleMemoryChange) {
        self.version = version
        self.change = change
    }
}

public struct ConsoleMemoryRequest: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable { case status, create, exchange, erase }
    public let action: Action
    public let accountID: UUID
    public let generation: UUID?
    public let after: Int64
    public let changes: [ConsoleMemoryChange]
    public let publicKey: Data?
    public let nonce: UUID
    public let timestamp: Int64

    public init(
        action: Action, accountID: UUID, generation: UUID? = nil, after: Int64 = 0,
        changes: [ConsoleMemoryChange] = [], publicKey: Data? = nil, now: Date = Date()
    ) {
        self.action = action
        self.accountID = accountID
        self.generation = generation
        self.after = after
        self.changes = changes
        self.publicKey = publicKey
        nonce = UUID()
        timestamp = Int64(now.timeIntervalSince1970)
    }

    public func signatureData() throws -> Data {
        try Data("sloppy.memory.v1/vault\n".utf8) + ConsoleWire.encode(self)
    }
}

/// A personal Console session proves the owner. The device signs every request. Reading/modifying
/// records additionally requires the user's sync key, independent of host or Mesh permissions.
public struct SignedMemoryRequest: Codable, Sendable {
    public let request: ConsoleMemoryRequest
    public let vaultSignature: Data?
    public let deviceID: UUID
    public let deviceSignature: Data

    public init(request: ConsoleMemoryRequest, vaultSignature: Data?, deviceID: UUID, privateKey: Data) throws {
        self.request = request
        self.vaultSignature = vaultSignature
        self.deviceID = deviceID
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: privateKey)
        deviceSignature = try key.signature(for: Self.input(deviceID, request))
    }

    private static func input(_ deviceID: UUID, _ request: ConsoleMemoryRequest) throws -> Data {
        try Data("sloppy.memory.v1/device/\(deviceID)\n".utf8) + ConsoleWire.encode(request)
    }

    public func authorized(deviceKey: Data, now: Date) throws -> Bool {
        guard abs(now.timeIntervalSince1970 - Double(request.timestamp)) <= 300 else { return false }
        let key = try Curve25519.Signing.PublicKey(rawRepresentation: deviceKey)
        return try key.isValidSignature(deviceSignature, for: Self.input(deviceID, request))
    }

    public func authorized(vaultKey: Data) throws -> Bool {
        guard let vaultSignature, let key = try? Curve25519.Signing.PublicKey(rawRepresentation: vaultKey) else {
            return false
        }
        return try key.isValidSignature(vaultSignature, for: request.signatureData())
    }
}

public struct ConsoleMemoryPage: Codable, Equatable, Sendable {
    public let generation: UUID?
    public let publicKey: Data?
    public let cursor: Int64
    public let records: [ConsoleMemoryRecord]
    public let hasMore: Bool

    public init(
        generation: UUID? = nil, publicKey: Data? = nil, cursor: Int64 = 0,
        records: [ConsoleMemoryRecord] = [], hasMore: Bool = false
    ) {
        self.generation = generation
        self.publicKey = publicKey
        self.cursor = cursor
        self.records = records
        self.hasMore = hasMore
    }
}
