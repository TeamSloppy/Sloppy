import Foundation
import CryptoKit
import SloppyMessageContent
import Observation
import SloppyClientCore
import SloppyClientUI
import SwiftUI
import Textual
import UniformTypeIdentifiers

public enum ChatComposerDictationPhase: Sendable, Equatable {
    case idle
    case starting
    case recording
    case transcribing
}

public struct ChatComposerAttachment: Identifiable, Sendable, Equatable, Codable {
    public let id: UUID
    public let name: String
    public let mimeType: String
    public let data: Data
    public var annotations: [ChatImageAnnotation]
    public var markup: ChatImageMarkup? = nil

    public init(
        id: UUID = UUID(),
        name: String,
        mimeType: String,
        data: Data,
        annotations: [ChatImageAnnotation] = []
    ) {
        self.id = id
        self.name = name
        self.mimeType = mimeType
        self.data = data
        self.annotations = annotations
    }

    public var sizeBytes: Int {
        uploadData.count
    }

    var uploadData: Data { markup?.pngData ?? data }
    var uploadMIMEType: String { markup == nil ? mimeType : "image/png" }
    var uploadName: String { markup == nil ? name : (name as NSString).deletingPathExtension + ".png" }

    var upload: ChatAttachmentUpload {
        ChatAttachmentUpload(
            name: uploadName,
            mimeType: uploadMIMEType,
            sizeBytes: sizeBytes,
            contentBase64: uploadData.base64EncodedString()
        )
    }

    var messageAttachment: ChatAttachment {
        ChatAttachment(
            id: id.uuidString.lowercased(),
            name: uploadName,
            mimeType: uploadMIMEType,
            sizeBytes: sizeBytes,
            previewData: uploadMIMEType.hasPrefix("image/") ? uploadData : nil
        )
    }
}

public struct ChatComposerQuote: Identifiable, Sendable, Equatable, Codable {
    public struct Source: Sendable, Equatable, Codable {
        public let messageID: String
        public let segmentIndex: Int
        public var location: TextAnnotationLocation {
            TextAnnotationLocation(scope: scope, content: content, range: NSRange(location: offset, length: length))
        }

        private let scope: String
        private let content: String
        private let offset: Int
        private let length: Int

        init(messageID: String, segmentIndex: Int, location: TextAnnotationLocation) {
            self.messageID = messageID
            self.segmentIndex = segmentIndex
            self.scope = location.scope
            self.content = location.content
            self.offset = location.range.location
            self.length = location.range.length
        }
    }

    public let id: UUID
    public let text: String
    public var comment: String
    public let source: Source?
    public let browserSource: ChatImageAnnotation.BrowserSource?

    public init(id: UUID = UUID(), text: String, comment: String = "", source: Source? = nil,
                browserSource: ChatImageAnnotation.BrowserSource? = nil) {
        self.id = id
        self.text = text
        self.comment = comment
        self.source = source
        self.browserSource = browserSource
    }

    static func messageContent(
        _ content: String, quotes: [Self], attachments: [ChatComposerAttachment] = [],
        references: [ChatComposerReference] = []
    ) -> String {
        let content = MessageReferences.attaching(references.compactMap(\.messageReference), to: content)
        let textAnnotations = quotes.map {
            ChatSentAnnotations.Annotation(
                selectedText: $0.text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"),
                comment: $0.comment.trimmingCharacters(in: .whitespacesAndNewlines),
                source: $0.browserSource?.annotationContext
            )
        }
        let imageAnnotations = attachments.enumerated().flatMap { index, attachment in
            attachment.annotations.map { annotation in
                ChatSentAnnotations.Annotation(
                    selectedText: "Image attachment \(index + 1): \(attachment.uploadName)\n"
                        + "Coordinates are percentages of the original image; origin is top-left.\n"
                        + annotation.region.coordinateDescription,
                    comment: annotation.comment,
                    source: annotation.browserSource?.annotationContext
                )
            }
        }
        return ChatSentAnnotations(annotations: textAnnotations + imageAnnotations).attaching(to: content)
            ?? legacyMessageContent(content, quotes: quotes, attachments: attachments)
    }

    private static func legacyMessageContent(
        _ content: String, quotes: [Self], attachments: [ChatComposerAttachment]
    ) -> String {
        let quotedText = quotes.map { quote in
            let text = quote.text
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .components(separatedBy: "\n")
                .map { "> \($0)" }
                .joined(separator: "\n")
            let comment = quote.comment.trimmingCharacters(in: .whitespacesAndNewlines)
            let note = comment.isEmpty ? text : "\(text)\nComment: \(comment)"
            guard let source = quote.browserSource else { return note }
            return note + "\n" + source.annotationContext
        }.joined(separator: "\n\n")
        let imageAnnotations = attachments.enumerated().compactMap { index, attachment -> String? in
            guard !attachment.annotations.isEmpty else { return nil }
            let notes = attachment.annotations.enumerated().map { number, annotation in
                let note = "\(number + 1). (\(annotation.region.coordinateDescription)) \(annotation.comment)"
                guard let source = annotation.browserSource else { return note }
                return note + "\n" + source.annotationContext
            }.joined(separator: "\n")
            return "Image annotations — attachment \(index + 1): \(attachment.uploadName)\n"
                + "Coordinates are percentages of the original image; origin is top-left.\n\(notes)"
        }.joined(separator: "\n\n")
        return [quotedText, imageAnnotations, content].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}

struct StoredComposerDraft {
    var text: String
    var attachments: [ChatComposerAttachment]
    var quotes: [ChatComposerQuote]
    var references: [ChatComposerReference] = []
    var retry: ChatComposerRetry?

    func followed(by later: Self) -> Self {
        let separator = text.isEmpty || later.text.isEmpty ? "" : "\n\n"
        return Self(text: text + separator + later.text,
                    attachments: attachments + later.attachments, quotes: quotes + later.quotes,
                    references: references + later.references.map { $0.shifted(by: text.utf16.count + separator.utf16.count) },
                    retry: retry ?? later.retry)
    }
}

/// A lost receipt leaves delivery uncertain. Only the exact request to the same chat can reuse its ID.
struct ChatComposerRetry: Codable, Equatable, Sendable {
    let messageID: UUID
    let fingerprint: Data

    struct Payload: Encodable {
        struct Attachment: Encodable {
            let name: String
            let mimeType: String
            let digest: Data
        }

        let endpoint: String
        let agentID: String
        let sessionID: String
        let content: String
        let attachments: [Attachment]
        let selectedModel: String?
        let reasoningEffort: String?

        var fingerprint: Data? {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            guard let data = try? encoder.encode(self) else { return nil }
            return Data(SHA256.hash(data: data))
        }
    }
}

enum PendingComposerTextMutation {
    case append(String)
    case replace(String)
}
