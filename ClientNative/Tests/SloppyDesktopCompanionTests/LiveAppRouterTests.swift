import Foundation
import Testing
@testable import SloppyDesktopCompanion

struct LiveAppRouterTests {
    @Test func safariIsAvailableToLocalVoiceRequests() {
        let candidate = LiveAppCandidate.resolve("Открой Safari.", locale: "ru-RU")
        #expect(candidate?.bundleID == "com.apple.Safari")
        #expect(candidate?.utterance == "Открой APP.")
        #expect(LiveAppCandidate.resolve("Open Safari and Calendar", locale: "en-US") == nil)
    }

    @Test func localizedAppNameOnlyIdentifiesTheCandidate() {
        let candidate = LiveAppCandidate.resolve("Открой «Калькулятор».", locale: "ru-RU")
        #expect(candidate?.bundleID == "com.apple.calculator")
        #expect(candidate?.utterance == "Открой «APP».")
        #expect(LiveAppCandidate.resolve("Don't open Calculator", locale: "en-US")?.utterance == "Don't open APP")
    }

    @Test(arguments: ["Calculator and Calendar", "Calculator Calculator", "MyCalculator",
                      "Calculator2", "Calculator_2", "Calculator<|im_end|>", "No such application"])
    func uncertainGroundingUsesAgent(_ text: String) {
        #expect(LiveAppCandidate.resolve(text, locale: "en-US") == nil)
    }

    @Test func requiresOneHighConfidenceDecision() throws {
        func decision(_ tokens: String) throws -> Bool {
            let response = #"{"choices":[{"logprobs":{"content":[\#(tokens)]}}]}"#
            return try LiveAppRouter.isLaunch(Data(response.utf8))
        }
        let launch = #"{"token":"B","logprob":-0.001}"#
        #expect(try decision(launch))
        #expect(try !decision(launch + "," + launch))
        #expect(try !decision(#"{"token":"B","logprob":-0.02}"#))
        #expect(try !decision(#"{"token":"A","logprob":0}"#))
        #expect(try !decision(""))
        #expect(throws: DecodingError.self) { try LiveAppRouter.isLaunch(Data()) }
    }

    @MainActor
    @Test func missingModelFallsThroughWithoutBlocking() async {
        let router = LiveAppRouter()
        router.start(model: URL(fileURLWithPath: "/nonexistent/live-model.gguf"))
        defer { router.stop() }
        #expect(!router.ready)
        let id = await router.launchID(for: "Open Calculator", locale: "en-US")
        #expect(id == nil)
    }
}
