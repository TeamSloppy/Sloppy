import Foundation

/// A composer insertion keeps its wire text and a typed preview destination.
public struct ChatComposerReference: Codable, Equatable, Sendable {
    public enum Target: Codable, Equatable, Hashable, Sendable {
        case file(projectId: String, path: String)
        case session(agentId: String, sessionId: String)
        case skill(agentId: String, skillId: String)
        case command(agentId: String, name: String)
        case task(projectId: String, taskId: String)
        case website(URL)
    }

    public var rawText: String
    public var title: String
    public var detail: String
    public var target: Target
    public var endpoint: SloppyInstanceEndpoint?
    public var location: Int?

    public var isMessageReference: Bool {
        switch target {
        case .task, .skill: true
        default: false
        }
    }

    public func shifted(by offset: Int) -> Self {
        var reference = self
        reference.location = location.map { $0 + offset }
        return reference
    }

    public func range(in text: String) -> Range<String.Index>? {
        let count = text.utf16.count
        let length = rawText.utf16.count
        guard let location, location >= 0, location <= count, length > 0, length <= count - location,
              let range = Range(NSRange(location: location, length: length), in: text),
              text[range] == rawText else { return nil }
        return range
    }

    public init(rawText: String, title: String, detail: String = "", target: Target, endpoint: SloppyInstanceEndpoint? = nil) {
        self.rawText = rawText
        self.title = title
        self.detail = detail
        self.target = target
        self.endpoint = endpoint
    }

    public var systemImage: String {
        switch target {
        case .file: "doc"
        case .session: "bubble.left.and.bubble.right"
        case .skill: "sparkles"
        case .command: "command"
        case .task: "checkmark.circle"
        case .website: "globe"
        }
    }
}
