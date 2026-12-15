import Foundation
import Logging

actor UIPluginRegistry {
    struct Preview: Encodable, Sendable {
        let previewId: UUID
        let manifest: UIPluginManifest
        let supportedCapabilities: [String]
    }

    struct Installation: Encodable, Sendable {
        let manifest: UIPluginManifest
        let grants: [String]
    }

    struct Panel: Encodable, Sendable {
        struct Asset: Encodable, Sendable { let path: String; let base64: String }
        let entry: String
        let assets: [Asset]
    }

    struct Snapshot: Codable, Sendable {
        let status: String
        let version: String
        let updatedAt: Date
    }

    struct Health: Encodable, Sendable {
        let snapshot: Snapshot?
        let stale: Bool
    }

    private struct Key: Hashable { let owner: String; let id: String }
    private struct Draft {
        let key: Key
        let package: UIPluginPackage
        let expiresAt: Date
        let previousRevision: UUID?
    }
    private struct Record: Codable {
        let owner: String
        let archive: Data
        var grants: Set<String>
        var revision: UUID
        var nextRun: Date?
        var snapshot: Snapshot?
        var failed: Bool
    }
    private struct Slot {
        let url: URL
        let package: UIPluginPackage
        var record: Record
        var installation: Installation { .init(manifest: package.manifest, grants: record.grants.sorted()) }
    }

    private let root: URL
    private let now: @Sendable () -> Date
    private let healthVersion: @Sendable () throws -> String
    private let logger = Logger.sloppy(label: "sloppy.ui-plugins")
    private var slots: [Key: Slot] = [:]
    private var previews: [UUID: Draft] = [:]
    private var loaded = false
    private var loop: Task<Void, Never>?

    init(root: URL, now: @escaping @Sendable () -> Date = { Date() },
         healthVersion: @escaping @Sendable () throws -> String = { SloppyVersion.releaseVersion ?? "development" }) {
        self.root = root
        self.now = now
        self.healthVersion = healthVersion
    }

    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                do { try await Task.sleep(for: .seconds(2)) } catch { break }
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
    }

    func preview(archive: Data, owner: String) throws -> Preview {
        try loadIfNeeded()
        let instant = now()
        previews = previews.filter { $0.value.expiresAt > instant }
        guard previews.count < 16, previews.values.filter({ $0.key.owner == owner }).count < 4 else {
            throw UIPluginError.capacity
        }
        let package = try UIPluginPackage(archive: archive)
        let key = Key(owner: owner, id: package.manifest.id)
        let id = UUID()
        previews[id] = .init(key: key, package: package, expiresAt: instant.addingTimeInterval(300),
                             previousRevision: slots[key]?.record.revision)
        return .init(previewId: id, manifest: package.manifest, supportedCapabilities: UIPluginManifest.supported.sorted())
    }

    func activate(previewId: UUID, grants: [String], owner: String) throws -> Installation {
        try loadIfNeeded()
        guard let draft = previews[previewId], draft.key.owner == owner else { throw UIPluginError.notFound }
        let instant = now()
        let existing = slots[draft.key]
        guard draft.expiresAt > instant, existing?.record.revision == draft.previousRevision else {
            previews.removeValue(forKey: previewId)
            throw UIPluginError.stalePreview
        }
        guard existing != nil || slots.count < 64 else { throw UIPluginError.capacity }
        let granted = try validate(grants: grants, for: draft.package.manifest, activating: true)
        let url = existing?.url ?? root.appendingPathComponent("\(UUID().uuidString).json")
        let slot = Slot(url: url, package: draft.package, record: .init(
            owner: owner, archive: draft.package.archive, grants: granted, revision: UUID(),
            nextRun: Self.nextRun(draft.package.manifest, grants: granted, after: instant), snapshot: nil, failed: false
        ))
        try persist(slot, for: draft.key)
        previews.removeValue(forKey: previewId)
        return slot.installation
    }

    func list(owner: String) throws -> [Installation] {
        try loadIfNeeded()
        return slots.filter { $0.key.owner == owner }.values.sorted { $0.package.manifest.id < $1.package.manifest.id }
            .map(\.installation)
    }

    func setGrants(_ grants: [String], id: String, owner: String) throws -> Installation {
        let key = Key(owner: owner, id: id)
        var slot = try requireSlot(key)
        let granted = try validate(grants: grants, for: slot.package.manifest, activating: false)
        if granted == slot.record.grants { return slot.installation }
        slot.record.grants = granted
        slot.record.revision = UUID()
        slot.record.nextRun = Self.nextRun(slot.package.manifest, grants: granted, after: now())
        if !granted.contains(UIPluginManifest.health) {
            slot.record.snapshot = nil
            slot.record.failed = false
        }
        try persist(slot, for: key)
        return slot.installation
    }

    func remove(id: String, owner: String) throws {
        let key = Key(owner: owner, id: id)
        let slot = try requireSlot(key)
        try FileManager.default.removeItem(at: slot.url)
        slots.removeValue(forKey: key)
    }

    func package(id: String, owner: String) throws -> Data {
        try requireSlot(.init(owner: owner, id: id)).package.archive
    }

    func panel(id: String, owner: String) throws -> Panel {
        let slot = try requireSlot(.init(owner: owner, id: id))
        guard slot.package.manifest.permissions.filter(\.required).allSatisfy({ slot.record.grants.contains($0.capability) }) else {
            throw UIPluginError.permissionDenied
        }
        let files = slot.package.files
        return .init(entry: slot.package.manifest.panel.entry, assets: files.keys.sorted().compactMap { path in
            guard path.hasPrefix("web/"), let bytes = files[path] else { return nil }
            return .init(path: path, base64: bytes.base64EncodedString())
        })
    }

    func authorizePlanner(_ capability: UIPluginManifest.PlannerCapability, id: String, owner: String) throws {
        let slot = try requireSlot(.init(owner: owner, id: id))
        let manifest = slot.package.manifest
        guard manifest.permissions.contains(where: { $0.capability == capability.rawValue }),
              slot.record.grants.contains(capability.rawValue),
              manifest.permissions.filter(\.required).allSatisfy({ slot.record.grants.contains($0.capability) }) else {
            throw UIPluginError.permissionDenied
        }
    }

    func health(id: String, owner: String) throws -> Health {
        let slot = try requireSlot(.init(owner: owner, id: id))
        guard slot.record.grants.contains(UIPluginManifest.health) else { throw UIPluginError.permissionDenied }
        return Self.health(slot, at: now())
    }

    func refresh(id: String, owner: String) throws -> Health {
        let key = Key(owner: owner, id: id)
        var slot = try requireSlot(key)
        guard slot.record.grants.contains(UIPluginManifest.health) else { throw UIPluginError.permissionDenied }
        let instant = now()
        if let updatedAt = slot.record.snapshot?.updatedAt, instant.timeIntervalSince(updatedAt) >= 0,
           instant.timeIntervalSince(updatedAt) < 2, !slot.record.failed {
            return Self.health(slot, at: instant)
        }
        update(&slot, at: instant)
        try persist(slot, for: key)
        return Self.health(slot, at: instant)
    }

    func tick() {
        do { try loadIfNeeded() } catch {
            logger.warning("Cannot load UI plugin schedule")
            return
        }
        let instant = now()
        for (key, var slot) in slots {
            guard let due = slot.record.nextRun, due <= instant,
                  let nextRun = Self.nextRun(slot.package.manifest, grants: slot.record.grants, after: instant) else { continue }
            slot.record.nextRun = nextRun
            update(&slot, at: instant)
            do { try persist(slot, for: key) } catch {
                logger.warning("Cannot persist UI plugin health update")
                // Avoid repeating a failed persistence attempt every tick; on restart the last durable deadline applies.
                slots[key]?.record.nextRun = nextRun
                slots[key]?.record.failed = true
            }
        }
    }

    private func update(_ slot: inout Slot, at instant: Date) {
        do {
            slot.record.snapshot = .init(status: "running", version: try healthVersion(), updatedAt: instant)
            slot.record.failed = false
        } catch { slot.record.failed = true }
    }

    private static func health(_ slot: Slot, at instant: Date) -> Health {
        let interval = Double(slot.package.manifest.background?.jobs.first?.intervalSeconds ?? 60)
        let overdue = slot.record.snapshot.map { instant.timeIntervalSince($0.updatedAt) >= interval + 5 } ?? true
        return .init(snapshot: slot.record.snapshot, stale: slot.record.failed || overdue)
    }

    private static func nextRun(_ manifest: UIPluginManifest, grants: Set<String>, after instant: Date) -> Date? {
        guard grants.contains(UIPluginManifest.health), grants.contains(UIPluginManifest.schedule),
              let interval = manifest.background?.jobs.first?.intervalSeconds else { return nil }
        return instant.addingTimeInterval(Double(interval))
    }

    private func validate(grants: [String], for manifest: UIPluginManifest, activating: Bool) throws -> Set<String> {
        let set = Set(grants)
        guard grants.count <= UIPluginManifest.supported.count, set.count == grants.count,
              set.isSubset(of: UIPluginManifest.supported), set.isSubset(of: Set(manifest.permissions.map(\.capability))),
              !activating || Set(manifest.permissions.filter(\.required).map(\.capability)).isSubset(of: set),
              !set.contains(UIPluginManifest.schedule) || set.contains(UIPluginManifest.health) else {
            throw UIPluginError.invalidGrant
        }
        return set
    }

    private func requireSlot(_ key: Key) throws -> Slot {
        try loadIfNeeded()
        guard let slot = slots[key] else { throw UIPluginError.notFound }
        return slot
    }

    private func persist(_ slot: Slot, for key: Key) throws {
        try JSONEncoder().encode(slot.record).write(to: slot.url, options: .atomic)
        slots[key] = slot
    }

    private func loadIfNeeded() throws {
        guard !loaded else { return }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let urls = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: keys)
        var restored: [Key: Slot] = [:]
        for url in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where url.pathExtension == "json" {
            guard restored.count < 64 else { break }
            do {
                let values = try url.resourceValues(forKeys: Set(keys))
                guard values.isRegularFile == true, values.isSymbolicLink != true,
                      let size = values.fileSize, size <= UIPluginPackage.maximumBytes * 2 else { continue }
                let record = try JSONDecoder().decode(Record.self, from: Data(contentsOf: url))
                let package = try UIPluginPackage(archive: record.archive)
                _ = try validate(grants: record.grants.sorted(), for: package.manifest, activating: false)
                let key = Key(owner: record.owner, id: package.manifest.id)
                if restored[key] == nil { restored[key] = .init(url: url, package: package, record: record) }
            } catch { logger.warning("Ignoring invalid UI plugin installation record") }
        }
        slots = restored
        loaded = true
    }
}
