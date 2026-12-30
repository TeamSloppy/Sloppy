import Foundation

/// A skill is an instruction document, never a program. Only its summary is made
/// available by default. The user can explicitly attach a skill for one turn.
public struct LocalSkill: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let agentID: UUID
    public let markdown: String
    public let name: String
    public let summary: String

    public init(id: UUID = UUID(), agentID: UUID, markdown: String) throws {
        let text = markdown.replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 18_000, text.hasPrefix("---\n"),
              let end = text.range(of: "\n---\n"), !text[end.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw LocalToolError.skillFormat }

        let header = text[..<end.lowerBound].split(separator: "\n").dropFirst()
        func field(_ key: String) -> String {
            guard let index = header.firstIndex(where: { $0.hasPrefix(key + ":") }) else { return "" }
            var value = header[index].dropFirst(key.count + 1).trimmingCharacters(in: .whitespaces)
            if [">", "|", ">-", "|-"].contains(value) {
                value = header.dropFirst(index - header.startIndex + 1)
                    .prefix { $0.first?.isWhitespace == true }
                    .map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
            }
            return value.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        }
        let name = field("name")
        let summary = field("description")
        guard !name.isEmpty, name.count <= 64, !summary.isEmpty, summary.count <= 800,
              name.range(of: #"^[a-z0-9][a-z0-9_-]*$"#, options: .regularExpression) != nil
        else { throw LocalToolError.skillFormat }
        self.id = id
        self.agentID = agentID
        self.markdown = text
        self.name = name
        self.summary = summary
    }

    private static let builtInOwner = UUID()
    public var isBuiltIn: Bool { agentID == Self.builtInOwner }

    public static let builtIns: [Self] = {
        guard let root = Bundle.module.url(forResource: "Skills", withExtension: nil),
              let folders = try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
              ) else { return [] }
        return folders.compactMap { folder in
            guard let text = try? String(contentsOf: folder.appendingPathComponent("SKILL.md"), encoding: .utf8) else {
                return nil
            }
            return try? Self(agentID: builtInOwner, markdown: text)
        }.sorted { $0.name < $1.name }
    }()

    public static func available(in catalog: LocalCatalog, for agentID: UUID) -> [Self] {
        builtIns + catalog.skills.filter { $0.agentID == agentID }.sorted { $0.name < $1.name }
    }
}
