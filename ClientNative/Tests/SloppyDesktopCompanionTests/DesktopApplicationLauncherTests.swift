import Foundation
import Testing
@testable import SloppyDesktopCompanion

struct DesktopApplicationLauncherTests {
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
