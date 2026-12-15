import Foundation
import CryptoKit

enum LiveRuntime {
    static func executable(_ name: String, bundle: Bundle = .main) -> URL? {
        let paths = [bundle.bundleURL.appendingPathComponent("Contents/Helpers").path,
                     "/opt/homebrew/bin", "/usr/local/bin"]
        return paths.map { URL(fileURLWithPath: $0).appendingPathComponent(name) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
}

struct LiveModelAsset: Sendable, Equatable {
    let title: String
    let folder: String
    let filename: String
    let source: String
    let size: Int64
    let sha256: String

    static let whisper = Self(
        title: "Whisper", folder: "whisper", filename: "ggml-large-v3-turbo-q5_0.bin",
        source: "ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1",
        size: 574_041_195, sha256: "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2"
    )
    static let qwen = Self(
        title: "Qwen3", folder: "live", filename: "Qwen3-1.7B-Q8_0.gguf",
        source: "Qwen/Qwen3-1.7B-GGUF/resolve/90862c4b9d2787eaed51d12237eafdfe7c5f6077",
        size: 1_834_426_016, sha256: "061b54daade076b5d3362dac252678d17da8c68f07560be70818cace6590cb1a"
    )

    func destination(in home: URL) -> URL {
        home.appendingPathComponent(".sloppy/models/\(folder)/\(filename)")
    }

    func present(in home: URL) -> Bool {
        let url = destination(in: home)
        return FileManager.default.isReadableFile(atPath: url.path) && Self.length(url) == size
    }

    static func length(_ url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
    }
}

struct LiveModelInstaller: Sendable {
    enum Failure: LocalizedError {
        case incomplete, checksum, diskSpace, unsafePath

        var errorDescription: String? {
            switch self {
            case .incomplete: "Download interrupted. Check your connection and resume."
            case .checksum: "The model failed verification. Retry to download a fresh copy."
            case .diskSpace: "Free up some space on this Mac, then retry."
            case .unsafePath: "Check the model file in ~/.sloppy/models before retrying."
            }
        }
    }

    typealias Transfer = @Sendable (URLRequest) async throws -> (URL, HTTPURLResponse)
    var home = FileManager.default.homeDirectoryForCurrentUser
    var chunkSize: Int64 = 32 * 1024 * 1024
    var transfer: Transfer = { request in
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 3600
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let (file, response) = try await session.download(for: request)
        guard let http = response as? HTTPURLResponse, http.url?.scheme == "https" else {
            try? FileManager.default.removeItem(at: file)
            throw Failure.incomplete
        }
        return (file, http)
    }

    @concurrent
    func verify(_ asset: LiveModelAsset) async throws -> Bool {
        guard asset.present(in: home) else { return false }
        return try Self.digest(asset.destination(in: home)) == asset.sha256
    }

    @concurrent
    func install(_ asset: LiveModelAsset, progress: @Sendable (Int64) async -> Void) async throws {
        let files = FileManager.default
        let final = asset.destination(in: home)
        let directory = final.deletingLastPathComponent()
        try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Task.checkCancellation()
        if asset.present(in: home), try Self.digest(final) == asset.sha256 {
            await progress(asset.size)
            return
        }
        let part = final.appendingPathExtension("live-part")
        for url in [part, final] {
            if let attrs = try? files.attributesOfItem(atPath: url.path),
               attrs[.type] as? FileAttributeType != .typeRegular { throw Failure.unsafePath }
        }
        if LiveModelAsset.length(part) > asset.size { try files.removeItem(at: part) }
        var offset = LiveModelAsset.length(part)
        let capacity = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let available = capacity?.volumeAvailableCapacityForImportantUsage,
           available < asset.size - offset + chunkSize { throw Failure.diskSpace }
        guard let url = URL(string: "https://huggingface.co/\(asset.source)/\(asset.filename)") else {
            throw Failure.incomplete
        }
        if !files.fileExists(atPath: part.path) {
            guard files.createFile(atPath: part.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw Failure.unsafePath
            }
        }
        // Persist completed ranges across cancellations and restarts. A partial
        // file is never a candidate for either inference engine.
        await progress(offset)
        while offset < asset.size {
            try Task.checkCancellation()
            let end = min(offset + chunkSize, asset.size) - 1
            var request = URLRequest(url: url, timeoutInterval: 90)
            request.setValue("bytes=\(offset)-\(end)", forHTTPHeaderField: "Range")
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            let (file, response) = try await transfer(request)
            defer { try? files.removeItem(at: file) }
            try Task.checkCancellation()
            let bytes = LiveModelAsset.length(file)
            if response.statusCode == 200, bytes == asset.size {
                _ = try files.replaceItemAt(part, withItemAt: file)
                offset = bytes
            } else {
                guard response.statusCode == 206, bytes == end - offset + 1,
                      response.value(forHTTPHeaderField: "Content-Range") == "bytes \(offset)-\(end)/\(asset.size)"
                else { throw Failure.incomplete }
                let handle = try FileHandle(forWritingTo: part)
                defer { try? handle.close() }
                guard try handle.seekToEnd() == UInt64(offset) else { throw Failure.incomplete }
                try handle.write(contentsOf: Data(contentsOf: file, options: .mappedIfSafe))
                offset += bytes
            }
            await progress(offset)
        }
        try Task.checkCancellation()
        guard try Self.digest(part) == asset.sha256 else {
            try? files.removeItem(at: part)
            throw Failure.checksum
        }
        try Task.checkCancellation()
        if files.fileExists(atPath: final.path) {
            _ = try files.replaceItemAt(final, withItemAt: part)
        } else {
            try files.moveItem(at: part, to: final)
        }
    }

    private static func digest(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let block = try file.read(upToCount: 1024 * 1024), !block.isEmpty {
            try Task.checkCancellation()
            hash.update(data: block)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
