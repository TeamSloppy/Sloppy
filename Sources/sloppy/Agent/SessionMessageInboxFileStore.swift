import Foundation
import Protocols

/// Owned by CoreService; an accepted receipt always follows an atomic write.
final class SessionMessageInboxFileStore {
    enum State: String, Codable, Sendable { case queued, processing, delivered, failed, interrupted }
    struct Entry: Codable, Sendable {
        var id: String
        var agentId: String
        var sessionId: String
        var request: AgentSessionPostMessageRequest
        var origin: AgentSessionPeerOrigin?
        var uiSnapshot: AgentUISurfaceSnapshot?
        var uiSubmission: AgentUISubmission?
        var state: State = .queued
        var error: String?
        // Optional so existing queues decode unchanged and older Core versions can still read them.
        var recordedOnly: Bool?
        var steersActiveTurn: Bool?
        var goalID: String?
        var goalRevision: Date?
        var receiptState: String { recordedOnly == true ? "recorded" : state.rawValue }
    }

    private let entriesURL: URL
    private let scopesURL: URL
    private(set) var scopes: [String: [String]]
    private(set) var entries: [Entry]

    init(root: URL) throws {
        let directory = root.appendingPathComponent("session-messages", isDirectory: true)
        entriesURL = directory.appendingPathComponent("inbox-entries", isDirectory: true)
        scopesURL = directory.appendingPathComponent("worker-scopes.json")
        scopes = FileManager.default.fileExists(atPath: scopesURL.path)
            ? try JSONDecoder().decode([String: [String]].self, from: Data(contentsOf: scopesURL)) : [:]
        entries = try Self.loadEntries(directory: entriesURL, legacyURL: directory.appendingPathComponent("inbox.json"))
    }

    private static func loadEntries(directory: URL, legacyURL: URL) throws -> [Entry] {
        let manager = FileManager.default
        let decoder = JSONDecoder()
        if manager.fileExists(atPath: directory.path) {
            let files = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
                .filter { $0.pathExtension == "json" }
            let indexedFiles = try files.map { file in
                guard let index = Int(file.deletingPathExtension().lastPathComponent) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                return (index, file)
            }.sorted { $0.0 < $1.0 }
            return try indexedFiles.enumerated().map { position, item in
                guard position == item.0 else { throw CocoaError(.fileReadCorruptFile) }
                return try decoder.decode(Entry.self, from: Data(contentsOf: item.1))
            }
        }
        guard manager.fileExists(atPath: legacyURL.path) else { return [] }

        let legacy = try decoder.decode([Entry].self, from: Data(contentsOf: legacyURL))
        // Publish the directory only after every legacy entry has been written, keeping FIFO order.
        let staging = directory.deletingLastPathComponent()
            .appendingPathComponent(".inbox-migration-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: staging) }
        for (index, entry) in legacy.enumerated() {
            try write(entry, at: index, directory: staging)
        }
        try manager.moveItem(at: staging, to: directory)
        return legacy
    }

    private static func write(_ entry: Entry, at index: Int, directory: URL) throws {
        let file = directory.appendingPathComponent("\(index).json")
        try JSONEncoder().encode(entry).write(to: file, options: .atomic)
    }

    private func changeEntry(id: String, _ change: (inout Entry) -> Void) throws {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        var entry = entries[index]
        change(&entry)
        try Self.write(entry, at: index, directory: entriesURL)
        entries[index] = entry
    }

    func enqueue(_ entry: Entry) throws -> Entry {
        if let existing = entries.first(where: { $0.id == entry.id }) {
            var request = existing.request
            request.acknowledgeAfterPersistence = entry.request.acknowledgeAfterPersistence
            guard existing.agentId == entry.agentId, existing.sessionId == entry.sessionId,
                  existing.goalID == entry.goalID, existing.goalRevision == entry.goalRevision,
                  request == entry.request, existing.uiSubmission == entry.uiSubmission,
                  existing.origin?.agentId == entry.origin?.agentId,
                  existing.origin?.sessionId == entry.origin?.sessionId else { throw PeerSessionMessageError.conflict }
            return existing
        }
        try FileManager.default.createDirectory(at: entriesURL, withIntermediateDirectories: true)
        try Self.write(entry, at: entries.count, directory: entriesURL)
        entries.append(entry)
        return entry
    }

    func rememberScope(sessionID: String, toolIDs: Set<String>) throws {
        var next = scopes
        next[sessionID] = toolIDs.sorted()
        try FileManager.default.createDirectory(at: scopesURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: scopesURL, options: .atomic)
        scopes = next
    }

    func update(id: String, state: State, error: String? = nil) throws {
        try changeEntry(id: id) { entry in
            entry.state = state
            entry.error = error
        }
    }

    func recordWithoutRun(id: String) throws {
        try changeEntry(id: id) { entry in
            entry.state = .delivered
            entry.recordedOnly = true
            entry.error = nil
        }
    }
}

enum PeerSessionMessageError: Error {
    case conflict, invalidArguments, chainLimit, selfMessage, workerUnavailable
    var code: String {
        switch self {
        case .conflict: "message_id_conflict"
        case .invalidArguments: "invalid_arguments"
        case .chainLimit: "message_chain_limit"
        case .selfMessage: "self_message"
        case .workerUnavailable: "worker_scope_unavailable"
        }
    }
    var description: String {
        switch self {
        case .conflict: "This messageId was already used for a different delivery."
        case .invalidArguments: "A valid target, nonempty content and an optional UUID messageId are required."
        case .chainLimit: "This automatic message chain has reached eight deliveries. Wait for a new user turn."
        case .selfMessage: "Use the current context directly; a session cannot message itself."
        case .workerUnavailable: "The worker's original execution scope is unavailable."
        }
    }
}
