import Foundation
import Observation

extension WatchChat {
    var preferenceKey: String { "\(scope).\(agentID).\(id)" }
    var draftKey: String { "watch.chat.draft.\(preferenceKey)" }
}

@Observable
@MainActor
final class WatchChatPreferences {
    var voiceMode: Bool {
        didSet { defaults.set(voiceMode, forKey: "watch.chat.voice") }
    }

    private var pinnedByKey: [String: WatchChat]
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        pinnedByKey = defaults.data(forKey: "watch.chat.pins").flatMap {
            try? JSONDecoder().decode([String: WatchChat].self, from: $0)
        } ?? [:]
        voiceMode = defaults.bool(forKey: "watch.chat.voice")
    }

    func isPinned(_ chat: WatchChat) -> Bool {
        pinnedByKey[chat.preferenceKey] != nil
    }

    func pinnedChats(in catalog: WatchChatCatalog) -> [WatchChat] {
        let recentByKey = Dictionary(catalog.chats.map { ($0.preferenceKey, $0) }, uniquingKeysWith: { first, _ in first })
        return pinnedByKey.values
            .filter { $0.scope == catalog.scope }
            .map { recentByKey[$0.preferenceKey] ?? $0 }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    func togglePin(_ chat: WatchChat) {
        pinnedByKey[chat.preferenceKey] = isPinned(chat) ? nil : chat
        if let data = try? JSONEncoder().encode(pinnedByKey) {
            defaults.set(data, forKey: "watch.chat.pins")
        }
    }
}
