import Foundation
import Observation
import SloppyClientCore
import SloppyClientUI
import SwiftUI
import UniformTypeIdentifiers

struct ChatQueuedMessage: Identifiable, Equatable, Sendable {
    let id: UUID
    let content: String
    let attachments: [ChatComposerAttachment]
    let quotes: [ChatComposerQuote]
    let references: [ChatComposerReference]
    let retry: ChatComposerRetry?

    init(
        id: UUID = UUID(),
        content: String,
        attachments: [ChatComposerAttachment],
        quotes: [ChatComposerQuote] = [],
        references: [ChatComposerReference] = [],
        retry: ChatComposerRetry? = nil
    ) {
        self.id = id
        self.content = content
        self.attachments = attachments
        self.quotes = quotes
        self.references = references
        self.retry = retry
    }

    var displayText: String {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return quotes.isEmpty ? "Attachments only" : "Quoted text"
    }
}

struct ChatMessageQueue {
    private(set) var messages: [ChatQueuedMessage] = []

    var isEmpty: Bool { messages.isEmpty }

    @discardableResult
    mutating func enqueue(
        content: String,
        attachments: [ChatComposerAttachment],
        quotes: [ChatComposerQuote] = [],
        references: [ChatComposerReference] = [],
        retry: ChatComposerRetry? = nil
    ) -> ChatQueuedMessage {
        let message = ChatQueuedMessage(content: content, attachments: attachments, quotes: quotes, references: references, retry: retry)
        messages.append(message)
        return message
    }

    mutating func dequeue() -> ChatQueuedMessage? {
        guard !messages.isEmpty else { return nil }
        return messages.removeFirst()
    }

    mutating func cancel(id: UUID) {
        messages.removeAll { $0.id == id }
    }
}
