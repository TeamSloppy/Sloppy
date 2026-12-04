import Foundation
import Testing
import SloppyClientCore
@testable import SloppyFeatureChat

@Suite("Chat message queue")
struct ChatMessageQueueTests {
    @Test("queued messages preserve order and attachments")
    func preservesOrderAndAttachments() throws {
        let attachment = ChatComposerAttachment(
            name: "context.txt",
            mimeType: "text/plain",
            data: Data("context".utf8)
        )
        var queue = ChatMessageQueue()

        let first = queue.enqueue(content: "first", attachments: [attachment])
        let second = queue.enqueue(content: "second", attachments: [])

        #expect(queue.dequeue() == first)
        #expect(queue.dequeue() == second)
        #expect(queue.isEmpty)
    }

    @Test("queued quotes keep their identity and send as structured annotations")
    func preservesQuotes() throws {
        let quote = ChatComposerQuote(text: "first line\r\nsecond line")
        var queue = ChatMessageQueue()

        let message = queue.enqueue(content: "My question", attachments: [], quotes: [quote])

        #expect(queue.dequeue()?.quotes == [quote])
        #expect(message.displayText == "My question")
        let sent = try #require(ChatSentAnnotations.extract(from:
            ChatComposerQuote.messageContent(message.content, quotes: message.quotes)))
        #expect(sent.annotations.map(\.selectedText) == ["first line\nsecond line"])
        #expect(sent.content == "My question")
        let annotationOnly = try #require(ChatSentAnnotations.extract(from:
            ChatComposerQuote.messageContent("", quotes: [quote])))
        #expect(annotationOnly.content.isEmpty)
        #expect(annotationOnly.annotations == sent.annotations)
    }

    @Test func preservesOnlySelectedTaskAndSkillAlongsideAnnotations() throws {
        let body = "😀 #TASK and #TASK with @review."
        var task = ChatComposerReference(rawText: "#TASK", title: "Fix sync",
            target: .task(projectId: "project", taskId: "TASK"))
        task.location = try #require(body.range(of: "#TASK", options: .backwards)).lowerBound.utf16Offset(in: body)
        var skill = ChatComposerReference(rawText: "@review", title: "Review",
            target: .skill(agentId: "agent", skillId: "team/review"))
        skill.location = try #require(body.range(of: "@review")).lowerBound.utf16Offset(in: body)
        var queue = ChatMessageQueue()
        queue.enqueue(content: body, attachments: [], quotes: [.init(text: "Quote")], references: [task, skill])

        let queued = queue.dequeue()
        let message = try #require(queued)
        let raw = ChatComposerQuote.messageContent(message.content, quotes: message.quotes, references: message.references)
        let presentation = ChatUserMessagePresentation(message: .init(role: .user, segments: [.init(kind: .text, text: raw)]))

        #expect(raw.contains("<sloppy-references version=\"1\">"))
        #expect(presentation.segments.first?.text == body)
        #expect(presentation.referencesBySegment[0] == [task, skill])
        #expect(presentation.annotations.map(\.selectedText) == ["Quote"])
    }

    @Test("queued message can be cancelled by identity")
    func cancelsByIdentity() throws {
        var queue = ChatMessageQueue()
        let first = queue.enqueue(content: "first", attachments: [])
        let second = queue.enqueue(content: "second", attachments: [])

        queue.cancel(id: first.id)

        #expect(queue.messages == [second])
    }
}
