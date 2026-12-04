import Foundation
import SloppyClientCore
import SloppyMessageContent

/// A versioned message-content envelope keeps annotation snapshots in Core history,
/// including on servers that only accept plain text. Ordinary Markdown is never inferred
/// to be an annotation. Unknown or malformed envelopes remain visible as original text.
struct ChatSentAnnotations: Codable, Sendable, Equatable {
    struct Annotation: Codable, Sendable, Equatable {
        let selectedText: String
        let comment: String
        var source: String? = nil
    }

    let annotations: [Annotation]

    private static let prefix = "<sloppy-annotations version=\"1\">\n"
    private static let closingTag = "\n</sloppy-annotations>"
    private static let bodySeparator = "\n\n"

    func attaching(to content: String) -> String? {
        guard !annotations.isEmpty else { return content }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self), let json = String(data: data, encoding: .utf8) else { return nil }
        return Self.prefix + json + Self.closingTag + Self.bodySeparator + content
    }

    static func extract(from content: String) -> (annotations: [Annotation], content: String)? {
        guard content.hasPrefix(prefix),
              let end = content.range(of: closingTag, range: content.index(content.startIndex, offsetBy: prefix.count)..<content.endIndex),
              let data = content[content.index(content.startIndex, offsetBy: prefix.count)..<end.lowerBound].data(using: .utf8),
              let payload = try? JSONDecoder().decode(Self.self, from: data),
              !payload.annotations.isEmpty else { return nil }
        let remainder = content[end.upperBound...]
        if remainder.hasPrefix(bodySeparator) {
            return (payload.annotations, String(remainder.dropFirst(bodySeparator.count)))
        }
        // Core trims trailing whitespace when the message contains only annotations and attachments.
        guard remainder.allSatisfy(\.isWhitespace) else { return nil }
        return (payload.annotations, "")
    }
}

extension ChatComposerReference {
    var messageReference: MessageReference? {
        guard let start = location else { return nil }
        switch target {
        case .task(let projectId, let taskId):
            return .init(start: start, text: rawText, label: title, projectId: projectId, taskId: taskId)
        case .skill(let agentId, let skillId):
            return .init(start: start, text: rawText, label: title, agentId: agentId, skillId: skillId)
        default:
            return nil
        }
    }

    init?(_ reference: MessageReference) {
        let target: Target
        switch reference.kind {
        case .task:
            guard let projectId = reference.projectId, let taskId = reference.taskId else { return nil }
            target = .task(projectId: projectId, taskId: taskId)
        case .skill:
            guard let agentId = reference.agentId, let skillId = reference.skillId else { return nil }
            target = .skill(agentId: agentId, skillId: skillId)
        }
        self.init(rawText: reference.text, title: reference.label, target: target)
        location = reference.start
    }
}

struct ChatUserMessagePresentation {
    let segments: [ChatMessageSegment]
    let annotations: [ChatSentAnnotations.Annotation]
    let referencesBySegment: [Int: [ChatComposerReference]]

    init(message: ChatMessage) {
        guard message.role == .user else {
            self.segments = message.segments
            self.annotations = []
            self.referencesBySegment = [:]
            return
        }
        var segments: [ChatMessageSegment] = []
        var annotations: [ChatSentAnnotations.Annotation] = []
        var referencesBySegment: [Int: [ChatComposerReference]] = [:]
        for var segment in message.segments {
            if segment.kind == .text, let text = segment.text {
                let extracted = MessageReferences.extract(from: text)
                let readable = extracted?.content ?? text
                let annotated = ChatSentAnnotations.extract(from: readable)
                annotations += annotated?.annotations ?? []
                let body = annotated?.content ?? readable
                guard !body.isEmpty || (extracted == nil && annotated == nil) else { continue }
                if let extracted, !extracted.references.isEmpty {
                    referencesBySegment[segments.count] = extracted.references.compactMap(ChatComposerReference.init)
                }
                segment.text = body
            }
            segments.append(segment)
        }
        self.segments = segments
        self.annotations = annotations
        self.referencesBySegment = referencesBySegment
    }
}
