import Foundation

public struct WorktreeStorageLimit: Codable, Sendable {
    public let limitGB: Int

    public init(limitGB: Int) {
        self.limitGB = limitGB
    }
}

public struct WorktreeStorageStatus: Codable, Sendable {
    public let limitGB: Int
    public let usedBytes: Int64

    public init(limitGB: Int, usedBytes: Int64) {
        self.limitGB = limitGB
        self.usedBytes = usedBytes
    }
}

public struct WorktreeStorageCleanup: Codable, Sendable {
    public let storage: WorktreeStorageStatus
    public let removedCount: Int

    public init(storage: WorktreeStorageStatus, removedCount: Int) {
        self.storage = storage
        self.removedCount = removedCount
    }
}
