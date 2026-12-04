import SwiftUI
import SloppyClientCore

#if os(macOS)
import AppKit
import Textual

public typealias ChatWebLinkOpenHandler = @MainActor @Sendable (URL) -> Bool

public extension EnvironmentValues {
    @Entry var chatWebLinkOpenHandler: ChatWebLinkOpenHandler? = nil
}
#endif

public typealias ChatFileOpenHandler = @MainActor @Sendable (SourceFileReference, ChatScreenViewModel) -> Void

public extension EnvironmentValues {
    @Entry var chatFileOpenHandler: ChatFileOpenHandler? = nil
}

struct ChatFileLinkModifier: ViewModifier {
    let viewModel: ChatScreenViewModel
    @Environment(\.chatFileOpenHandler) private var handler
    #if os(macOS)
    @Environment(\.chatWebLinkOpenHandler) private var openWebLink
    #endif

    func body(content: Content) -> some View {
        content.environment(\.openURL, OpenURLAction { url in
            guard let reference = SourceFileReference(url: url) else {
                let isLocalLink = url.isFileURL || url.scheme == nil
                    || (url.scheme?.contains(".") == true && !url.absoluteString.contains("://"))
                guard !isLocalLink else { return .discarded }
                #if os(macOS)
                if let event = NSApp.currentEvent,
                   event.type == .leftMouseDown || event.type == .leftMouseUp,
                   event.modifierFlags.contains(.command),
                   openWebLink?(url) == true {
                    return .handled
                }
                #endif
                return .systemAction
            }
            guard let handler else { return .discarded }
            handler(reference, viewModel)
            return .handled
        })
        #if os(macOS)
        .environment(\.textualCommandLinkAction, openWebLink)
        #endif
    }
}
