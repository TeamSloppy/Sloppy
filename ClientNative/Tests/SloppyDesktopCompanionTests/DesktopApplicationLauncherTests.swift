import Foundation
import Testing
@testable import SloppyDesktopCompanion

struct DesktopApplicationLauncherTests {
    @Test func safariResolvesByNameAndIdentifierOnThisMac() async throws {
        let name = try await DesktopApplicationLauncher.locate("Safari")
        let identifier = try await DesktopApplicationLauncher.locate("com.apple.Safari")
        #expect(name == identifier)
        #expect(Bundle(url: name)?.bundleIdentifier == "com.apple.Safari")
    }

    @Test func symlinkIntoAnUntrustedDirectoryRemainsUnavailable() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let bundle = root.appendingPathComponent("Outside.app")
        try FileManager.default.createDirectory(at: bundle.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let data = try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": "com.example.outside", "CFBundlePackageType": "APPL"
        ], format: .xml, options: 0)
        try data.write(to: bundle.appendingPathComponent("Contents/Info.plist"))
        let link = root.appendingPathComponent("Alias.app")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: bundle)
        #expect(Bundle(url: link.resolvingSymlinksInPath())?.bundleIdentifier == "com.example.outside")
        #expect(throws: (any Error).self) {
            try DesktopApplicationLauncher.resolve("com.example.outside") { _ in [link] }
        }
    }

    @Test func aliasesRequireExactRegisteredNameAndBundleSuffix() {
        let types = [["CFBundleURLSchemes": ["codex"]]]
        #expect(DesktopApplicationLauncher.hasRegisteredName("Codex", bundleID: "com.openai.codex", urlTypes: types))
        #expect(!DesktopApplicationLauncher.hasRegisteredName("Codex", bundleID: "app.CodexBar", urlTypes: types))
        #expect(!DesktopApplicationLauncher.hasRegisteredName("Codex", bundleID: "com.openai.codex", urlTypes: nil))
        #expect(!DesktopApplicationLauncher.hasRegisteredName("code", bundleID: "com.openai.codex", urlTypes: types))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SLOPPY_CHECK_CODEX_APP"] == "1"))
    func installedCodexIsResolvedByNameWithoutLaunching() async throws {
        let url = try await DesktopApplicationLauncher.locate("Codex")
        #expect(Bundle(url: url)?.bundleIdentifier == "com.openai.codex")
    }

    @Test func systemBundleIDSkipsUnrelatedApplications() throws {
        let calculator = URL(fileURLWithPath: "/System/Applications/Calculator.app", isDirectory: true)
        var scanned: [String] = []
        let url = try DesktopApplicationLauncher.resolve("com.apple.calculator") { root in
            scanned.append(root.path)
            return [calculator]
        }
        #expect(scanned == ["/System/Applications"])
        #expect(url.path == calculator.path)
    }

    @Test func resolvesInstalledAppsWithoutLaunchingThem() throws {
        let result = try DesktopApplicationLauncher.resolve("Calculator")
        #expect(result.lastPathComponent == "Calculator.app")
        let id = try #require(Bundle(url: result)?.bundleIdentifier)
        #expect(try DesktopApplicationLauncher.resolve(id) == result)
    }

    @Test(arguments: ["", "/Applications/Calendar.app", "file:///tmp/other.app", "https://example.com",
                      "Calculator --args test", "Calculator\nOther", "../Calendar", "DefinitelyNotInstalled"])
    func rejectsNonAppInputs(_ name: String) {
        #expect(throws: (any Error).self) { try DesktopApplicationLauncher.resolve(name) }
    }
}
