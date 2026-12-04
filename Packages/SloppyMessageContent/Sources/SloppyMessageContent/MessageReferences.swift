import Foundation

public struct MessageReference: Sendable, Equatable, Codable {
    public enum Kind: String, Sendable, Codable {
        case task
        case skill
    }

    public let kind: Kind
    public var start: Int
    public let length: Int
    public let text: String
    public let label: String
    public let projectId: String?
    public let taskId: String?
    public let agentId: String?
    public let skillId: String?

    public init(start: Int, text: String, label: String, projectId: String, taskId: String) {
        self.init(kind: .task, start: start, text: text, label: label, projectId: projectId, taskId: taskId)
    }

    public init(start: Int, text: String, label: String, agentId: String, skillId: String) {
        self.init(kind: .skill, start: start, text: text, label: label, agentId: agentId, skillId: skillId)
    }

    private init(
        kind: Kind, start: Int, text: String, label: String,
        projectId: String? = nil, taskId: String? = nil, agentId: String? = nil, skillId: String? = nil
    ) {
        self.kind = kind
        self.start = start
        self.length = text.utf16.count
        self.text = text
        self.label = label
        self.projectId = projectId
        self.taskId = taskId
        self.agentId = agentId
        self.skillId = skillId
    }

    public func range(in content: String) -> Range<String.Index>? {
        let count = content.utf16.count
        guard start >= 0, start <= count, length > 0, length <= count - start,
              let range = Range(NSRange(location: start, length: length), in: content),
              content[range] == text else { return nil }
        return range
    }

    fileprivate var hasTarget: Bool {
        switch kind {
        case .task: projectId?.isEmpty == false && taskId?.isEmpty == false && agentId == nil && skillId == nil
        case .skill: agentId?.isEmpty == false && skillId?.isEmpty == false && projectId == nil && taskId == nil
        }
    }
}

public enum MessageReferences {
    private struct Payload: Codable {
        let references: [MessageReference]
    }

    private static let prefix = "<sloppy-references version=\"1\">\n"
    private static let suffix = "\n</sloppy-references>\n\n"

    public static func attaching(_ references: [MessageReference], to content: String) -> String {
        let references = validated(references, in: content)
        guard !references.isEmpty else { return content }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(Payload(references: references)) else { return content }
        return prefix + String(decoding: data, as: UTF8.self) + suffix + content
    }

    public static func extract(from content: String) -> (references: [MessageReference], content: String)? {
        // Annotations are the outer envelope. Preserve their original bytes for the runtime.
        let annotationEnd = annotationEnd(in: content)
        let input = content[annotationEnd...]
        guard input.hasPrefix(prefix) else { return nil }
        let start = input.index(input.startIndex, offsetBy: prefix.count)
        guard let end = input.range(of: suffix, range: start..<input.endIndex) else { return nil }
        let data = Data(input[start..<end.lowerBound].utf8)
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data) else { return nil }
        let body = String(input[end.upperBound...])
        return (validated(payload.references, in: body), String(content[..<annotationEnd]) + body)
    }

    private static func validated(_ references: [MessageReference], in content: String) -> [MessageReference] {
        var end = 0
        return references.sorted { $0.start < $1.start }.filter { reference in
            guard reference.start >= end, reference.hasTarget,
                  reference.range(in: content) != nil else { return false }
            end = reference.start + reference.length
            return true
        }
    }

    private static func annotationEnd(in content: String) -> String.Index {
        let prefix = "<sloppy-annotations version=\"1\">\n"
        let suffix = "\n</sloppy-annotations>\n\n"
        guard content.hasPrefix(prefix),
              let end = content.range(of: suffix, range: content.index(content.startIndex, offsetBy: prefix.count)..<content.endIndex) else {
            return content.startIndex
        }
        return end.upperBound
    }
}
