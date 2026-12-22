#if os(macOS)
import AppKit

@MainActor
struct ComposerWebsitePaste {
    static let titleType = NSPasteboard.PasteboardType("public.url-name")

    private let url: URL
    private let title: String

    init?(_ pasteboard: NSPasteboard) {
        guard let items = pasteboard.pasteboardItems, items.count == 1, let item = items.first,
              let address = item.string(forType: .URL) ?? item.string(forType: .string) else { return nil }
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host(), !host.isEmpty else { return nil }
        self.url = url
        let name = item.string(forType: Self.titleType)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        title = name.flatMap { $0.isEmpty ? nil : $0 } ?? host
    }

    func markdown(selectedText: String) -> String {
        let label = (selectedText.allSatisfy(\.isWhitespace) ? title : selectedText)
            .components(separatedBy: .newlines).joined(separator: " ")
        let escapedLabel = label.replacingOccurrences(
            of: #"([\\\[\]*_~`<>&])"#, with: #"\\$1"#, options: .regularExpression
        )
        let address = url.absoluteString
        // Angle brackets preserve literal parentheses in a Markdown destination.
        let destination = address.contains("(") || address.contains(")") ? "<\(address)>" : address
        return "[\(escapedLabel)](\(destination))"
    }
}
#endif
