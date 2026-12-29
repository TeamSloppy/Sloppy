import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import AnyLanguageModel
import Testing
@testable import PluginSDK

private actor ProgressCount {
    private(set) var value = 0
    func increment() { value += 1 }
}

@Suite struct OAuthStreamTerminationTests {
    @Test func reasoningAndToolDeltasKeepTheStreamActiveWithoutAssistantText() async throws {
        let progress = ProgressCount()
        let session = makeSession("progress")
        let activity = ModelStreamActivity { await progress.increment() }
        try await ModelStreamActivity.$current.withValue(activity) {
            for try await _ in session.streamResponse(to: "Run", generating: String.self) {
                Issue.record("Internal progress leaked as assistant text")
            }
        }
        #expect(await progress.value == 2)
        #expect(ModelStreamActivity.current == nil)
    }

    @Test(arguments: [true, false])
    func cleanEOFWithPartialTextAndPendingToolIsAnInterruption(streaming: Bool) async throws {
        let session = makeSession("truncated")
        session.toolExecutionDelegate = SloppyToolExecutionDelegate { request in
            Issue.record("An unterminated response must not execute a tool")
            return .init(tool: request.tool, ok: true)
        }
        do {
            try await consume(session, streaming: streaming)
            Issue.record("Partial text was accepted as a final answer")
        } catch let error as URLError {
            #expect(error.code == .networkConnectionLost)
        }
    }

    @Test(arguments: ["failed", "incomplete", "error"], [true, false])
    func explicitFailureIsNotSuccessfulOrRetriedAsEOF(event: String, streaming: Bool) async throws {
        await #expect(throws: OpenAIError.self) {
            try await consume(makeSession(event), streaming: streaming)
        }
    }

    private func makeSession(_ event: String) -> LanguageModelSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TerminationProtocol.self]
        let model = OpenAIOAuthModel(baseURL: URL(string: "https://fixture.invalid/")!.appendingPathComponent(event),
            bearerToken: "fixture", model: "fixture", session: URLSession(configuration: configuration))
        return LanguageModelSession(model: model)
    }

    private func consume(_ session: LanguageModelSession, streaming: Bool) async throws {
        if streaming {
            for try await _ in session.streamResponse(to: "Run", generating: String.self) {}
        } else {
            _ = try await session.respond(to: "Run")
        }
    }
}

private final class TerminationProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let event = url.deletingLastPathComponent().lastPathComponent
        let last: String
        switch event {
        case "progress":
            #expect(request.timeoutInterval >= 120)
            last = #"{"type":"response.completed","response":{"id":"fixture","output":[]}}"#
        case "failed":
            last = #"{"type":"response.failed","response":{"error":{"code":"invalid_request_error"}}}"#
        case "incomplete":
            last = #"{"type":"response.incomplete","response":{"incomplete_details":{"reason":"max_output_tokens"}}}"#
        case "error":
            last = #"{"type":"error","code":"invalid_request_error"}"#
        default:
            last = #"{"type":"response.output_item.added","output_index":0,"item":{"type":"function_call","call_id":"c","name":"write","arguments":"{}"}}"#
        }
        let prefix = event == "progress" ? """
        data: {"type":"response.reasoning_summary_text.delta","delta":"step"}

        data: {"type":"response.output_item.added","output_index":0,"item":{"type":"function_call","name":"read","call_id":"c","arguments":""}}
        """ : #"data: {"type":"response.output_text.delta","delta":"Draft"}"#
        let stream = """
        \(prefix)

        data: \(last)

        """
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
            headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(stream.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
