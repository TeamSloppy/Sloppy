import AppKit
import SloppyComputerControl

enum DesktopApplicationLauncher {
    @concurrent
    static func locate(_ requested: String?) async throws -> URL {
        try Task.checkCancellation()
        return try resolve(requested)
    }

    static func resolve(_ requested: String?) throws -> URL {
        try resolve(requested, entries: { root in
            (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                         options: .skipsHiddenFiles)) ?? []
        })
    }

    static func resolve(_ requested: String?, entries: (URL) -> [URL]) throws -> URL {
        let name = requested?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !name.isEmpty, name.count <= 160, !name.contains("/"), !name.contains(":"),
              name.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw ComputerControlError.invalidArguments("Expected an installed app name or bundle ID.")
        }
        let directories = ["/System/Applications", "/System/Applications/Utilities", "/Applications", "/Applications/Utilities"]
        var matches = Set<URL>()
        for directory in directories {
            let root = URL(fileURLWithPath: directory, isDirectory: true).resolvingSymlinksInPath()
            for item in entries(root) where item.pathExtension == "app" {
                let url = item.resolvingSymlinksInPath()
                guard url.deletingLastPathComponent().path == root.path,
                      let bundle = Bundle(url: url), let id = bundle.bundleIdentifier,
                      bundle.object(forInfoDictionaryKey: "CFBundlePackageType") as? String == "APPL" else { continue }
                // A sealed system bundle ID is authoritative. Looking up the
                // Finder name of unrelated apps can block on mounted volumes.
                if directory.hasPrefix("/System/"), id.hasPrefix("com.apple."),
                   id.caseInsensitiveCompare(name) == .orderedSame { return url }
                let names = [id, item.lastPathComponent, item.deletingPathExtension().lastPathComponent,
                             bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? ""]
                if names.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                    matches.insert(url)
                }
            }
        }
        guard matches.count == 1, let url = matches.first else {
            throw ComputerControlError.operationFailed(matches.isEmpty
                ? "No matching installed application. Check the name or bundle ID."
                : "Multiple matching applications. Specify a unique bundle ID.")
        }
        return url
    }
}
