import Foundation
import CoreGraphics
import CryptoKit
import SloppyClientCore

struct LiveWindow: Identifiable, Equatable {
    let id: CGWindowID
    let pid: pid_t
    let name: String
    let title: String
    private(set) var number: Int?

    private var caption: String {
        let value = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty || value == name ? "Untitled window" : value
    }

    var displayTitle: String {
        guard let number else { return caption }
        return "\(caption) (\(number))"
    }

    var sharingLabel: String { name + " · " + displayTitle }

    // Number only indistinguishable windows, before filtering the list.
    static func labeled(_ windows: [Self]) -> [Self] {
        let groups = Dictionary(grouping: windows, by: { [$0.name, $0.caption] })
        var counts: [[String]: Int] = [:]
        return windows.map { window in
            let key = [window.name, window.caption]
            guard let group = groups[key], group.count > 1 else { return window }
            var result = window
            counts[key, default: 0] += 1
            result.number = counts[key]
            return result
        }
    }

    func matches(_ query: String) -> Bool {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty || name.localizedStandardContains(text) || displayTitle.localizedStandardContains(text)
    }
}

/// Cache only a digest. A moved window needs a new origin even if every
/// pixel stayed the same. Commit the digest only after Core accepts the turn.
struct LiveFrame: Equatable {
    let window: LiveWindow
    let frame: CGRect
    let digest: SHA256.Digest

    init(window: LiveWindow, image: DesktopImageCapture) {
        self.window = window
        self.frame = image.frame
        self.digest = SHA256.hash(data: image.png)
    }

    static func attachments(_ image: DesktopImageCapture) throws -> [ChatAttachmentUpload] {
        let metadata = try JSONEncoder().encode(image.result)
        return [image.attachment, .init(name: "Window coordinates.json", mimeType: "application/json",
                                       sizeBytes: metadata.count, contentBase64: metadata.base64EncodedString())]
    }
}
