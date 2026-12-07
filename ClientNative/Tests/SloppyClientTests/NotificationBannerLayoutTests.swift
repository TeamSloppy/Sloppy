#if os(macOS)
import AppKit
import SloppyClientCore
import SloppyClientUI
import SwiftUI
import Testing

@MainActor
@Test func notificationBannerStaysCompactInTallWindow() throws {
    let renderer = ImageRenderer(content: NotificationBanner(item: .init(
        id: "attention", title: "Confirm the release",
        message: "An open pull request adds a confirmation step before releasing.", accentColor: .orange,
        symbol: "bell.badge"
    ), onOpen: {}, onDismiss: {}).frame(maxWidth: 420))
    renderer.proposedSize = ProposedViewSize(width: 320, height: 1_000)
    let image = try #require(renderer.nsImage)
    #expect(image.size.width == 320)
    #expect(image.size.height > 40)
    #expect(image.size.height < 160)
    let tiff = try #require(image.tiffRepresentation)
    let bitmap = try #require(NSBitmapImageRep(data: tiff))
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    try png.write(to: URL(fileURLWithPath: "/private/tmp/sloppy-worker-notification-banner.png"))
}

@Test func attentionBannerShowsTheSourceTitleOnce() {
    let title = "Confirm the release"
    let reason = "An open pull request adds a confirmation step."
    let message = "\(title): \(reason)"
    #expect(AppNotification(type: .proactiveAttention, title: title, message: message).bannerMessage == reason)
    #expect(AppNotification(type: .agentError, title: title, message: message).bannerMessage == message)
    #expect(AppNotification(type: .proactiveAttention, title: "2 items need your attention", message: message)
        .bannerMessage == message)
}
#endif
