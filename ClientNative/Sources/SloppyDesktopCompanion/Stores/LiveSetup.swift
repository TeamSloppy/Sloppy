import Foundation
import Observation

@MainActor
@Observable
final class LiveSetup {
    private let installer: LiveModelInstaller
    private let assets: [LiveModelAsset]
    private let hasTool: (String) -> Bool
    private var invalid: [LiveModelAsset] = []
    @ObservationIgnored private var job: Task<Void, Never>?

    private(set) var missing: [LiveModelAsset] = []
    private(set) var step: String?
    private(set) var fraction: Double = 0
    private(set) var error: String?
    private(set) var finished = false
    private(set) var paused = false
    private(set) var unavailable: [String] = []
    var running: Bool { step != nil }
    var ready: Bool { missing.isEmpty && unavailable.isEmpty && error == nil && !running }
    var downloadSize: String {
        ByteCountFormatter.string(fromByteCount: missing.reduce(0) { $0 + $1.size }, countStyle: .decimal)
    }
    var action: String {
        if paused { return "Resume" }
        if error != nil { return "Retry" }
        return missing.isEmpty ? "Verify models" : "Set up Live"
    }

    init(installer: LiveModelInstaller = .init(), assets: [LiveModelAsset] = [.whisper, .qwen],
         hasTool: @escaping (String) -> Bool = { LiveRuntime.executable($0) != nil }) {
        self.installer = installer
        self.assets = assets
        self.hasTool = hasTool
        refresh()
    }

    func refresh() {
        guard !running else { return }
        unavailable = ["whisper-cli", "llama-server"].filter { !hasTool($0) }
        missing = assets.filter { invalid.contains($0) || !$0.present(in: installer.home) }
        if !missing.isEmpty { finished = false }
    }

    func install(completion: @escaping @MainActor () -> Void) {
        guard job == nil else { return }
        refresh()
        guard unavailable.isEmpty else { return }
        let requested = missing
        step = "Preparing…"
        fraction = 0
        error = nil
        paused = false
        finished = false
        job = Task { [weak self] in
            guard let self else { return }
            defer {
                job = nil
                step = nil
                refresh()
                if finished { completion() }
            }
            do {
                for asset in assets {
                    try Task.checkCancellation()
                    step = "Checking \(asset.title)…"
                    fraction = 0
                    if requested.contains(asset) {
                        try await installer.install(asset) { [weak self] count in
                            await self?.report(count, for: asset)
                        }
                        invalid.removeAll { $0 == asset }
                    } else if try await !installer.verify(asset) {
                        invalid.append(asset)
                        throw LiveModelInstaller.Failure.checksum
                    }
                }
                try Task.checkCancellation()
                finished = true
            } catch {
                if Task.isCancelled { paused = true }
                else { self.error = error.localizedDescription }
            }
        }
    }

    func cancel() { job?.cancel() }

    private func report(_ count: Int64, for asset: LiveModelAsset) {
        fraction = Double(count) / Double(asset.size)
        step = count == asset.size ? "Verifying \(asset.title)…" : "Downloading \(asset.title)…"
    }
}
