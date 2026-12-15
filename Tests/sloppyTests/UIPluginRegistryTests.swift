import Foundation
import Protocols
import Synchronization
import Testing
@testable import sloppy

@Suite struct UIPluginRegistryTests {
    private let id = "team.sloppy.server-status"
    private let health = "core.health.read"
    private let schedule = "background.schedule"

    @Test func previewRequiresExplicitOwnerActivation() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = UIPluginRegistry(root: root)
        let original = fixture()
        let preview = try await registry.preview(archive: original, owner: "alice")
        #expect(try await registry.list(owner: "alice").isEmpty)
        await #expect(throws: UIPluginError.notFound) {
            _ = try await registry.activate(previewId: preview.previewId, grants: [health], owner: "bob")
        }
        await #expect(throws: UIPluginError.invalidGrant) {
            _ = try await registry.activate(previewId: preview.previewId, grants: [schedule], owner: "alice")
        }
        _ = try await registry.activate(previewId: preview.previewId, grants: [health], owner: "alice")
        #expect(try await registry.panel(id: id, owner: "alice").assets.map(\.path) == ["web/index.html"])
        #expect(try await registry.package(id: id, owner: "alice") == original)
        #expect(try await registry.list(owner: "bob").isEmpty)
        await #expect(throws: UIPluginError.notFound) { try await registry.health(id: id, owner: "bob") }
        #expect(try await registry.refresh(id: id, owner: "alice").snapshot != nil)
    }

    @Test func restartResumesOneDueJobAndRevocationStopsIt() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = Mutex(Date(timeIntervalSince1970: 1_000))
        let calls = Mutex(0)
        let reporter: @Sendable () throws -> String = {
            calls.withLock { $0 += 1 }
            return "1.2.3"
        }
        let registry = UIPluginRegistry(root: root, now: { clock.withLock { $0 } }, healthVersion: reporter)
        let preview = try await registry.preview(archive: fixture(), owner: "alice")
        _ = try await registry.activate(previewId: preview.previewId, grants: [health, schedule], owner: "alice")
        await registry.tick()
        #expect(calls.withLock { $0 } == 0)
        clock.withLock { $0 = $0.addingTimeInterval(600) }
        let restarted = UIPluginRegistry(root: root, now: { clock.withLock { $0 } }, healthVersion: reporter)
        await restarted.tick()
        await restarted.tick()
        #expect(calls.withLock { $0 } == 1)
        let first = try await restarted.health(id: id, owner: "alice")
        #expect(first.snapshot?.version == "1.2.3")
        #expect(!first.stale)
        _ = try await restarted.setGrants([health], id: id, owner: "alice")
        clock.withLock { $0 = $0.addingTimeInterval(120) }
        await restarted.tick()
        #expect(calls.withLock { $0 } == 1)
        #expect(try await restarted.health(id: id, owner: "alice").stale)
        _ = try await restarted.setGrants([], id: id, owner: "alice")
        await #expect(throws: UIPluginError.permissionDenied) { try await restarted.panel(id: id, owner: "alice") }
    }

    @Test func validatesPackageAndRejectsUnsupportedRequiredPermission() throws {
        #expect(try UIPluginPackage(archive: fixture()).manifest.id == id)
        #expect(throws: UIPluginError.invalidPackage) { try UIPluginPackage(archive: Data([1, 2, 3])) }
        #expect(throws: UIPluginError.invalidPackage) { try UIPluginPackage(archive: fixture(corrupt: true)) }
        #expect(throws: UIPluginError.unsupportedPermission) {
            try UIPluginPackage(archive: fixture(extraPermission: true))
        }
    }

    @Test func plannerCapabilitiesRequireSpecificCurrentOwnerGrant() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = UIPluginRegistry(root: root)
        let preview = try await registry.preview(archive: fixture(plannerPermission: true), owner: "alice")
        _ = try await registry.activate(previewId: preview.previewId, grants: [health], owner: "alice")
        await #expect(throws: UIPluginError.permissionDenied) {
            try await registry.authorizePlanner(.read, id: id, owner: "alice")
        }
        _ = try await registry.setGrants([health, "planner.items.read"], id: id, owner: "alice")
        try await registry.authorizePlanner(.read, id: id, owner: "alice")
        await #expect(throws: UIPluginError.permissionDenied) {
            try await registry.authorizePlanner(.create, id: id, owner: "alice")
        }
        await #expect(throws: UIPluginError.notFound) {
            try await registry.authorizePlanner(.read, id: id, owner: "bob")
        }
        _ = try await registry.setGrants([health], id: id, owner: "alice")
        await #expect(throws: UIPluginError.permissionDenied) {
            try await registry.authorizePlanner(.read, id: id, owner: "alice")
        }
        #expect(try await registry.refresh(id: id, owner: "alice").snapshot != nil)
    }

    @Test func plannerBrokerReturnsTheSameCoreItemsAndBlocksUngrantableMethods() async throws {
        var config = CoreConfig.test
        config.ui.dashboardAuth = .init(enabled: true, token: "plugin-fixture-token")
        defer { try? FileManager.default.removeItem(at: config.resolvedWorkspaceRootURL()) }
        let service = CoreService(config: config)
        let registry = await service.uiPluginRegistry
        let preview = try await registry.preview(archive: fixture(plannerPermission: true), owner: "local")
        _ = try await registry.activate(previewId: preview.previewId, grants: [health, "planner.items.read"], owner: "local")
        let item = try await service.personalPlanner.create(.init(title: "Fixture"), owner: "local")
        let router = CoreRouter(service: service)
        let path = "/v1/ui-plugins/\(id)/planner/items"
        let auth = ["authorization": "Bearer plugin-fixture-token", "content-type": "application/json"]
        let success = await router.handle(method: "GET", path: path, body: nil, headers: auth)
        #expect(success.status == 200)
        #expect(try JSONDecoder().decode([PlannerItem].self, from: success.body).map(\.id) == [item.id])
        let denied = await router.handle(method: "POST", path: path, body: Data(#"{"title":"Denied"}"#.utf8), headers: auth)
        #expect(denied.status == 403)
        #expect(try await service.personalPlanner.snapshot(owner: "local").items.count == 1)
        _ = try await registry.setGrants([health], id: id, owner: "local")
        let revoked = await router.handle(method: "GET", path: path, body: nil, headers: auth)
        #expect(revoked.status == 403)
        await service.shutdownChannelPlugins()
    }

    private func makeRoot() throws -> URL {
        try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                    appropriateFor: FileManager.default.temporaryDirectory, create: true)
    }

    private func fixture(corrupt: Bool = false, extraPermission: Bool = false, plannerPermission: Bool = false) -> Data {
        let extra = extraPermission ? #",{"capability":"network.http","required":true,"reason":"Network"}"# : ""
        let planner = plannerPermission ? #",{"capability":"planner.items.read","required":false,"reason":"Read planner"}"# : ""
        let manifest = """
        {"manifestVersion":1,"id":"\(id)","version":"0.1.0","name":"Server Status","description":"Health",
        "requires":{"pluginApi":1},"panel":{"entry":"web/index.html"},"permissions":[
        {"capability":"\(health)","required":true,"reason":"Read health"},
        {"capability":"\(schedule)","required":false,"reason":"Refresh health"}\(extra)\(planner)],
        "background":{"jobs":[{"id":"refresh-health","operation":"core.health.snapshot","intervalSeconds":60}]}}
        """
        let files = [("manifest.json", manifest), ("web/index.html", "<!doctype html><title>Status</title>")]
        var local = Data(), directory = Data()
        func crc32(_ bytes: Data) -> UInt32 {
            ~bytes.reduce(UInt32.max) { previous, byte in
                (0..<8).reduce(previous ^ UInt32(byte)) { crc, _ in
                    (crc >> 1) ^ ((crc & 1) == 1 ? 0xEDB88320 : 0)
                }
            }
        }
        for (name, body) in files {
            let nameBytes = Data(name.utf8), bodyBytes = Data(body.utf8)
            let crc = crc32(bodyBytes), size = UInt32(bodyBytes.count), offset = UInt32(local.count)
            local.zipAdd(UInt32(0x04034b50), UInt16(20), UInt16(0), UInt16(0), UInt32(0), crc, size, size,
                         UInt16(nameBytes.count), UInt16(0))
            local.append(nameBytes)
            local.append(bodyBytes)
            directory.zipAdd(UInt32(0x02014b50), UInt16(20), UInt16(20), UInt16(0), UInt16(0), UInt32(0), crc,
                             size, size, UInt16(nameBytes.count), UInt16(0), UInt16(0), UInt16(0), UInt16(0), UInt32(0), offset)
            directory.append(nameBytes)
        }
        if corrupt { local[30 + files[0].0.utf8.count] ^= 1 }
        let start = UInt32(local.count)
        local.append(directory)
        local.zipAdd(UInt32(0x06054b50), UInt32(0), UInt16(files.count), UInt16(files.count),
                     UInt32(directory.count), start, UInt16(0))
        return local
    }
}

private extension Data {
    mutating func zipAdd<each Integer: FixedWidthInteger>(_ values: repeat each Integer) {
        repeat append(contentsOf: withUnsafeBytesLE(each values))
    }
}

private func withUnsafeBytesLE<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
    withUnsafeBytes(of: value.littleEndian) { Array($0) }
}
