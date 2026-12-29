import AgentRuntime
import Foundation
import Logging
import Protocols

public final class AgentSessionFileStore: @unchecked Sendable {
    public enum StoreError: Error, CustomStringConvertible {
        case invalidAgentID
        case invalidSessionID
        case agentNotFound
        case sessionNotFound
        case sessionFileNotFound(agentID: String, sessionID: String, agentsRoot: String)
        case sessionEventsEmpty(agentID: String, sessionID: String, lineCount: Int, filePath: String)
        case invalidPayload

        public var description: String {
            switch self {
            case .invalidAgentID: return "invalidAgentID"
            case .invalidSessionID: return "invalidSessionID"
            case .agentNotFound: return "agentNotFound"
            case .sessionNotFound: return "sessionNotFound"
            case .sessionFileNotFound(let a, let s, let root):
                return "sessionFileNotFound(agent=\(a), session=\(s), agentsRoot=\(root))"
            case .sessionEventsEmpty(let a, let s, let lc, let fp):
                return "sessionEventsEmpty(agent=\(a), session=\(s), lines=\(lc), file=\(fp))"
            case .invalidPayload: return "invalidPayload"
            }
        }
    }

    private let fileManager: FileManager
    private var agentsRootURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let logger: Logger
    private static let operationLock = NSRecursiveLock()
    private static let summaryCacheSchemaVersion = 5
    private static let decodedEventsCacheLimit = 8

    /// Decoded journal of a recently used session, valid only while the file still has the same fingerprint.
    /// Without it every tool call re-read and re-decoded the whole journal several times under `operationLock`.
    private struct DecodedEventsCache {
        var byteCount: Int
        var modifiedAt: TimeInterval
        var events: [AgentSessionEvent]
    }
    private var decodedEventsCache: [String: DecodedEventsCache] = [:]
    private var decodedEventsCacheOrder: [String] = []

    public init(agentsRootURL: URL, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        self.agentsRootURL = agentsRootURL
        var logger = Logger(label: "sloppy.session.store")
        if ProcessInfo.processInfo.environment["SLOPPY_QUIET_LOGS"] == "1" {
            logger.logLevel = .critical
        }
        self.logger = logger

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
    }

    public func updateAgentsRootURL(_ url: URL) {
        withLock {
            self.agentsRootURL = url
        }
    }

    public func listSessions(
        agentID: String,
        includeHeartbeat: Bool = false,
        limit: Int? = nil,
        offset: Int = 0,
        expectedRootURL: URL? = nil
    ) throws -> [AgentSessionSummary] {
        let (normalizedAgentID, root, sessionFiles) = try withLock { () throws -> (String, URL, [URL]) in
            if let expectedRootURL, agentsRootURL != expectedRootURL { throw CancellationError() }
            let normalizedAgentID = try self.normalizedAgentID(agentID)
            let sessionsDirectory = try sessionsDirectoryURL(agentID: normalizedAgentID, createIfMissing: false)

            guard fileManager.fileExists(atPath: sessionsDirectory.path) else {
                return (normalizedAgentID, agentsRootURL, [URL]())
            }
            try migrateLegacySessions(in: sessionsDirectory)

            let resolver = try sessionPathResolver(agentID: normalizedAgentID)
            let canonicalFiles = resolver.canonicalSessionFiles()
            let legacyFiles = try fileManager.contentsOfDirectory(
                at: sessionsDirectory,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ).filter { $0.pathExtension == "jsonl" }
            return (normalizedAgentID, agentsRootURL, canonicalFiles + legacyFiles)
        }
        var seenSessionIDs = Set<String>()
        var summaries: [AgentSessionSummary] = []
        let scanDecoder = JSONDecoder()
        scanDecoder.dateDecodingStrategy = .iso8601
        for file in sessionFiles {
            let sessionID = file.lastPathComponent == "session.jsonl"
                ? AgentSessionPathResolver.sessionID(fromCanonicalSessionFile: file)
                : file.deletingPathExtension().lastPathComponent
            guard seenSessionIDs.insert(sessionID).inserted else { continue }
            // Snapshots are replaced atomically and checked against the journal fingerprint.
            // Their disk reads can run alongside writes to other chats.
            let snapshot = try? readSummarySnapshot(fileURL: file, using: scanDecoder)
            let summary: AgentSessionSummary? = try withLock {
                guard agentsRootURL == root else { throw CancellationError() }
                if let snapshot { return snapshot.summary }
                return try? loadSessionSummary(agentID: normalizedAgentID, sessionID: sessionID, fileURL: file)
            }
            if let summary, includeHeartbeat || summary.kind != .heartbeat {
                summaries.append(summary)
            }
        }
        let sorted = summaries.sorted { $0.updatedAt > $1.updatedAt }
        return Self.paginated(sorted, limit: limit, offset: offset)
    }

    public func createSession(
        agentID: String,
        request: AgentSessionCreateRequest,
        createdAt: Date = Date(),
        importedSessionID: String? = nil
    ) throws -> AgentSessionSummary {
        try withLock {
            let normalizedAgentID = try normalizedAgentID(agentID)
            let normalizedParentSessionID = try normalizedOptionalSessionID(request.parentSessionId)
            let checkpointSessionID = try normalizedOptionalSessionID(request.checkpointSessionId)
            _ = try sessionsDirectoryURL(agentID: normalizedAgentID, createIfMissing: true)
            let resolver = try sessionPathResolver(agentID: normalizedAgentID)

            let sessionID = try importedSessionID.map { try normalizedSessionID($0) } ?? "session-\(UUID().uuidString.lowercased())"
            if importedSessionID != nil, let existing = sessionFileURL(agentID: normalizedAgentID, sessionID: sessionID), fileManager.fileExists(atPath: existing.path) {
                return try loadSession(agentID: normalizedAgentID, sessionID: sessionID).summary
            }
            let trimmedTitle = request.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let title: String
            let titleIsAutomatic: Bool
            if let trimmedTitle, !trimmedTitle.isEmpty {
                title = trimmedTitle
                titleIsAutomatic = false
            } else {
                title = AgentSessionTitleGenerator.fallbackTitle
                titleIsAutomatic = true
            }

            let projectIdMeta: String? = {
                guard let raw = request.projectId?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
                    return nil
                }
                return raw
            }()
            let taskIdMeta: String? = {
                guard let raw = request.taskId?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
                    return nil
                }
                return raw
            }()
            let workspaceIdMeta: String? = {
                guard let raw = request.workspaceId?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
                    return nil
                }
                return raw
            }()

            let createdEvent = AgentSessionEvent(
                agentId: normalizedAgentID,
                sessionId: sessionID,
                type: .sessionCreated,
                createdAt: createdAt,
                metadata: AgentSessionMetadataEvent(
                    title: title,
                    parentSessionId: normalizedParentSessionID,
                    checkpointSessionId: checkpointSessionID,
                    kind: request.kind,
                    projectId: projectIdMeta,
                    taskId: taskIdMeta,
                    workspaceId: workspaceIdMeta,
                    titleIsAutomatic: titleIsAutomatic
                )
            )

            let location = resolver.canonicalLocation(sessionID: sessionID, createdAt: createdAt)
            try fileManager.createDirectory(at: location.directoryURL, withIntermediateDirectories: true)
            let fileURL = location.sessionFileURL
            try append(events: [createdEvent], to: fileURL, createIfMissing: true)
            return try refreshSummaryCache(agentID: normalizedAgentID, sessionID: sessionID, fileURL: fileURL)
        }
    }

    @discardableResult
    public func deleteExpiredSessions(
        agentIDs: [String],
        olderThan cutoffDate: Date,
        protectedSessionIDs: Set<String> = []
    ) throws -> [AgentSessionSummary] {
        try withLock {
            var deleted: [AgentSessionSummary] = []
            for agentID in agentIDs {
                let normalizedAgentID = try normalizedAgentID(agentID)
                let summaries = try listSessions(agentID: normalizedAgentID, includeHeartbeat: true)
                let longChatIDs = Set(summaries.filter { $0.kind == .longChat }.map(\.id))
                for summary in summaries where summary.kind != .longChat && !protectedSessionIDs.contains(summary.id) && summary.parentSessionId.map(longChatIDs.contains) != true && summary.updatedAt < cutoffDate {
                    try deleteSession(agentID: normalizedAgentID, sessionID: summary.id)
                    deleted.append(summary)
                }
            }
            return deleted
        }
    }

    public func loadSession(agentID: String, sessionID: String) throws -> AgentSessionDetail {
        try withLock {
            let normalizedAgentID = try normalizedAgentID(agentID)
            let normalizedSessionID = try normalizedSessionID(sessionID)
            let events = try readEvents(agentID: normalizedAgentID, sessionID: normalizedSessionID)
            let summary = summaryForSession(agentID: normalizedAgentID, sessionID: normalizedSessionID, events: events)
            return AgentSessionDetail(summary: summary, events: history(events, for: summary))
        }
    }

    private func history(_ events: [AgentSessionEvent], for summary: AgentSessionSummary) -> [AgentSessionEvent] {
        // A workflow resumes its worker after the last recorded event ID. Chat
        // history also accepts backfilled messages, displayed chronologically.
        summary.kind == .worker ? events : events.sorted { $0.createdAt < $1.createdAt }
    }

    public func deleteSessionIfExpired(agentID: String, sessionID: String, olderThan cutoffDate: Date) throws -> Bool {
        try withLock {
            let summary: AgentSessionSummary
            do {
                summary = try loadSessionSummary(agentID: agentID, sessionID: sessionID)
            } catch StoreError.sessionNotFound {
                return false
            }
            guard summary.updatedAt < cutoffDate, summary.kind != .longChat else { return false }
            if let parentID = summary.parentSessionId,
               (try? loadSessionSummary(agentID: agentID, sessionID: parentID))?.kind == .longChat {
                return false
            }
            try deleteSession(agentID: agentID, sessionID: sessionID)
            return true
        }
    }

    public func loadSessionSummary(agentID: String, sessionID: String) throws -> AgentSessionSummary {
        try withLock {
            let agentID = try normalizedAgentID(agentID)
            let sessionID = try normalizedSessionID(sessionID)
            guard let fileURL = sessionFileURL(agentID: agentID, sessionID: sessionID),
                  fileManager.fileExists(atPath: fileURL.path) else { throw StoreError.sessionNotFound }
            return try loadSessionSummary(agentID: agentID, sessionID: sessionID, fileURL: fileURL)
        }
    }

    /// Read only the requested tail of the append-only log. The summary/control
    /// snapshot is maintained on writes; old caches are upgraded once.
    public func loadSessionPage(
        agentID: String, sessionID: String, limit: Int, before: String? = nil
    ) throws -> AgentSessionDetail {
        try withLock {
            let agentID = try normalizedAgentID(agentID)
            let sessionID = try normalizedSessionID(sessionID)
            guard (1...200).contains(limit) else { throw StoreError.invalidPayload }
            guard let fileURL = sessionFileURL(agentID: agentID, sessionID: sessionID),
                  fileManager.fileExists(atPath: fileURL.path) else { throw StoreError.sessionNotFound }
            let handle = try FileHandle(forReadingFrom: fileURL)
            defer { try? handle.close() }
            let fileEnd = try handle.seekToEnd()
            let end: UInt64
            if let before {
                guard let offset = UInt64(before), offset <= fileEnd else { throw StoreError.invalidPayload }
                if offset > 0 {
                    try handle.seek(toOffset: offset - 1)
                    guard try handle.read(upToCount: 1) == Data([0x0A]) else { throw StoreError.invalidPayload }
                }
                end = offset
            } else {
                end = fileEnd
            }
            let rows = try readEventTail(handle: handle, end: end, count: limit + 1)
            let selected = Array(rows.prefix(limit))
            let hasMore = rows.count > limit
            let cache = try loadSummarySnapshot(agentID: agentID, sessionID: sessionID, fileURL: fileURL)
            let events = history(selected.reversed().map(\.event), for: cache.summary)
            // Return resolutions only for request rows in this page, not the entire index.
            let inputResponses = events.compactMap { event in
                event.inputRequest.flatMap { cache.inputResponsesByRequestID[$0.id] }
            }
            return AgentSessionDetail(
                summary: cache.summary,
                events: events,
                historyPage: AgentSessionHistoryPage(
                    nextBefore: hasMore ? selected.last.map { String($0.offset) } : nil,
                    hasMore: hasMore
                ),
                stateEvents: cache.stateEvents + inputResponses
            )
        }
    }

    public func loadSessionStatus(agentID: String, sessionID: String) throws -> AgentSessionStatus {
        try withLock {
            let agentID = try normalizedAgentID(agentID)
            let sessionID = try normalizedSessionID(sessionID)
            guard let fileURL = sessionFileURL(agentID: agentID, sessionID: sessionID),
                  fileManager.fileExists(atPath: fileURL.path) else { throw StoreError.sessionNotFound }
            let cache = try loadSummarySnapshot(agentID: agentID, sessionID: sessionID, fileURL: fileURL)
            let status = cache.stateEvents.last { $0.runStatus != nil }
            return AgentSessionStatus(
                runStage: status?.runStatus?.stage,
                runStatusEventId: status?.id,
                hasPendingInputRequest: cache.stateEvents.contains { $0.inputRequest != nil }
            )
        }
    }

    private func readEventTail(
        handle: FileHandle, end: UInt64, count: Int
    ) throws -> [(offset: UInt64, event: AgentSessionEvent)] {
        var position = end
        var pending = Data()
        var rows: [(offset: UInt64, event: AgentSessionEvent)] = []
        while position > 0 {
            let size = Int(min(position, 64 * 1_024))
            position -= UInt64(size)
            try handle.seek(toOffset: position)
            var block = try handle.read(upToCount: size) ?? Data()
            guard block.count == size else { throw StoreError.invalidPayload }
            block.append(pending)
            var lineEnd = block.endIndex
            for index in block.indices.reversed() where block[index] == 0x0A {
                let start = index + 1
                if start < lineEnd,
                   let event = try? decoder.decode(AgentSessionEvent.self, from: block.subdata(in: start..<lineEnd)) {
                    rows.append((position + UInt64(start), event))
                    if rows.count == count { return rows }
                }
                lineEnd = index
            }
            pending = block.subdata(in: 0..<lineEnd)
        }
        if !pending.isEmpty, let event = try? decoder.decode(AgentSessionEvent.self, from: pending) {
            rows.append((0, event))
        }
        return rows
    }

    public func sessionFilePath(agentID: String, sessionID: String) throws -> String {
        try withLock {
            let normalizedAgentID = try normalizedAgentID(agentID)
            let normalizedSessionID = try normalizedSessionID(sessionID)
            guard let fileURL = sessionFileURL(agentID: normalizedAgentID, sessionID: normalizedSessionID),
                  fileManager.fileExists(atPath: fileURL.path) else {
                throw StoreError.sessionNotFound
            }
            return fileURL.standardizedFileURL.path
        }
    }

    @discardableResult
    public func appendEvents(agentID: String, sessionID: String, events: [AgentSessionEvent]) throws -> AgentSessionSummary {
        try withLock {
            let normalizedAgentID = try normalizedAgentID(agentID)
            let normalizedSessionID = try normalizedSessionID(sessionID)
            guard !events.isEmpty else {
                throw StoreError.invalidPayload
            }

            guard let fileURL = sessionFileURL(agentID: normalizedAgentID, sessionID: normalizedSessionID),
                  fileManager.fileExists(atPath: fileURL.path) else {
                throw StoreError.sessionNotFound
            }

            let cachedBeforeAppend = cachedDecodedEvents(for: fileURL)
            try append(events: events, to: fileURL, createIfMissing: false)
            if let cachedBeforeAppend {
                // Cache what a re-read would produce: the journal stores dates with second precision.
                if let persisted = try? events.map({ try decoder.decode(AgentSessionEvent.self, from: encoder.encode($0)) }) {
                    storeDecodedEvents(cachedBeforeAppend + persisted, for: fileURL)
                } else {
                    invalidateDecodedEvents(for: fileURL)
                }
            }
            return try refreshSummaryCache(agentID: normalizedAgentID, sessionID: normalizedSessionID, fileURL: fileURL)
        }
    }

    /// Upgrade only the creation metadata, retaining message IDs, timestamps and unknown journal fields.
    @discardableResult
    public func promoteToLongChat(agentID: String, sessionID: String) throws -> AgentSessionSummary {
        try withLock {
            let detail = try loadSession(agentID: agentID, sessionID: sessionID)
            if detail.summary.kind == .longChat { return detail.summary }
            guard detail.summary.kind == .chat, detail.summary.parentSessionId == nil,
                  detail.summary.taskId == nil, detail.summary.workspaceId == nil,
                  let fileURL = sessionFileURL(agentID: agentID, sessionID: sessionID) else {
                throw StoreError.invalidPayload
            }
            let data = try Data(contentsOf: fileURL)
            guard let content = String(data: data, encoding: .utf8) else { throw StoreError.invalidPayload }
            var lines = content.components(separatedBy: "\n")
            var changed = false
            for i in lines.indices where !lines[i].isEmpty {
                guard var record = try JSONSerialization.jsonObject(with: Data(lines[i].utf8)) as? [String: Any],
                      record["type"] as? String == AgentSessionEventType.sessionCreated.rawValue,
                      var metadata = record["metadata"] as? [String: Any] else { continue }
                metadata["kind"] = AgentSessionKind.longChat.rawValue
                record["metadata"] = metadata
                lines[i] = String(decoding: try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]), as: UTF8.self)
                changed = true
            }
            guard changed else { throw StoreError.invalidPayload }
            try Data(lines.joined(separator: "\n").utf8).write(to: fileURL, options: .atomic)
            invalidateDecodedEvents(for: fileURL)
            return try refreshSummaryCache(agentID: agentID, sessionID: sessionID, fileURL: fileURL)
        }
    }

    /// Change the title in the journal's creation record.
    public func renameSession(agentID: String, sessionID: String, title: String) throws -> AgentSessionSummary {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 200 else { throw StoreError.invalidPayload }
        return try updateSessionCreationMetadata(agentID: agentID, sessionID: sessionID) {
            $0["title"] = title
            $0["titleIsAutomatic"] = false
        }
    }

    public func attachSessionWorkspace(
        agentID: String, sessionID: String, workspaceID: String
    ) throws -> AgentSessionSummary {
        try updateSessionCreationMetadata(agentID: agentID, sessionID: sessionID) { metadata in
            var seen = Set<String>()
            let primary = metadata["workspaceId"] as? String
            let linked = ([primary].compactMap { $0 } + (metadata["workspaceIds"] as? [String] ?? []) + [workspaceID])
                .filter { seen.insert($0).inserted }
            metadata["workspaceId"] = linked.first ?? workspaceID
            metadata["workspaceIds"] = linked
        }
    }

    private func updateSessionCreationMetadata(
        agentID: String,
        sessionID: String,
        update: (inout [String: Any]) -> Void
    ) throws -> AgentSessionSummary {
        try withLock {
            let agentID = try normalizedAgentID(agentID)
            let sessionID = try normalizedSessionID(sessionID)
            _ = try loadSession(agentID: agentID, sessionID: sessionID)
            guard let fileURL = sessionFileURL(agentID: agentID, sessionID: sessionID),
                  let content = String(data: try Data(contentsOf: fileURL), encoding: .utf8) else {
                throw StoreError.invalidPayload
            }
            var lines = content.components(separatedBy: "\n")
            var changed = false
            for index in lines.indices where !lines[index].isEmpty {
                guard var record = try JSONSerialization.jsonObject(with: Data(lines[index].utf8)) as? [String: Any],
                      record["type"] as? String == AgentSessionEventType.sessionCreated.rawValue,
                      var metadata = record["metadata"] as? [String: Any] else { continue }
                update(&metadata)
                record["metadata"] = metadata
                lines[index] = String(decoding: try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]), as: UTF8.self)
                changed = true
            }
            guard changed else { throw StoreError.invalidPayload }
            try Data(lines.joined(separator: "\n").utf8).write(to: fileURL, options: .atomic)
            invalidateDecodedEvents(for: fileURL)
            return try refreshSummaryCache(agentID: agentID, sessionID: sessionID, fileURL: fileURL)
        }
    }

    public func deleteSession(agentID: String, sessionID: String) throws {
        try withLock {
            let normalizedAgentID = try normalizedAgentID(agentID)
            let normalizedSessionID = try normalizedSessionID(sessionID)

            guard let resolver = try? sessionPathResolver(agentID: normalizedAgentID),
                  let location = resolver.existingLocation(sessionID: normalizedSessionID) else {
                throw StoreError.sessionNotFound
            }

            try fileManager.removeItem(at: location.sessionFileURL)
            invalidateDecodedEvents(for: location.sessionFileURL)
            resolver.forgetCachedDirectory(sessionID: normalizedSessionID)

            if !location.isLegacy {
                try? fileManager.removeItem(at: location.directoryURL)
                return
            }

            try? fileManager.removeItem(at: location.summaryURL)
            try? fileManager.removeItem(at: location.sidecarURL)

            if fileManager.fileExists(atPath: location.assetsURL.path) {
                try fileManager.removeItem(at: location.assetsURL)
            }
        }
    }

    public func incrementUserTurnCount(agentID: String, sessionID: String) throws -> Int {
        try withLock {
            let normalizedAgentID = try normalizedAgentID(agentID)
            let normalizedSessionID = try normalizedSessionID(sessionID)
            let prior = try readUserTurnCount(agentID: normalizedAgentID, sessionID: normalizedSessionID)
            let next = prior + 1
            try writeUserTurnCount(agentID: normalizedAgentID, sessionID: normalizedSessionID, count: next)
            return next
        }
    }

    public func resetUserTurnCount(agentID: String, sessionID: String) throws {
        try withLock {
            let normalizedAgentID = try normalizedAgentID(agentID)
            let normalizedSessionID = try normalizedSessionID(sessionID)
            try writeUserTurnCount(agentID: normalizedAgentID, sessionID: normalizedSessionID, count: 0)
        }
    }

    private struct AgentSessionSidecar: Codable {
        var userTurnCount: Int
        var contextCheckpoint: TranscriptContextCheckpoint?
    }

    public func contextCheckpoint(agentID: String, sessionID: String) -> TranscriptContextCheckpoint? {
        withLock {
            guard let agentID = try? normalizedAgentID(agentID),
                  let sessionID = try? normalizedSessionID(sessionID) else { return nil }
            return try? readSidecar(agentID: agentID, sessionID: sessionID).contextCheckpoint
        }
    }

    public func saveContextCheckpoint(
        _ checkpoint: TranscriptContextCheckpoint, agentID: String, sessionID: String
    ) throws {
        try withLock {
            let agentID = try normalizedAgentID(agentID)
            let sessionID = try normalizedSessionID(sessionID)
            guard let journal = sessionFileURL(agentID: agentID, sessionID: sessionID),
                  fileManager.fileExists(atPath: journal.path),
                  let url = sessionSidecarURL(agentID: agentID, sessionID: sessionID) else {
                throw StoreError.sessionNotFound
            }
            var sidecar = try readSidecar(agentID: agentID, sessionID: sessionID)
            sidecar.contextCheckpoint = checkpoint
            try encoder.encode(sidecar).write(to: url, options: .atomic)
        }
    }

    private func sessionSidecarURL(agentID: String, sessionID: String) -> URL? {
        guard let resolver = try? sessionPathResolver(agentID: agentID) else {
            return nil
        }
        return resolver.existingLocation(sessionID: sessionID)?.sidecarURL
            ?? resolver.legacyLocation(sessionID: sessionID).sidecarURL
    }

    private func readSidecar(agentID: String, sessionID: String) throws -> AgentSessionSidecar {
        try readSidecar(at: sessionSidecarURL(agentID: agentID, sessionID: sessionID))
    }

    private func readSidecar(at url: URL?) throws -> AgentSessionSidecar {
        guard let url, fileManager.fileExists(atPath: url.path) else {
            return AgentSessionSidecar(userTurnCount: 0)
        }
        return try decoder.decode(AgentSessionSidecar.self, from: Data(contentsOf: url))
    }

    private func readUserTurnCount(agentID: String, sessionID: String) throws -> Int {
        max(0, try readSidecar(agentID: agentID, sessionID: sessionID).userTurnCount)
    }

    private func writeUserTurnCount(agentID: String, sessionID: String, count: Int) throws {
        guard let url = sessionSidecarURL(agentID: agentID, sessionID: sessionID) else {
            throw StoreError.agentNotFound
        }
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var sidecar = try readSidecar(agentID: agentID, sessionID: sessionID)
        sidecar.userTurnCount = max(0, count)
        let payload = try encoder.encode(sidecar)
        try payload.write(to: url, options: .atomic)
        removeSummaryCache(agentID: agentID, sessionID: sessionID)
    }

    public func persistAttachments(agentID: String, sessionID: String, uploads: [AgentAttachmentUpload]) throws -> [AgentAttachment] {
        try withLock {
            let normalizedAgentID = try normalizedAgentID(agentID)
            let normalizedSessionID = try normalizedSessionID(sessionID)

            if uploads.isEmpty {
                return []
            }

            var attachments: [AgentAttachment] = []
            for upload in uploads {
                let cleanName = sanitizeFilename(upload.name)
                let normalizedName = cleanName.isEmpty ? "attachment.bin" : cleanName
                let mimeType = upload.mimeType.trimmingCharacters(in: .whitespacesAndNewlines)
                let attachmentID = UUID().uuidString.lowercased()
                let fileName = "\(attachmentID)-\(normalizedName)"

                var relativePath: String?
                if let contentBase64 = upload.contentBase64, !contentBase64.isEmpty {
                    guard let data = Data(base64Encoded: contentBase64, options: [.ignoreUnknownCharacters]) else {
                        throw StoreError.invalidPayload
                    }

                    guard let assetsDirectory = assetsDirectoryURL(agentID: normalizedAgentID, sessionID: normalizedSessionID),
                          let agentDirectory = resolvedAgentDirectoryURL(agentID: normalizedAgentID) else {
                        throw StoreError.agentNotFound
                    }
                    try fileManager.createDirectory(at: assetsDirectory, withIntermediateDirectories: true)

                    let fileURL = assetsDirectory.appendingPathComponent(fileName)
                    try data.write(to: fileURL, options: .atomic)
                    relativePath = AgentSessionPathResolver.relativePath(from: agentDirectory, to: fileURL)
                }

                attachments.append(
                    AgentAttachment(
                        id: attachmentID,
                        name: normalizedName,
                        mimeType: mimeType.isEmpty ? "application/octet-stream" : mimeType,
                        sizeBytes: max(upload.sizeBytes, 0),
                        relativePath: relativePath
                    )
                )
            }

            return attachments
        }
    }

    public func resolveAttachmentFileURL(agentID: String, attachment: AgentAttachment) throws -> URL? {
        try withLock {
            let normalizedAgentID = try normalizedAgentID(agentID)
            guard let relativePath = attachment.relativePath?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !relativePath.isEmpty,
                  let agentDirectory = resolvedAgentDirectoryURL(agentID: normalizedAgentID) else {
                return nil
            }
            let directURL = agentDirectory.appendingPathComponent(relativePath, isDirectory: false)
            if fileManager.fileExists(atPath: directURL.path) {
                return directURL
            }

            if let migratedURL = migratedAttachmentURL(agentID: normalizedAgentID, legacyRelativePath: relativePath),
               fileManager.fileExists(atPath: migratedURL.path) {
                return migratedURL
            }
            return directURL
        }
    }

    private func withLock<T>(_ body: () throws -> T) rethrows -> T {
        Self.operationLock.lock()
        defer { Self.operationLock.unlock() }
        return try body()
    }

    private func append(events: [AgentSessionEvent], to fileURL: URL, createIfMissing: Bool) throws {
        if createIfMissing && !fileManager.fileExists(atPath: fileURL.path) {
            fileManager.createFile(atPath: fileURL.path, contents: Data(), attributes: nil)
        }

        let handle = try FileHandle(forWritingTo: fileURL)
        defer {
            try? handle.close()
        }
        try handle.seekToEnd()

        for event in events {
            var payload = try encoder.encode(event)
            payload.append(0x0A)
            try handle.write(contentsOf: payload)
        }
    }

    private func readEvents(agentID: String, sessionID: String) throws -> [AgentSessionEvent] {
        if let sessionsDirectory = try? sessionsDirectoryURL(agentID: agentID, createIfMissing: false),
           fileManager.fileExists(atPath: sessionsDirectory.path) {
            try? migrateLegacySessions(in: sessionsDirectory)
        }

        guard let fileURL = sessionFileURL(agentID: agentID, sessionID: sessionID) else {
            logger.warning(
                "Session file URL resolution failed",
                metadata: [
                    "agent_id": .string(agentID),
                    "session_id": .string(sessionID),
                    "agents_root": .string(agentsRootURL.path)
                ]
            )
            throw StoreError.sessionFileNotFound(
                agentID: agentID,
                sessionID: sessionID,
                agentsRoot: agentsRootURL.path
            )
        }

        return try readEvents(agentID: agentID, sessionID: sessionID, fileURL: fileURL)
    }

    private func readEvents(
        agentID: String, sessionID: String, fileURL: URL, cacheDecodedEvents: Bool = true
    ) throws -> [AgentSessionEvent] {
        guard fileManager.fileExists(atPath: fileURL.path) else {
            throw StoreError.sessionFileNotFound(
                agentID: agentID,
                sessionID: sessionID,
                agentsRoot: agentsRootURL.path
            )
        }

        if let cached = cachedDecodedEvents(for: fileURL) {
            return cached
        }

        let data = try Data(contentsOf: fileURL)
        guard let content = String(data: data, encoding: .utf8) else {
            throw StoreError.invalidPayload
        }

        let lines = content
            .split(whereSeparator: \.isNewline)
            .filter { line in line.contains { !$0.isWhitespace } }

        var events: [AgentSessionEvent] = []
        events.reserveCapacity(lines.count)
        for line in lines {
            guard let lineData = String(line).data(using: .utf8) else {
                continue
            }
            if let event = try? decoder.decode(AgentSessionEvent.self, from: lineData) {
                events.append(event)
            }
        }

        if events.isEmpty {
            throw StoreError.sessionEventsEmpty(
                agentID: agentID,
                sessionID: sessionID,
                lineCount: lines.count,
                filePath: fileURL.path
            )
        }

        // Journal position is the recovery cursor. A wall clock correction must never
        // move a result before its request or a workflow's saved event boundary.
        if cacheDecodedEvents {
            storeDecodedEvents(events, for: fileURL)
        }
        return events
    }

    private func cachedDecodedEvents(for fileURL: URL) -> [AgentSessionEvent]? {
        withLock {
            let key = fileURL.path
            guard let entry = decodedEventsCache[key] else { return nil }
            guard let fingerprint = try? sourceFingerprint(fileURL: fileURL),
                  fingerprint.byteCount == entry.byteCount,
                  fingerprint.modifiedAt == entry.modifiedAt else {
                decodedEventsCache.removeValue(forKey: key)
                decodedEventsCacheOrder.removeAll { $0 == key }
                return nil
            }
            return entry.events
        }
    }

    /// Journal rewrites (rename, promotion, deletion) can keep the same size within one timestamp tick,
    /// so they drop the cached copy explicitly instead of relying on the fingerprint.
    private func invalidateDecodedEvents(for fileURL: URL) {
        withLock {
            decodedEventsCache.removeValue(forKey: fileURL.path)
            decodedEventsCacheOrder.removeAll { $0 == fileURL.path }
        }
    }

    private func storeDecodedEvents(_ events: [AgentSessionEvent], for fileURL: URL) {
        withLock {
            let key = fileURL.path
            guard let fingerprint = try? sourceFingerprint(fileURL: fileURL) else {
                decodedEventsCache.removeValue(forKey: key)
                decodedEventsCacheOrder.removeAll { $0 == key }
                return
            }
            decodedEventsCache[key] = DecodedEventsCache(
                byteCount: fingerprint.byteCount,
                modifiedAt: fingerprint.modifiedAt,
                events: events
            )
            decodedEventsCacheOrder.removeAll { $0 == key }
            decodedEventsCacheOrder.append(key)
            while decodedEventsCacheOrder.count > Self.decodedEventsCacheLimit {
                decodedEventsCache.removeValue(forKey: decodedEventsCacheOrder.removeFirst())
            }
        }
    }

    private struct AgentSessionSummaryCache: Codable {
        var schemaVersion: Int
        var sourceByteCount: Int
        var sourceModifiedAt: TimeInterval
        var summary: AgentSessionSummary
        var stateEvents: [AgentSessionEvent]
        var inputResponsesByRequestID: [String: AgentSessionEvent]
    }

    private func loadSessionSummary(agentID: String, sessionID: String, fileURL: URL) throws -> AgentSessionSummary {
        if let cached = try? readSummarySnapshot(fileURL: fileURL) {
            return cached.summary
        }
        // A catalog scan should leave the decoded cache for active conversations.
        let events = try readEvents(agentID: agentID, sessionID: sessionID, fileURL: fileURL, cacheDecodedEvents: false)
        let summary = summaryForSession(agentID: agentID, sessionID: sessionID, events: events, journalURL: fileURL)
        // A readable journal is still usable when a disposable cache cannot be written.
        try? writeSummaryCache(summary, events: events, fileURL: fileURL)
        return summary
    }

    @discardableResult
    private func refreshSummaryCache(agentID: String, sessionID: String, fileURL: URL) throws -> AgentSessionSummary {
        let events = try readEvents(agentID: agentID, sessionID: sessionID, fileURL: fileURL)
        let summary = summaryForSession(agentID: agentID, sessionID: sessionID, events: events, journalURL: fileURL)
        try writeSummaryCache(summary, events: events, fileURL: fileURL)
        return summary
    }

    private func loadSummarySnapshot(agentID: String, sessionID: String, fileURL: URL) throws -> AgentSessionSummaryCache {
        if let cached = try? readSummarySnapshot(fileURL: fileURL) {
            return cached
        }
        try refreshSummaryCache(agentID: agentID, sessionID: sessionID, fileURL: fileURL)
        guard let cached = try readSummarySnapshot(fileURL: fileURL) else {
            throw StoreError.invalidPayload
        }
        return cached
    }

    private func readSummarySnapshot(fileURL: URL, using decoder: JSONDecoder? = nil) throws -> AgentSessionSummaryCache? {
        let cacheURL = Self.metadataURL("summary", forJournal: fileURL)
        guard fileManager.fileExists(atPath: cacheURL.path) else {
            return nil
        }
        let data = try Data(contentsOf: cacheURL)
        let cache = try (decoder ?? self.decoder).decode(AgentSessionSummaryCache.self, from: data)
        guard cache.schemaVersion == Self.summaryCacheSchemaVersion,
              let fingerprint = try sourceFingerprint(fileURL: fileURL),
              cache.sourceByteCount == fingerprint.byteCount,
              cache.sourceModifiedAt == fingerprint.modifiedAt else {
            return nil
        }
        return cache
    }

    private func writeSummaryCache(_ summary: AgentSessionSummary, events: [AgentSessionEvent], fileURL: URL) throws {
        let cacheURL = Self.metadataURL("summary", forJournal: fileURL)
        guard let fingerprint = try sourceFingerprint(fileURL: fileURL) else {
            return
        }
        var inputResponsesByRequestID: [String: AgentSessionEvent] = [:]
        for event in events {
            if let response = event.inputResponse { inputResponsesByRequestID[response.requestId] = event }
        }
        var stateEvents: [AgentSessionEvent] = []
        if let status = events.last(where: { $0.runStatus != nil }) { stateEvents.append(status) }
        if let request = events.last(where: { event in
            event.inputRequest.map { inputResponsesByRequestID[$0.id] == nil } ?? false
        }) { stateEvents.append(request) }
        // Parallel-agent indicators need current links/tasks, not their entire
        // transcripts. Keep only the latest event for each child/task.
        var latestLinks: [String: AgentSessionEvent] = [:]
        var latestTasks: [String: AgentSessionEvent] = [:]
        for event in events {
            if let child = event.subSession { latestLinks[child.childSessionId] = event }
            if let task = event.longChatTask { latestTasks[task.task.id] = event }
        }
        stateEvents += latestLinks.values.sorted { $0.createdAt < $1.createdAt }
        stateEvents += latestTasks.values.sorted { $0.createdAt < $1.createdAt }
        let cache = AgentSessionSummaryCache(
            schemaVersion: Self.summaryCacheSchemaVersion,
            sourceByteCount: fingerprint.byteCount,
            sourceModifiedAt: fingerprint.modifiedAt,
            summary: summary,
            stateEvents: stateEvents,
            inputResponsesByRequestID: inputResponsesByRequestID
        )
        let payload = try encoder.encode(cache)
        try payload.write(to: cacheURL, options: .atomic)
    }

    private func removeSummaryCache(agentID: String, sessionID: String) {
        guard let cacheURL = sessionSummaryCacheURL(agentID: agentID, sessionID: sessionID),
              fileManager.fileExists(atPath: cacheURL.path) else {
            return
        }
        try? fileManager.removeItem(at: cacheURL)
    }

    private func sessionSummaryCacheURL(agentID: String, sessionID: String) -> URL? {
        guard let resolver = try? sessionPathResolver(agentID: agentID) else {
            return nil
        }
        return resolver.existingLocation(sessionID: sessionID)?.summaryURL
            ?? resolver.legacyLocation(sessionID: sessionID).summaryURL
    }

    private static func metadataURL(_ name: String, forJournal fileURL: URL) -> URL {
        if fileURL.lastPathComponent == "session.jsonl" {
            return fileURL.deletingLastPathComponent().appendingPathComponent("\(name).json", isDirectory: false)
        }
        return fileURL.deletingPathExtension().appendingPathExtension("\(name).json")
    }

    private func sourceFingerprint(fileURL: URL) throws -> (byteCount: Int, modifiedAt: TimeInterval)? {
        // Not `URL.resourceValues`: a URL instance caches them, so a fingerprint taken from the same
        // URL after an append would still describe the file as it was before the write.
        let attributes = try fileManager.attributesOfItem(atPath: fileURL.path)
        guard let size = attributes[.size] as? NSNumber,
              let modifiedAt = attributes[.modificationDate] as? Date else {
            return nil
        }
        return (size.intValue, modifiedAt.timeIntervalSince1970)
    }

    private static func paginated(_ summaries: [AgentSessionSummary], limit: Int?, offset: Int) -> [AgentSessionSummary] {
        let start = min(max(0, offset), summaries.count)
        let tail = summaries[start...]
        guard let limit else {
            return Array(tail)
        }
        return Array(tail.prefix(max(0, limit)))
    }

    private func summaryForSession(
        agentID: String, sessionID: String, events: [AgentSessionEvent], journalURL: URL? = nil
    ) -> AgentSessionSummary {
        var title = "Session \(sessionID.prefix(8))"
        var parentSessionID: String?
        var kind: AgentSessionKind = .chat
        var projectID: String?
        var taskID: String?
        var workspaceID: String?
        var workspaceIDs: [String]?
        var titleIsAutomatic = false
        var userMessages: [AgentSessionMessage] = []
        var messages: [AgentSessionMessage] = []
        var createdAt = events.first?.createdAt ?? Date()
        var updatedAt = createdAt
        var messageCount = 0
        var lastPreview: String?

        for event in events {
            createdAt = min(createdAt, event.createdAt)
            updatedAt = max(updatedAt, event.createdAt)

            if event.type == .sessionCreated, let metadata = event.metadata {
                title = metadata.title
                parentSessionID = metadata.parentSessionId
                kind = metadata.kind
                projectID = metadata.projectId
                taskID = metadata.taskId
                workspaceID = metadata.workspaceId
                workspaceIDs = metadata.workspaceIds
                titleIsAutomatic = metadata.titleIsAutomatic
            }

            if let message = event.message {
                if message.role == .user {
                    userMessages.append(message)
                }
                messageCount += 1
                messages.append(message)
            }
        }

        // Only the newest message with a preview matters; scanning from the end avoids trimming every transcript line.
        for message in messages.reversed() {
            if let preview = previewText(for: message), !preview.isEmpty {
                lastPreview = preview
                break
            }
        }

        if titleIsAutomatic {
            title = AgentSessionTitleGenerator.title(for: userMessages)
        }

        let sidecarURL = journalURL.map { Self.metadataURL("sidecar", forJournal: $0) }
            ?? sessionSidecarURL(agentID: agentID, sessionID: sessionID)
        let userTurnCount = max(0, (try? readSidecar(at: sidecarURL).userTurnCount) ?? 0)

        return AgentSessionSummary(
            id: sessionID,
            agentId: agentID,
            title: title,
            parentSessionId: parentSessionID,
            createdAt: createdAt,
            updatedAt: updatedAt,
            messageCount: messageCount,
            lastMessagePreview: lastPreview,
            kind: kind,
            userTurnCount: userTurnCount,
            projectId: projectID,
            taskId: taskID,
            workspaceId: workspaceID,
            workspaceIds: workspaceIDs
        )
    }

    private func previewText(for message: AgentSessionMessage) -> String? {
        for segment in message.segments {
            if let text = segment.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                return text.count > 120 ? String(text.prefix(120)) : text
            }
            if let attachment = segment.attachment {
                return "Attachment: \(attachment.name)"
            }
        }
        return nil
    }

    private func resolvedAgentDirectoryURL(agentID: String) -> URL? {
        let regular = agentsRootURL.appendingPathComponent(agentID, isDirectory: true)
        if fileManager.fileExists(atPath: regular.path) {
            return regular
        }
        let system = agentsRootURL.appendingPathComponent(".system", isDirectory: true)
            .appendingPathComponent(agentID, isDirectory: true)
        if fileManager.fileExists(atPath: system.path) {
            return system
        }
        return nil
    }

    private func sessionsDirectoryURL(agentID: String, createIfMissing: Bool) throws -> URL {
        guard let agentDirectory = resolvedAgentDirectoryURL(agentID: agentID) else {
            throw StoreError.agentNotFound
        }

        let sessionsDirectory = agentDirectory.appendingPathComponent("sessions", isDirectory: true)
        if createIfMissing {
            try fileManager.createDirectory(at: sessionsDirectory, withIntermediateDirectories: true)
        }
        return sessionsDirectory
    }

    private func sessionFileURL(agentID: String, sessionID: String) -> URL? {
        guard let resolver = try? sessionPathResolver(agentID: agentID) else {
            return nil
        }
        return resolver.existingLocation(sessionID: sessionID)?.sessionFileURL
    }

    private func assetsDirectoryURL(agentID: String, sessionID: String) -> URL? {
        guard let resolver = try? sessionPathResolver(agentID: agentID) else {
            return nil
        }
        return resolver.existingLocation(sessionID: sessionID)?.assetsURL
    }

    private func sessionPathResolver(agentID: String) throws -> AgentSessionPathResolver {
        guard let agentDirectory = resolvedAgentDirectoryURL(agentID: agentID) else {
            throw StoreError.agentNotFound
        }
        return AgentSessionPathResolver(agentDirectoryURL: agentDirectory, fileManager: fileManager)
    }

    private func migrateLegacySessions(in sessionsDirectory: URL) throws {
        let files = try fileManager.contentsOfDirectory(
            at: sessionsDirectory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ).filter { $0.pathExtension == "jsonl" }

        let resolver = AgentSessionPathResolver(
            agentDirectoryURL: sessionsDirectory.deletingLastPathComponent(),
            fileManager: fileManager
        )

        for fileURL in files {
            let sessionID = fileURL.deletingPathExtension().lastPathComponent
            guard resolver.existingCanonicalLocation(sessionID: sessionID) == nil else {
                continue
            }

            let createdAt = legacySessionCreatedAt(fileURL: fileURL) ?? legacyFileModifiedAt(fileURL: fileURL) ?? Date()
            let destination = resolver.canonicalLocation(sessionID: sessionID, createdAt: createdAt)
            try fileManager.createDirectory(at: destination.directoryURL, withIntermediateDirectories: true)
            let legacy = resolver.legacyLocation(sessionID: sessionID)

            try moveIfPossible(from: legacy.summaryURL, to: destination.summaryURL)
            try moveIfPossible(from: legacy.sidecarURL, to: destination.sidecarURL)
            try moveIfPossible(from: legacy.acpStateURL, to: destination.acpStateURL)
            try moveIfPossible(from: legacy.assetsURL, to: destination.assetsURL)
            try moveIfPossible(from: legacy.sessionFileURL, to: destination.sessionFileURL)
        }
    }

    private func moveIfPossible(from sourceURL: URL, to destinationURL: URL) throws {
        guard fileManager.fileExists(atPath: sourceURL.path),
              !fileManager.fileExists(atPath: destinationURL.path) else {
            return
        }
        try fileManager.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fileManager.moveItem(at: sourceURL, to: destinationURL)
    }

    private func legacySessionCreatedAt(fileURL: URL) -> Date? {
        guard let data = try? Data(contentsOf: fileURL),
              let content = String(data: data, encoding: .utf8) else {
            return nil
        }

        for line in content.split(whereSeparator: \.isNewline) {
            guard line.contains(where: { !$0.isWhitespace }),
                  let lineData = String(line).data(using: .utf8),
                  let event = try? decoder.decode(AgentSessionEvent.self, from: lineData),
                  event.type == .sessionCreated else {
                continue
            }
            return event.createdAt
        }
        return nil
    }

    private func legacyFileModifiedAt(fileURL: URL) -> Date? {
        try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    private func migratedAttachmentURL(agentID: String, legacyRelativePath: String) -> URL? {
        let prefix = "sessions/"
        guard legacyRelativePath.hasPrefix(prefix) else {
            return nil
        }
        let tail = String(legacyRelativePath.dropFirst(prefix.count))
        guard let assetsRange = tail.range(of: ".assets/") else {
            return nil
        }
        let sessionID = String(tail[..<assetsRange.lowerBound])
        let fileName = String(tail[assetsRange.upperBound...])
        guard !sessionID.isEmpty,
              !fileName.isEmpty,
              let resolver = try? sessionPathResolver(agentID: agentID),
              let location = resolver.existingCanonicalLocation(sessionID: sessionID) else {
            return nil
        }
        return location.assetsURL.appendingPathComponent(fileName, isDirectory: false)
    }

    private func normalizedAgentID(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw StoreError.invalidAgentID
        }

        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        guard trimmed.rangeOfCharacter(from: allowed.inverted) == nil else {
            throw StoreError.invalidAgentID
        }

        return trimmed
    }

    private func normalizedSessionID(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw StoreError.invalidSessionID
        }

        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        guard trimmed.rangeOfCharacter(from: allowed.inverted) == nil else {
            throw StoreError.invalidSessionID
        }

        return trimmed
    }

    private func normalizedOptionalSessionID(_ raw: String?) throws -> String? {
        guard let raw else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return nil
        }
        return try normalizedSessionID(trimmed)
    }

    private static func shortSessionID(_ sessionID: String) -> String {
        let prefix = "session-"
        if sessionID.hasPrefix(prefix) {
            return String(sessionID.dropFirst(prefix.count).prefix(8))
        }
        return String(sessionID.prefix(8))
    }

    private func sanitizeFilename(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return ""
        }

        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        let scalars = trimmed.unicodeScalars.map { scalar -> Character in
            allowed.contains(scalar) ? Character(scalar) : "-"
        }

        let normalized = String(scalars)
            .replacingOccurrences(of: "--", with: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: "-."))

        return normalized
    }
}
