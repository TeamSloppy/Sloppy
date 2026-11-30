import SwiftUI

@main
struct SloppyClientWatchApp: App {
    @State private var connection = WatchChatConnection()
    @State private var preferences = WatchChatPreferences()

    var body: some Scene {
        WindowGroup {
            WatchChatList(connection: connection, preferences: preferences)
                .preferredColorScheme(.dark)
        }
    }
}
