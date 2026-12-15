import Foundation

struct UIPluginManifest: Codable, Sendable {
    struct Requires: Codable, Sendable { let pluginApi: Int }
    struct Panel: Codable, Sendable { let entry: String }
    struct Permission: Codable, Sendable { let capability: String; let required: Bool; let reason: String }
    struct Background: Codable, Sendable {
        struct Job: Codable, Sendable { let id: String; let operation: String; let intervalSeconds: Int }
        let jobs: [Job]
    }

    let manifestVersion: Int
    let id: String
    let version: String
    let name: String
    let description: String
    let requires: Requires
    let panel: Panel
    let permissions: [Permission]
    let background: Background?

    static let health = "core.health.read"
    static let schedule = "background.schedule"
    enum PlannerCapability: String, CaseIterable {
        case read = "planner.items.read"
        case create = "planner.items.create"
        case complete = "planner.items.complete"
        case reschedule = "planner.items.reschedule"
        case reminders = "planner.reminders.read"
    }

    static let supported: Set<String> = Set([health, schedule] + PlannerCapability.allCases.map(\.rawValue))

    func validate(files: [String: Data]) throws {
        let names = permissions.map(\.capability)
        guard manifestVersion == 1, requires.pluginApi == 1,
              id.count <= 120, Self.matches(id, #"[a-z][a-z0-9-]*(\.[a-z][a-z0-9-]*){2,}"#),
              version.count <= 40, Self.matches(version, #"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)"#),
              Self.text(name, limit: 80), Self.text(description, limit: 500),
              panel.entry.hasPrefix("web/"), panel.entry.hasSuffix(".html"), files[panel.entry] != nil,
              permissions.count <= 24, Set(names).count == names.count,
              permissions.allSatisfy({ Self.matches($0.capability, #"[a-z][a-z0-9.]{0,80}"#) && Self.text($0.reason, limit: 300) }) else {
            throw UIPluginError.invalidPackage
        }
        if permissions.contains(where: { $0.required && !Self.supported.contains($0.capability) }) {
            throw UIPluginError.unsupportedPermission
        }
        if let jobs = background?.jobs {
            guard jobs.count == 1, let job = jobs.first,
                  Self.matches(job.id, #"[a-z][a-z0-9-]{0,60}"#),
                  job.operation == "core.health.snapshot", (60...86_400).contains(job.intervalSeconds),
                  names.contains(Self.health), names.contains(Self.schedule) else { throw UIPluginError.invalidPackage }
        } else if names.contains(Self.schedule) {
            throw UIPluginError.invalidPackage
        }
    }

    private static func text(_ value: String, limit: Int) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.utf8.count <= limit
            && !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    private static func matches(_ value: String, _ pattern: String) -> Bool {
        value.range(of: "\\A(?:\(pattern))\\z", options: .regularExpression) != nil
    }
}

enum UIPluginError: String, Error {
    case invalidPackage = "invalid_package"
    case unsupportedPermission = "unsupported_permission"
    case invalidGrant = "invalid_grant"
    case notFound = "not_found"
    case permissionDenied = "permission_denied"
    case stalePreview = "stale_preview"
    case capacity = "capacity_exceeded"
}

/// The v1 profile accepts ordinary uncompressed ZIP records only. Files are never extracted to disk.
struct UIPluginPackage: Sendable {
    static let maximumBytes = 2 * 1_024 * 1_024
    let manifest: UIPluginManifest
    let files: [String: Data]
    let archive: Data

    init(archive: Data) throws {
        guard (22...Self.maximumBytes).contains(archive.count) else { throw UIPluginError.invalidPackage }
        let bytes = [UInt8](archive)
        func word(_ index: Int) -> Int { Int(bytes[index]) | Int(bytes[index + 1]) << 8 }
        func dword(_ index: Int) -> Int { word(index) | word(index + 2) << 16 }
        let end = bytes.count - 22
        guard dword(end) == 0x06054b50, word(end + 4) == 0, word(end + 6) == 0, word(end + 20) == 0,
              word(end + 8) == word(end + 10), (1...128).contains(word(end + 10)) else {
            throw UIPluginError.invalidPackage
        }
        let central = dword(end + 16)
        guard central <= end, dword(end + 12) == end - central else { throw UIPluginError.invalidPackage }
        var cursor = central
        var files: [String: Data] = [:]
        var seen = Set<String>()
        var records: [(name: String, range: Range<Int>, content: Range<Int>, crc: UInt32)] = []
        for _ in 0..<word(end + 10) {
            guard cursor + 46 <= end, dword(cursor) == 0x02014b50 else { throw UIPluginError.invalidPackage }
            let flags = word(cursor + 8)
            let size = dword(cursor + 24)
            let length = word(cursor + 28)
            let next = cursor + 46 + length + word(cursor + 30) + word(cursor + 32)
            let attributes = dword(cursor + 38)
            let unixType = (attributes >> 16) & 0xF000
            guard (flags & ~0x800) == 0, word(cursor + 10) == 0, dword(cursor + 20) == size,
                  word(cursor + 34) == 0, (attributes & 0x10) == 0, unixType == 0 || unixType == 0x8000,
                  (1...240).contains(length), next <= end,
                  let name = String(bytes: bytes[(cursor + 46)..<(cursor + 46 + length)], encoding: .ascii),
                  Self.safePath(name), seen.insert(name.lowercased()).inserted else { throw UIPluginError.invalidPackage }
            let local = dword(cursor + 42)
            guard local + 30 <= central, dword(local) == 0x04034b50, word(local + 6) == flags, word(local + 8) == 0,
                  dword(local + 14) == dword(cursor + 16), dword(local + 18) == size, dword(local + 22) == size,
                  word(local + 26) == length else { throw UIPluginError.invalidPackage }
            let start = local + 30 + length + word(local + 28)
            guard start + size <= central,
                  bytes[(local + 30)..<(local + 30 + length)].elementsEqual(name.utf8) else { throw UIPluginError.invalidPackage }
            records.append((name, local..<(start + size), start..<(start + size), UInt32(dword(cursor + 16))))
            cursor = next
        }
        guard cursor == end else { throw UIPluginError.invalidPackage }
        var covered = 0
        for record in records.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
            guard record.range.lowerBound == covered else { throw UIPluginError.invalidPackage }
            covered = record.range.upperBound
            let content = bytes[record.content]
            guard Self.crc32(content) == record.crc else { throw UIPluginError.invalidPackage }
            files[record.name] = Data(content)
        }
        guard covered == central, let rawManifest = files["manifest.json"], rawManifest.count <= 16_384,
              let manifest = try? JSONDecoder().decode(UIPluginManifest.self, from: rawManifest) else {
            throw UIPluginError.invalidPackage
        }
        for name in seen {
            let components = name.split(separator: "/")
            for count in 1..<components.count where seen.contains(components.prefix(count).joined(separator: "/")) {
                throw UIPluginError.invalidPackage
            }
        }
        try manifest.validate(files: files)
        self.manifest = manifest
        self.files = files
        self.archive = archive
    }

    private static let crcTable: [UInt32] = (0..<256).map { value in
        (0..<8).reduce(UInt32(value)) { crc, _ in (crc >> 1) ^ ((crc & 1) == 0 ? 0 : 0xEDB88320) }
    }

    private static func crc32(_ bytes: ArraySlice<UInt8>) -> UInt32 {
        ~bytes.reduce(UInt32.max) { (crc, byte) in (crc >> 8) ^ crcTable[Int((crc ^ UInt32(byte)) & 255)] }
    }

    private static func safePath(_ name: String) -> Bool {
        if name == "manifest.json" || name == "README.md" { return true }
        guard name.hasPrefix("web/") else { return false }
        return name.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { part in
            !part.isEmpty && !part.hasPrefix(".") && !part.hasSuffix(".") && part.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0)
            }
        }
    }
}
