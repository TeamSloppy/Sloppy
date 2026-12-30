import Foundation
import Crypto

public struct SelectedMemory: Sendable {
    public let sourceID: String
    public let text: String
    public let kind: LocalNote.Kind

    public init(sourceID: String, text: String, kind: LocalNote.Kind) {
        self.sourceID = sourceID
        self.text = text
        self.kind = kind
    }
}

extension LocalLibrary {
    /// Keep a private local mapping so importing the same source twice never
    /// overwrites a local edit or resurrects something the user deliberately forgot.
    public func importAgent(
        source: String, remoteID: String, name: String, items: [SelectedMemory]
    ) throws -> (profile: LocalProfile, added: Int) {
        try database.transaction {
            func mapping(_ path: String) throws -> UUID {
                let identity = try JSONEncoder().encode([source, remoteID, path])
                return try database.importID(for: Data(SHA256.hash(data: identity)).base64EncodedString())
            }
            let id = try mapping("profile")
            if try database.record(id) == nil {
                try save(LocalProfile(id: id, name: name))
            }
            let target = try profile(id)
            var added = 0
            for item in items {
                var rest = item.text[...]
                var part = 0
                while !rest.isEmpty {
                    let piece = rest.prefix(2000)
                    rest = rest[piece.endIndex...]
                    let text = piece.trimmingCharacters(in: .whitespacesAndNewlines)
                    let noteID = try mapping("memory/\(part)/\(item.sourceID)")
                    part += 1
                    if try database.record(noteID) != nil || text.isEmpty { continue }
                    try save(LocalNote(id: noteID, agentID: target.id, text: text, kind: item.kind))
                    added += 1
                }
            }
            return (target, added)
        }
    }
}
