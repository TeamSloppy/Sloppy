#if os(iOS)
import CryptoKit
import Foundation
import SloppyClientCore
import WatchConnectivity

@MainActor
final class WatchChatRelay: NSObject, WCSessionDelegate {
    private weak var root: RootShellViewModel?

    init(root: RootShellViewModel) {
        self.root = root
        super.init()
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {}

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated func session(_ session: WCSession, didReceiveMessageData data: Data,
                             replyHandler: @escaping (Data) -> Void) {
        let reply = ReplyHandler(send: replyHandler)
        Task { @MainActor in
            let response: WatchChatReply
            do {
                response = try await handle(JSONDecoder().decode(WatchChatRequest.self, from: data))
            } catch let error as APIError where error.statusCode == 401 || error.statusCode == 403 {
                response = .failure("Sign in to Sloppy on your iPhone, then try again.")
            } catch {
                response = .failure(error.localizedDescription)
            }
            reply.send((try? JSONEncoder().encode(response)) ?? Data())
        }
    }

    // Watch Connectivity permits sending the reply asynchronously from another queue.
    private struct ReplyHandler: @unchecked Sendable {
        let send: (Data) -> Void
    }

    private func handle(_ request: WatchChatRequest) async throws -> WatchChatReply {
        guard let root else { return .failure("Open Sloppy on your iPhone and connect to a server.") }
        for _ in 0..<5 where root.appState == .splash {
            try await Task.sleep(for: .milliseconds(400))
        }
        guard case .chat = root.appState else {
            return .failure("Open Sloppy on your iPhone and connect to a server.")
        }
        let endpoint = root.settings.activeInstanceEndpoint
        let scope = Data(SHA256.hash(data: Data(endpoint.cacheNamespace.utf8))).base64EncodedString()
        let api = SloppyAPIClient(endpoint: endpoint)

        switch request {
        case .catalog:
            let agents = try await api.fetchAgents()
            let archived = root.settings.archivedSessionIds
            let chats = try await withThrowingTaskGroup(of: [ChatSessionSummary].self) { group in
                for agent in agents {
                    group.addTask { try await api.fetchAgentSessions(agentId: agent.id, limit: 25) }
                }
                var chats: [ChatSessionSummary] = []
                for try await sessions in group { chats.append(contentsOf: sessions) }
                return chats
            }
            let visible = chats.filter { !$0.isWorker && $0.kind != "heartbeat" && !archived.contains($0.storageID) }
                .sorted { $0.updatedAt > $1.updatedAt }
            return .catalog(.init(
                scope: scope,
                agents: agents.prefix(50).map { .init(id: $0.id, name: Self.preview($0.displayName, limit: 240)) },
                chats: visible.prefix(40).map { Self.watchChat($0, scope: scope) }
            ))

        case .history(let chat, let before):
            guard chat.scope == scope else { return Self.changedServer }
            let detail = try await api.fetchAgentSession(agentId: chat.agentID, sessionId: chat.id,
                                                         eventLimit: 16, before: before)
            let latestStatusEvent = (detail.stateEvents ?? detail.events).last { $0.runStatus != nil }
            let stage = latestStatusEvent?.runStatus?.stage
            let status: WatchChatHistory.Status = if detail.pendingInputRequest != nil || stage == .paused {
                .needsAttention
            } else if stage?.isWorking == true {
                .working
            } else if stage == .interrupted {
                .interrupted
            } else {
                .idle
            }
            let messages = detail.messages.suffix(16).compactMap { message -> WatchChatMessage? in
                guard message.role == .user || message.role == .assistant, !message.textContent.isEmpty else { return nil }
                return .init(id: message.id, role: message.role == .user ? .user : .assistant,
                             text: Self.preview(message.textContent, limit: 2_400), createdAt: message.createdAt)
            }
            return .history(.init(messages: messages, nextBefore: detail.historyPage?.nextBefore,
                                  status: status, statusUpdatedAt: latestStatusEvent?.runStatus?.createdAt ?? latestStatusEvent?.createdAt))

        case .create(let requestedScope, let agentID):
            guard requestedScope == scope else { return Self.changedServer }
            let session = try await api.createAgentSession(agentId: agentID, separateChat: true)
            return .created(Self.watchChat(session, scope: scope))

        case .send(let chat, let text, let messageID):
            guard chat.scope == scope else { return Self.changedServer }
            _ = try await api.postSessionMessageWithReceipt(
                agentId: chat.agentID, sessionId: chat.id, content: text, clientMessageId: messageID
            )
            return .sent
        }
    }

    private static let changedServer = WatchChatReply.failure("The server changed on your iPhone. Return to Chats and refresh.")

    private static func watchChat(_ session: ChatSessionSummary, scope: String) -> WatchChat {
        .init(scope: scope, agentID: session.agentId, id: session.id,
              title: session.displayTitle.isEmpty ? "Chat" : preview(session.displayTitle, limit: 240),
              updatedAt: session.updatedAt)
    }

    private static func preview(_ text: String, limit: Int) -> String {
        guard text.utf8.count > limit else { return text }
        return String(decoding: text.utf8.prefix(limit), as: UTF8.self) + "…"
    }
}
#endif
