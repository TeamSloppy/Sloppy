import Foundation
import Observation
import Synchronization
import Testing
import SloppyClientCore
@testable import SloppyFeatureChat

@Suite("ChatTranscriptState")
@MainActor
struct ChatTranscriptStateTests {
    @Test("replaceAll exposes the entire loaded session history")
    func replaceAllShowsFullHistory() {
        let transcript = ChatTranscriptState()
        let messages = makeMessages(count: 150)

        transcript.replaceAll(messages)

        #expect(transcript.messages.count == 150)
        #expect(transcript.messages.first?.id == "msg-0")
        #expect(transcript.messages.last?.id == "msg-149")
        #expect(transcript.hasEarlierMessages == false)
        #expect(transcript.hiddenMessageCount == 0)
    }

    @Test("append keeps all messages visible for mouse scrolling")
    func appendKeepsFullHistoryVisible() {
        let transcript = ChatTranscriptState()
        transcript.replaceAll(makeMessages(count: 70))

        transcript.append(message(id: "msg-70", index: 70))

        #expect(transcript.messages.count == 71)
        #expect(transcript.messages.first?.id == "msg-0")
        #expect(transcript.messages.last?.id == "msg-70")
        #expect(transcript.hasEarlierMessages == false)
    }

    @Test("upsert preserves full visible history")
    func upsertPreservesFullVisibleHistory() {
        let transcript = ChatTranscriptState()
        transcript.replaceAll(makeMessages(count: 80))

        transcript.upsert(message(id: "msg-10", index: 10, text: "updated"))
        transcript.upsert(message(id: "msg-80", index: 80))

        #expect(transcript.messages.count == 81)
        #expect(transcript.messages.first?.id == "msg-0")
        #expect(transcript.messages[10].textContent == "updated")
        #expect(transcript.messages.last?.id == "msg-80")
        #expect(transcript.hasEarlierMessages == false)
    }

    @Test("stream updates leave the greeting and composer observation untouched")
    func tracksOnlyEmptyTransitions() {
        let transcript = ChatTranscriptState()
        transcript.replaceAll(makeMessages(count: 500))
        let changed = Mutex(false)
        withObservationTracking {
            _ = transcript.isEmpty
        } onChange: {
            changed.withLock { $0 = true }
        }
        transcript.upsert(message(id: "msg-499", index: 499, text: "partial"))
        transcript.append(message(id: "msg-500", index: 500))
        #expect(!changed.withLock { $0 })
        transcript.clear()
        #expect(changed.withLock { $0 })
        #expect(transcript.isEmpty)
    }

    @Test("a delayed history response preserves an in-flight local send")
    func preservesOptimisticMessageDuringHydration() {
        let transcript = ChatTranscriptState()
        let pending = message(id: "optimistic-user-1", index: 2)
        transcript.append(pending)
        let history = makeMessages(count: 2)
        transcript.hydrate(history)
        #expect(transcript.messages == history + [pending])
        transcript.removeAll { $0.id == pending.id }
        #expect(transcript.messages == history)
        #expect(!transcript.isEmpty)
    }

    @Test("stream deltas accumulate between and across flushes, then yield to the final message")
    func accumulatesStreamDeltas() async throws {
        let url = try #require(URL(string: "http://127.0.0.1:25102"))
        let model = ChatScreenViewModel(
            apiClient: SloppyAPIClient(baseURL: url),
            settings: ClientSettings(),
            connectionMonitor: ConnectionMonitor(baseURL: url),
            onOpenSettings: {}
        )
        defer { model.stop() }
        for (cursor, text) in ["Hi", " ", "Ada", "\n", "ha", "ha"].enumerated() {
            await model.handleStreamUpdate(
                ChatStreamUpdate(kind: .sessionDelta, cursor: cursor, messageText: text),
                agentId: "a", sessionId: "chat"
            )
            if cursor == 2 { model.flushPendingStreamingAssistantText() }
        }
        model.flushPendingStreamingAssistantText()
        #expect(model.messages.map(\.textContent) == ["Hi Ada\nhaha"])
        await model.handleStreamUpdate(
            ChatStreamUpdate(kind: .sessionDelta, cursor: 6, messageText: "!"),
            agentId: "a", sessionId: "chat"
        )
        let final = message(id: "answer", index: 1, text: "Hi Ada\nhaha!")
        await model.handleStreamUpdate(
            ChatStreamUpdate(kind: .sessionEvent, cursor: 7, message: final),
            agentId: "a", sessionId: "chat"
        )
        model.flushPendingStreamingAssistantText()
        #expect(model.messages == [final])
    }

    @Test("streaming follows the tail only while the reader stays at the bottom")
    func preservesReadingPositionAcrossRevisions() {
        var policy = ChatTranscriptScrollPolicy()
        let results = [
            policy.shouldScroll(revision: 1, nearBottom: false),
            policy.shouldScroll(revision: 1, nearBottom: true),
            policy.shouldScroll(revision: 2, nearBottom: false),
            policy.shouldScroll(revision: 2, nearBottom: false),
            policy.shouldScroll(revision: 3, nearBottom: false),
            policy.shouldScroll(revision: 4, nearBottom: true),
            policy.shouldScroll(revision: 5, nearBottom: false)
        ]
        #expect(results == [true, false, true, false, false, false, true])
    }

    @Test("reopening an unchanged tab follows the tail only if it was previously visible")
    func reopensUnchangedTranscript() {
        var policy = ChatTranscriptScrollPolicy()
        _ = policy.shouldScroll(revision: 1, nearBottom: false)
        _ = policy.shouldScroll(revision: 1, nearBottom: true)
        let atTail = policy.shouldScroll(revision: 1, nearBottom: false, newViewport: true)
        #expect(atTail)
        _ = policy.shouldScroll(revision: 1, nearBottom: false)
        let readingHistory = policy.shouldScroll(revision: 1, nearBottom: false, newViewport: true)
        #expect(!readingHistory)
    }

    private func makeMessages(count: Int) -> [ChatMessage] {
        (0..<count).map { message(id: "msg-\($0)", index: $0) }
    }

    private func message(id: String, index: Int, text: String? = nil) -> ChatMessage {
        ChatMessage(
            id: id,
            role: index.isMultiple(of: 2) ? .user : .assistant,
            segments: [ChatMessageSegment(kind: .text, text: text ?? "message \(index)")],
            createdAt: Date(timeIntervalSince1970: TimeInterval(index))
        )
    }
}
