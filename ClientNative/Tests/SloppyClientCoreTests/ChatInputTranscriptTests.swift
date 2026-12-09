import Foundation
import Testing
@testable import SloppyClientCore

struct ChatInputTranscriptTests {
    @Test func responseReplacesFormAtItsOriginalPositionAcrossPages() async throws {
        let detail = try JSONDecoder().decode(ChatSessionDetail.self, from: Data("""
        {
          "summary":{"id":"session","agentId":"agent","title":"Chat","messageCount":3,"updatedAt":6,"kind":"chat"},
          "events":[
            {"id":"question-event","type":"input_request","createdAt":1,"inputRequest":{
              "id":"question","createdAt":1,"mode":"plan","questions":[{
                "id":"scope","header":"Scope","question":"What should change?",
                "options":[{"id":"notes","label":"Agent notes"}],"allowCustomAnswer":false
              }]}},
            {"id":"between-event","type":"message","createdAt":2,"message":{
              "id":"between","createdAt":2,"role":"assistant","segments":[{"kind":"text","text":"Context"}]}},
            {"id":"summary-event","type":"message","createdAt":4,"message":{
              "id":"summary","createdAt":4,"role":"user","inputRequestId":"question",
              "segments":[{"kind":"text","text":"Fallback summary"}]}},
            {"id":"reply-event","type":"message","createdAt":5,"message":{
              "id":"reply","createdAt":5,"role":"assistant","segments":[{"kind":"text","text":"Continuing"}]}}
          ],
          "stateEvents":[{"id":"answer-event","type":"input_response","createdAt":3,"inputResponse":{
            "requestId":"question","status":"answered","userId":"owner",
            "answers":[{"questionId":"scope","selectedOptionId":"notes"}]
          }}]
        }
        """.utf8))

        let messages = detail.transcriptMessages
        #expect(messages.map(\.id) == ["input-request:question", "between", "reply"])
        let exchange = try #require(messages.first?.inputExchange)
        #expect(exchange.response?.status == .answered)
        #expect(exchange.answers == [.init(id: "scope", title: "What should change?", value: "Agent notes")])
        #expect(detail.pendingInputRequest == nil)
        #expect(detail.messages.contains { $0.id == "summary" })

        let cache = ClientCacheStore(path: ":memory:")
        await cache.cacheSessionDetail(agentId: "agent", detail: detail)
        let cached = await cache.loadSessionDetail(agentId: "agent", sessionId: "session")
        #expect(cached?.transcriptMessages == messages)
        #expect(cached?.messages.contains { $0.id == "summary" } == true)

        let pending = ChatSessionDetail(summary: detail.summary, events: Array(detail.events.prefix(2)))
        #expect(pending.transcriptMessages.first?.id == messages.first?.id)
        #expect(pending.transcriptMessages.first?.inputExchange?.response == nil)
    }
}
