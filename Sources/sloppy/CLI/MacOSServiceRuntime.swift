import Foundation
#if os(macOS)
import Darwin
#endif

/// Keeps a service installed from SwiftPM independent of its build directory.
struct MacOSServiceRuntime {
    let root: URL

    init(root: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".local/share/sloppy/service-runtime", isDirectory: true)) {
        self.root = root.resolvingSymlinksInPath()
    }

    func withRegistrationLock<T>(_ operation: () throws -> T) throws -> T {
        #if os(macOS)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let lock = root.appendingPathComponent("registration.lock")
        let descriptor = open(lock.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, mode_t(0o600))
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return try operation()
        #else
        throw CocoaError(.featureUnsupported)
        #endif
    }

    func prepare(executable: URL) throws -> URL {
        let fileManager = FileManager.default
        let executable = executable.resolvingSymlinksInPath()
        let buildDirectory = executable.deletingLastPathComponent()
        // SwiftPM records its build description next to the executable, including with a custom scratch path.
        let buildDescription = buildDirectory.appendingPathComponent("description.json")
        guard buildDirectory.pathComponents.contains(".build") || fileManager.fileExists(atPath: buildDescription.path) else {
            return executable
        }

        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let installedExecutable = directory.appendingPathComponent("sloppy")
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            let resources = try fileManager.contentsOfDirectory(at: buildDirectory, includingPropertiesForKeys: nil)
            for resource in resources where resource.pathExtension == "bundle" {
                try fileManager.copyItem(at: resource, to: directory.appendingPathComponent(resource.lastPathComponent))
            }
            let coreBundle = directory.appendingPathComponent("Sloppy_sloppy.bundle", isDirectory: true)
            guard Bundle(url: coreBundle)?.url(forResource: "CodeModeBridge", withExtension: "js") != nil else {
                throw ValidationError.missingCoreResources
            }
            try fileManager.copyItem(at: executable, to: installedExecutable)
            return installedExecutable
        } catch {
            remove(executable: installedExecutable)
            throw error
        }
    }

    func remove(executable: URL) {
        let directory = executable.deletingLastPathComponent()
        guard executable.lastPathComponent == "sloppy",
              directory.deletingLastPathComponent().path == root.path,
              UUID(uuidString: directory.lastPathComponent) != nil else {
            return
        }
        try? FileManager.default.removeItem(at: directory)
    }

    static func executable(in plist: Data?) -> URL? {
        guard let plist,
              let properties = try? PropertyListSerialization.propertyList(from: plist, format: nil),
              let agent = properties as? [String: Any],
              let arguments = agent["ProgramArguments"] as? [String],
              let executablePath = arguments.first else {
            return nil
        }
        return URL(fileURLWithPath: executablePath)
    }

    enum ValidationError: LocalizedError, Equatable {
        case missingCoreResources

        var errorDescription: String? {
            "The Sloppy build is missing its runtime resource bundle. Rebuild Sloppy before installing the service."
        }
    }
}
