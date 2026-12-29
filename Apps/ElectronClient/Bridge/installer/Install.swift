#if os(macOS)
import Foundation

// Compiled together with ClientNative's verified release installer. Electron
// always supplies a private installation root inside its own profile.
@main
struct Install {
    struct Update: Encodable {
        var phase: String?
        var fraction: Double?
        var detail: String?
        var version: String?
        var error: String?
    }

    static func report(_ value: Update) {
        guard var bytes = try? JSONEncoder().encode(value) else { return }
        bytes.append(0x0A)
        FileHandle.standardOutput.write(bytes)
    }

    static func main() async {
        guard CommandLine.arguments.count == 2, let path = CommandLine.arguments.last,
              path.hasPrefix("/"), path.hasSuffix("/Backend/current") else { return }
        let installer = BackendInstaller(installationRoot: URL(fileURLWithPath: path, isDirectory: true))
        do {
            let version = try await installer.install { progress in
                report(Update(phase: String(describing: progress.phase), fraction: progress.phaseFraction, detail: progress.detail))
            }
            report(Update(version: version))
        } catch {
            report(Update(error: error.localizedDescription))
        }
    }
}
#endif
