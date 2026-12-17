import Foundation
import AppKit
import ApplicationServices

enum LiveArrowCommand: String {
    case up, down, left, right

    var symbol: String {
        switch self {
        case .up: "↑"
        case .down: "↓"
        case .left: "←"
        case .right: "→"
        }
    }

    /// The entire utterance must be an explicit sequence of arrow commands.
    /// Commas and periods are optional because speech engines insert them.
    static func parse(_ transcript: String, locale: String) -> [Self]? {
        let words = transcript.lowercased().split { $0.isWhitespace || $0 == "," || $0 == "." }
        guard (1...8).contains(words.count) else { return nil }
        let keys: [Substring: Self]
        switch Locale(identifier: locale).language.languageCode?.identifier {
        case "ru": keys = ["вверх": .up, "вниз": .down, "влево": .left, "вправо": .right]
        case "en": keys = ["up": .up, "down": .down, "left": .left, "right": .right]
        default: return nil
        }
        let arrows = words.compactMap { keys[$0] }
        return arrows.count == words.count ? arrows : nil
    }
}

@MainActor
struct LiveWindowKeyboard {
    var canPost: () -> Bool = { AXIsProcessTrusted() && CGPreflightPostEventAccess() }
    var frontWindowID: @MainActor (pid_t) -> CGWindowID? = currentFrontWindowID(for:)
    var post: (CGEvent, pid_t) -> Void = { $0.postToPid($1) }

    func press(_ arrows: [LiveArrowCommand], in window: LiveWindow) throws {
        guard canPost() else { throw Failure.permission }
        let input = DesktopComputerInput(post: { post($0, window.pid) })
        for arrow in arrows {
            guard frontWindowID(window.pid) == window.id else { throw Failure.focus }
            try input.key(.init(key: arrow.rawValue))
        }
    }

    private static func currentFrontWindowID(for pid: pid_t) -> CGWindowID? {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        let window = windows.first { info in
            (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid
                && (info[kCGWindowLayer as String] as? NSNumber)?.intValue == 0
        }
        return (window?[kCGWindowNumber as String] as? NSNumber)?.uint32Value
    }

    private enum Failure: LocalizedError {
        case permission, focus

        var errorDescription: String? {
            switch self {
            case .permission: "Allow Accessibility access for Sloppy Desktop Companion to send arrow keys."
            case .focus: "Bring the selected window to the front, then repeat the command."
            }
        }
    }
}
