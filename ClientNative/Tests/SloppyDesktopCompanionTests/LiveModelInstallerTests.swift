import Foundation
import CryptoKit
import Testing
import SwiftUI
@testable import SloppyDesktopCompanion

@Suite("Local Live setup")
struct LiveModelInstallerTests {
    private let fixture = Data("abcdefgh".utf8)
    private var asset: LiveModelAsset {
        .init(title: "Test", folder: "live", filename: "fixture", source: "test",
              size: Int64(fixture.count), sha256: SHA256.hash(data: fixture).map { String(format: "%02x", $0) }.joined())
    }

    private actor Server {
        var ranges: [String] = []
        let bytes: Data
        var fail: Int?
        let full: Bool

        init(_ bytes: Data, fail: Int? = nil, full: Bool = false) {
            self.bytes = bytes
            self.fail = fail
            self.full = full
        }

        func serve(_ request: URLRequest) throws -> (URL, HTTPURLResponse) {
            let url = try #require(request.url)
            #expect(url.scheme == "https" && url.host == "huggingface.co")
            let range = try #require(request.value(forHTTPHeaderField: "Range"))
            ranges.append(range)
            if ranges.count == fail { throw URLError(.networkConnectionLost) }
            let bounds = range.dropFirst(6).split(separator: "-").compactMap { Int($0) }
            try #require(bounds.count == 2)
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let slice = full ? bytes : bytes.subdata(in: bounds[0]..<(bounds[1] + 1))
            try slice.write(to: file)
            let headers = ["Content-Range": "bytes \(bounds[0])-\(bounds[1])/\(bytes.count)"]
            let response = try #require(HTTPURLResponse(url: url, statusCode: full ? 200 : 206,
                                                        httpVersion: nil, headerFields: headers))
            return (file, response)
        }
    }

    private func installer(_ server: Server) -> LiveModelInstaller {
        .init(home: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
              chunkSize: 4, transfer: { try await server.serve($0) })
    }

    @Test func resumesOnlyTheRemainingBytesAndReusesVerifiedFiles() async throws {
        let server = Server(fixture, fail: 2)
        let service = installer(server)
        defer { try? FileManager.default.removeItem(at: service.home) }
        await #expect(throws: URLError.self) { try await service.install(asset) { _ in } }
        let target = asset.destination(in: service.home)
        #expect(!asset.present(in: service.home))
        #expect(LiveModelAsset.length(target.appendingPathExtension("live-part")) == 4)
        try await service.install(asset) { _ in }
        try await service.install(asset) { _ in }
        #expect(try Data(contentsOf: target) == fixture)
        #expect(await server.ranges == ["bytes=0-3", "bytes=4-7", "bytes=4-7"])
    }

    @Test func corruptResponseDoesNotReplaceExistingFile() async throws {
        let server = Server(Data(repeating: 7, count: 8))
        let service = installer(server)
        defer { try? FileManager.default.removeItem(at: service.home) }
        let target = asset.destination(in: service.home)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let previous = Data(repeating: 3, count: 8)
        try previous.write(to: target)
        await #expect(throws: LiveModelInstaller.Failure.checksum) { try await service.install(asset) { _ in } }
        #expect(try Data(contentsOf: target) == previous)
        #expect(!FileManager.default.fileExists(atPath: target.appendingPathExtension("live-part").path))
    }

    @Test func serverIgnoringRangeCanReturnACompleteVerifiedFile() async throws {
        let service = installer(Server(fixture, full: true))
        defer { try? FileManager.default.removeItem(at: service.home) }
        try await service.install(asset) { _ in }
        #expect(try Data(contentsOf: asset.destination(in: service.home)) == fixture)
    }

    @Test func cancellingAfterOneRangeDoesNotPublishPartialData() async throws {
        let server = Server(fixture)
        let service = installer(server)
        defer { try? FileManager.default.removeItem(at: service.home) }
        let task = Task {
            try await service.install(asset) { bytes in
                if bytes == 4 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!asset.present(in: service.home))
        #expect(await server.ranges == ["bytes=0-3"])
    }

    @MainActor
    @Test func oneClickInstallsBothModelsAndRetryKeepsFirstModel() async throws {
        let server = Server(fixture, fail: 3)
        let service = installer(server)
        defer { try? FileManager.default.removeItem(at: service.home) }
        let second = LiveModelAsset(title: "Second", folder: "voice", filename: "second",
                                    source: asset.source, size: asset.size, sha256: asset.sha256)
        let setup = LiveSetup(installer: service, assets: [asset, second], hasTool: { _ in true })
        #expect(setup.missing == [asset, second])
        var completions = 0
        setup.install { completions += 1 }
        setup.install { Issue.record("Duplicate install") }
        #expect(setup.running)
        while setup.running { try await Task.sleep(for: .milliseconds(5)) }
        #expect(completions == 0 && setup.error != nil && setup.missing == [second])
        setup.install { completions += 1 }
        while setup.running { try await Task.sleep(for: .milliseconds(5)) }
        #expect(completions == 1 && setup.ready && setup.finished)
        #expect(await server.ranges.count == 5)
    }

    @MainActor
    @Test func missingHelperDoesNotTriggerNetwork() async {
        let server = Server(fixture)
        let setup = LiveSetup(installer: installer(server), assets: [asset], hasTool: { $0 == "whisper-cli" })
        setup.install { Issue.record("No launch helper") }
        #expect(setup.unavailable == ["llama-server"] && !setup.running)
        #expect(await server.ranges.isEmpty)
    }

    @MainActor
    @Test func verifyingDamagedModelRequiresASeparateRepairClick() async throws {
        let server = Server(fixture)
        let service = installer(server)
        defer { try? FileManager.default.removeItem(at: service.home) }
        let file = asset.destination(in: service.home)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0, count: fixture.count).write(to: file)
        let setup = LiveSetup(installer: service, assets: [asset], hasTool: { _ in true })
        setup.install { Issue.record("Damaged file reported as verified") }
        while setup.running { try await Task.sleep(for: .milliseconds(5)) }
        #expect(setup.error != nil && setup.missing == [asset])
        #expect(await server.ranges.isEmpty)
    }

    @MainActor
    @Test func freshInstallOffersSetupBeforeStartingMicrophone() throws {
        let suite = "LiveSetup." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let setup = LiveSetup(installer: installer(Server(fixture)), hasTool: { _ in true })
        let model = DesktopCompanionModel(defaults: defaults, liveSetup: setup)
        model.beginLive()
        model.startLiveMicrophone()
        #expect(model.offersLiveSetup && !model.liveVoice.enabled && !setup.running)
        #expect(setup.missing == [.whisper, .qwen])
        if let path = ProcessInfo.processInfo.environment["SLOPPY_SETUP_PREVIEW"] {
            let view = LiveSetupView(model: model, compact: true)
                .padding(18)
                .frame(width: 436, alignment: .leading)
                .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 22))
                .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.15)))
                .foregroundStyle(.white)
                .environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try #require(renderer.cgImage)
            let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: path))
        }
        model.skipLiveSetup()
        model.endLive(stop: false)
        model.beginLive()
        #expect(!model.offersLiveSetup)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SLOPPY_SETUP_TEST_NETWORK"] == "1"))
    func officialModelRangesSupportResumption() async throws {
        let installer = LiveModelInstaller()
        for item in [LiveModelAsset.whisper, .qwen] {
            let url = try #require(URL(string: "https://huggingface.co/\(item.source)/\(item.filename)"))
            var request = URLRequest(url: url, timeoutInterval: 30)
            request.setValue("bytes=1024-2047", forHTTPHeaderField: "Range")
            let (file, response) = try await installer.transfer(request)
            defer { try? FileManager.default.removeItem(at: file) }
            #expect(response.statusCode == 206)
            #expect(response.value(forHTTPHeaderField: "Content-Range") == "bytes 1024-2047/\(item.size)")
            #expect(LiveModelAsset.length(file) == 1024)
        }
    }
}
