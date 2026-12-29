import Foundation

public struct AgentSessionPathResolver {
    public struct Location {
        public let sessionID: String
        public let directoryURL: URL
        public let sessionFileURL: URL
        public let summaryURL: URL
        public let sidecarURL: URL
        public let acpStateURL: URL
        public let assetsURL: URL
        public let isLegacy: Bool
    }

    public let agentDirectoryURL: URL
    public let fileManager: FileManager

    public init(agentDirectoryURL: URL, fileManager: FileManager = .default) {
        self.agentDirectoryURL = agentDirectoryURL
        self.fileManager = fileManager
    }

    public var sessionsDirectoryURL: URL {
        agentDirectoryURL.appendingPathComponent("sessions", isDirectory: true)
    }

    public func canonicalLocation(sessionID: String, createdAt: Date) -> Location {
        let date = Self.datePathComponents(for: createdAt)
        let directory = sessionsDirectoryURL
            .appendingPathComponent(date.year, isDirectory: true)
            .appendingPathComponent(date.month, isDirectory: true)
            .appendingPathComponent(date.day, isDirectory: true)
            .appendingPathComponent(sessionID, isDirectory: true)
        return canonicalLocation(sessionID: sessionID, directoryURL: directory)
    }

    public func canonicalLocation(sessionID: String, directoryURL: URL) -> Location {
        Location(
            sessionID: sessionID,
            directoryURL: directoryURL,
            sessionFileURL: directoryURL.appendingPathComponent("session.jsonl", isDirectory: false),
            summaryURL: directoryURL.appendingPathComponent("summary.json", isDirectory: false),
            sidecarURL: directoryURL.appendingPathComponent("sidecar.json", isDirectory: false),
            acpStateURL: directoryURL.appendingPathComponent("acp-state.json", isDirectory: false),
            assetsURL: directoryURL.appendingPathComponent("assets", isDirectory: true),
            isLegacy: false
        )
    }

    public func legacyLocation(sessionID: String) -> Location {
        Location(
            sessionID: sessionID,
            directoryURL: sessionsDirectoryURL,
            sessionFileURL: sessionsDirectoryURL.appendingPathComponent("\(sessionID).jsonl", isDirectory: false),
            summaryURL: sessionsDirectoryURL.appendingPathComponent("\(sessionID).summary.json", isDirectory: false),
            sidecarURL: sessionsDirectoryURL.appendingPathComponent("\(sessionID).sidecar.json", isDirectory: false),
            acpStateURL: sessionsDirectoryURL.appendingPathComponent("\(sessionID).acp-state.json", isDirectory: false),
            assetsURL: sessionsDirectoryURL.appendingPathComponent("\(sessionID).assets", isDirectory: true),
            isLegacy: true
        )
    }

    public func existingLocation(sessionID: String) -> Location? {
        if let canonical = existingCanonicalLocation(sessionID: sessionID) {
            return canonical
        }
        let legacy = legacyLocation(sessionID: sessionID)
        if fileManager.fileExists(atPath: legacy.sessionFileURL.path) {
            return legacy
        }
        return nil
    }

    /// Finding a session by id walks the whole dated tree (including every attachment), and one store
    /// operation resolves paths several times. Remember where a session was found; a cached directory is
    /// trusted only while its journal file still exists there.
    private static let locationCacheLock = NSLock()
    nonisolated(unsafe) private static var locationCache: [String: URL] = [:]

    private func cachedDirectory(sessionID: String) -> URL? {
        let key = sessionsDirectoryURL.path + "\u{0}" + sessionID
        Self.locationCacheLock.lock()
        let cached = Self.locationCache[key]
        Self.locationCacheLock.unlock()
        guard let cached else { return nil }
        if fileManager.fileExists(atPath: cached.appendingPathComponent("session.jsonl", isDirectory: false).path) {
            return cached
        }
        Self.locationCacheLock.lock()
        Self.locationCache.removeValue(forKey: key)
        Self.locationCacheLock.unlock()
        return nil
    }

    private func rememberDirectory(_ directoryURL: URL, sessionID: String) {
        let key = sessionsDirectoryURL.path + "\u{0}" + sessionID
        Self.locationCacheLock.lock()
        Self.locationCache[key] = directoryURL
        Self.locationCacheLock.unlock()
    }

    func forgetCachedDirectory(sessionID: String) {
        let key = sessionsDirectoryURL.path + "\u{0}" + sessionID
        Self.locationCacheLock.lock()
        Self.locationCache.removeValue(forKey: key)
        Self.locationCacheLock.unlock()
    }

    public func existingCanonicalLocation(sessionID: String) -> Location? {
        if let directory = cachedDirectory(sessionID: sessionID) {
            return canonicalLocation(sessionID: sessionID, directoryURL: directory)
        }
        var match: Location?
        visitSessionJournals { fileURL in
            let directory = fileURL.deletingLastPathComponent()
            guard directory.lastPathComponent == sessionID,
                  fileManager.fileExists(atPath: fileURL.path) else { return false }
            rememberDirectory(directory, sessionID: sessionID)
            match = canonicalLocation(sessionID: sessionID, directoryURL: directory)
            return true
        }
        return match
    }

    public func canonicalSessionFiles() -> [URL] {
        var files: [URL] = []
        var seen = Set<String>()
        visitSessionJournals { fileURL in
            files.append(fileURL)
            let directory = fileURL.deletingLastPathComponent()
            let sessionID = directory.lastPathComponent
            if seen.insert(sessionID).inserted {
                rememberDirectory(directory, sessionID: sessionID)
            }
            return false
        }
        return files
    }

    /// Return true from the visitor to stop at the first matching journal.
    private func visitSessionJournals(_ visit: (URL) -> Bool) {
        #if os(Windows)
        // On Windows Foundation's skipDescendants can also hide later sibling sessions.
        var pending = [sessionsDirectoryURL]
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        while let directory = pending.popLast() {
            guard let entries = try? fileManager.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
            ) else { continue }
            let journal = entries.first { $0.lastPathComponent == "session.jsonl" }
            if let journal, visit(journal) { return }
            for entry in entries {
                if journal != nil && entry.lastPathComponent == "assets" { continue }
                guard let info = try? entry.resourceValues(forKeys: keys),
                      info.isDirectory == true, info.isSymbolicLink != true else { continue }
                pending.append(entry)
            }
        }
        #else
        guard let enumerator = fileManager.enumerator(
            at: sessionsDirectoryURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        for case let fileURL as URL in enumerator {
            if fileURL.lastPathComponent == "assets",
               fileManager.fileExists(atPath: fileURL.deletingLastPathComponent().appendingPathComponent("session.jsonl", isDirectory: false).path) {
                enumerator.skipDescendants()
                continue
            }
            if fileURL.lastPathComponent == "session.jsonl", visit(fileURL) { return }
        }
        #endif
    }

    public static func sessionID(fromCanonicalSessionFile fileURL: URL) -> String {
        fileURL.deletingLastPathComponent().lastPathComponent
    }

    public static func relativePath(from baseURL: URL, to fileURL: URL) -> String {
        let basePath = baseURL.standardizedFileURL.path
        let filePath = fileURL.standardizedFileURL.path
        guard filePath.hasPrefix(basePath + "/") else {
            return fileURL.lastPathComponent
        }
        return String(filePath.dropFirst(basePath.count + 1))
    }

    private static func datePathComponents(for date: Date) -> (year: String, month: String, day: String) {
        let components = Calendar(identifier: .gregorian)
            .dateComponents(in: TimeZone(secondsFromGMT: 0)!, from: date)
        return (
            String(format: "%04d", components.year ?? 1970),
            String(format: "%02d", components.month ?? 1),
            String(format: "%02d", components.day ?? 1)
        )
    }
}
