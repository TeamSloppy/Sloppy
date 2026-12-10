public struct WorktreeStorageStatus: Decodable, Sendable {
    public let limitGB: Int
    public let usedBytes: Int64
}

public struct WorktreeStorageCleanup: Decodable, Sendable {
    public let storage: WorktreeStorageStatus
    public let removedCount: Int
}
