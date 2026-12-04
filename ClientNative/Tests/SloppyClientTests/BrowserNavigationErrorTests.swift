import Foundation
import Testing
@testable import SloppyClient

@Suite("Browser navigation error presentation")
@MainActor
struct BrowserNavigationErrorTests {
    private let invalid = BrowserNavigationDiagnostic(WorkspaceBrowserRuntimeError.invalidURL)

    @Test func automaticallyHidesAfterTheDefaultIntervalWithoutRemovingTheFailure() async throws {
        let timer = ManualBannerTimer()
        let banner = BrowserNavigationErrorPresentation(sleep: timer.sleep)
        banner.present(invalid)
        let task = try #require(banner.dismissalTask)
        let tick = try await timer.next()
        #expect(tick.duration == .seconds(8))
        #expect(banner.isVisible)
        tick.fire()
        await task.value
        #expect(!banner.isVisible)
        #expect(banner.failure?.diagnostic == invalid)
    }

    @Test func manualDismissAndStaleTimeoutDoNotSuppressARepeatedFailure() async throws {
        let timer = ManualBannerTimer()
        let banner = BrowserNavigationErrorPresentation(sleep: timer.sleep)
        banner.present(invalid)
        let first = try #require(banner.failure?.id)
        let oldTask = try #require(banner.dismissalTask)
        let oldTick = try await timer.next()
        banner.dismiss(first)
        #expect(!banner.isVisible)
        #expect(banner.failure?.id == first)

        banner.present(invalid)
        let second = try #require(banner.failure?.id)
        let newTask = try #require(banner.dismissalTask)
        let newTick = try await timer.next()
        #expect(first != second)
        oldTick.fire()
        await oldTask.value
        banner.dismiss(first)
        #expect(banner.isVisible)
        newTick.fire()
        await newTask.value
        #expect(!banner.isVisible)
        #expect(banner.failure?.id == second)
    }

    @Test func readingDetailsSurvivesTimeoutAndClosingGetsAFreshInterval() async throws {
        let timer = ManualBannerTimer()
        let banner = BrowserNavigationErrorPresentation(sleep: timer.sleep)
        banner.present(invalid)
        let id = try #require(banner.failure?.id)
        let oldTask = try #require(banner.dismissalTask)
        let oldTick = try await timer.next()
        banner.setDetails(true, for: id)
        oldTick.fire()
        await oldTask.value
        #expect(banner.isVisible && banner.showsDetails)
        banner.setDetails(false, for: id)
        let restartedTask = try #require(banner.dismissalTask)
        let restarted = try await timer.next()
        #expect(restarted.duration == .seconds(8))
        restarted.fire()
        await restartedTask.value
        #expect(!banner.isVisible && !banner.showsDetails)
    }

    @Test func diagnosticsIdentifyTheCauseWithoutRenderingUntrustedDescriptions() {
        let address = "https://secret-user:secret-password@example.test/path?secret-token#secret-fragment"
        let userInfo: [String: Any] = [
            NSLocalizedDescriptionKey: "could not open \(address)",
            NSURLErrorFailingURLErrorKey: URL(string: address) as Any,
        ]
        let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorUnsupportedURL, userInfo: userInfo)
        let diagnostic = BrowserNavigationDiagnostic(error)
        #expect(diagnostic.domain == NSURLErrorDomain)
        #expect(diagnostic.code == NSURLErrorUnsupportedURL)
        #expect(diagnostic.message.contains("unsupported URL scheme"))
        #expect(!diagnostic.message.contains("secret"))
        #expect(invalid.message.contains("unsupported scheme"))
        #expect(invalid.domain == nil && invalid.code == nil)

        let webKit = BrowserNavigationDiagnostic(NSError(domain: "WebKitErrorDomain", code: 102, userInfo: userInfo))
        #expect(webKit.domain == "WebKitErrorDomain" && webKit.code == 102)
        #expect(!webKit.message.contains("secret"))
        let untrusted = BrowserNavigationDiagnostic(NSError(domain: address, code: 42, userInfo: userInfo))
        #expect(untrusted.domain == nil && untrusted.code == 42)
        #expect(!untrusted.message.contains("secret"))
    }
}

@MainActor
private final class ManualBannerTimer {
    struct Tick {
        let duration: Duration
        let resume: CheckedContinuation<Void, any Error>

        // Deliberately ignore cancellation, simulating a stale wakeup that was
        // already queued when the error changed or the details opened.
        func fire() { resume.resume() }
    }

    private var ticks: [Tick] = []

    func sleep(_ duration: Duration) async throws {
        try await withCheckedThrowingContinuation { ticks.append(Tick(duration: duration, resume: $0)) }
    }

    func next() async throws -> Tick {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while ticks.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
        return try #require(ticks.isEmpty ? nil : ticks.removeFirst())
    }
}
