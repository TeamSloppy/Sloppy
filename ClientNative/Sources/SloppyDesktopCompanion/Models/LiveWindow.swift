import Foundation
import CoreGraphics
import CryptoKit
import SloppyClientCore

struct LiveWindow: Identifiable, Equatable {
    let id: CGWindowID
    let pid: pid_t
    let name: String
    let title: String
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
