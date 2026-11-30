import Foundation
import Observation
import WatchKit

@Observable
@MainActor
final class WatchChatSession {
    let chat: WatchChat
    @ObservationIgnored lazy var speaker = WatchReplySpeaker()
    var draft: String {
        didSet {
            if draft.isEmpty {
                defaults.removeObject(forKey: chat.draftKey)
                defaults.removeObject(forKey: attemptKey)
            } else {
                defaults.set(draft, forKey: chat.draftKey)
            }
        }
    }

    private(set) var messages: [WatchChatMessage] = []
    private(set) var status: WatchChatHistory.Status?
    private(set) var nextBefore: String?
    private(set) var isSending = false
    private(set) var isLoadingEarlier = false
    private(set) var historyError: String?
    private(set) var earlierError: String?
    private(set) var sendError: String?

    private let connection: WatchChatConnection
    private let preferences: WatchChatPreferences
    private let defaults: UserDefaults
    @ObservationIgnored private var earlierMessages: [WatchChatMessage] = []
    @ObservationIgnored private var latestPage: [WatchChatMessage] = []
    @ObservationIgnored private var isRefreshing = false
    @ObservationIgnored private var expectedReply: ExpectedReply?

    init(chat: WatchChat, connection: WatchChatConnection, preferences: WatchChatPreferences, defaults: UserDefaults = .standard) {
        self.chat = chat
        self.connection = connection
        self.preferences = preferences
        self.defaults = defaults
        draft = defaults.string(forKey: chat.draftKey) ?? ""
    }

    var hasDraft: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var canSend: Bool {
        connection.isReachable && !isSending && status != nil && status != .needsAttention
    }

    var latestReply: WatchChatMessage? {
        messages.last { $0.role == .assistant }
    }

    func monitor() async {
        while !Task.isCancelled {
            await refresh()
            let expectsReply = expectedReply.map { Date().timeIntervalSince($0.requestedAt) < 30 } ?? false
            let delay: Duration = status == .working || expectsReply ? .seconds(2) : .seconds(8)
            do { try await Task.sleep(for: delay) } catch { return }
        }
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        do {
            guard case .history(let history) = try await connection.request(.history(chat: chat, before: nil)) else {
                throw WatchChatError()
            }

            if status == nil { nextBefore = history.nextBefore }
            let latestIDs = Set(history.messages.map(\.id))
            let earlierIDs = Set(earlierMessages.map(\.id))
            earlierMessages.removeAll { latestIDs.contains($0.id) }
            earlierMessages.append(contentsOf: latestPage.filter {
                !latestIDs.contains($0.id) && !earlierIDs.contains($0.id)
            })
            latestPage = history.messages
            messages = earlierMessages + latestPage
            status = history.status
            historyError = nil
            readReply(from: history)
        } catch is CancellationError {
            return
        } catch {
            historyError = error.localizedDescription
        }
    }

    func loadEarlier() async {
        guard !isLoadingEarlier, let before = nextBefore else { return }
        isLoadingEarlier = true
        earlierError = nil
        defer { isLoadingEarlier = false }

        do {
            guard case .history(let history) = try await connection.request(.history(chat: chat, before: before)) else {
                throw WatchChatError()
            }
            let visibleIDs = Set(messages.map(\.id))
            earlierMessages.insert(contentsOf: history.messages.filter { !visibleIDs.contains($0.id) }, at: 0)
            messages = earlierMessages + latestPage
            nextBefore = history.nextBefore == before ? nil : history.nextBefore
        } catch is CancellationError {
            return
        } catch {
            earlierError = error.localizedDescription
        }
    }

    func send() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend, !text.isEmpty else { return }

        isSending = true
        sendError = nil
        speaker.stop()
        defer { isSending = false }

        let attempt: SendAttempt
        if let previous = storedAttempt, previous.text == text {
            attempt = previous
        } else {
            attempt = SendAttempt(text: text, id: UUID().uuidString)
        }
        if let data = try? JSONEncoder().encode(attempt) { defaults.set(data, forKey: attemptKey) }

        do {
            guard case .sent = try await connection.request(.send(chat: chat, text: text, messageID: attempt.id)) else {
                throw WatchChatError()
            }
            expectedReply = .init(messageID: attempt.id, requestedAt: .now)

            if storedAttempt?.id == attempt.id { defaults.removeObject(forKey: attemptKey) }
            if draft.trimmingCharacters(in: .whitespacesAndNewlines) == text,
               defaults.string(forKey: chat.draftKey)?.trimmingCharacters(in: .whitespacesAndNewlines) == text {
                draft = ""
            }
            WKInterfaceDevice.current().play(.success)
            await refresh()
        } catch {
            sendError = error.localizedDescription
        }
    }

    private func readReply(from history: WatchChatHistory) {
        guard let expectedReply,
              history.status != .working,
              let userIndex = messages.firstIndex(where: { $0.id == expectedReply.messageID }) else { return }

        let afterUser = messages.dropFirst(userIndex + 1)
        let replies = afterUser.prefix { $0.role == .assistant }
        if let reply = replies.last {
            self.expectedReply = nil
            if preferences.voiceMode { speaker.speak(reply.text) }
        } else if afterUser.first?.role == .user ||
                    history.statusUpdatedAt.map({ $0 >= messages[userIndex].createdAt }) == true {
            self.expectedReply = nil
        }
    }

    private struct ExpectedReply {
        let messageID: String
        let requestedAt: Date
    }

    private struct SendAttempt: Codable {
        let text: String
        let id: String
    }

    private var attemptKey: String { "watch.chat.send.\(chat.preferenceKey)" }

    private var storedAttempt: SendAttempt? {
        defaults.data(forKey: attemptKey).flatMap { try? JSONDecoder().decode(SendAttempt.self, from: $0) }
    }
}
