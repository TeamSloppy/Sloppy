import Foundation
import Observation
import Synchronization
import WatchConnectivity

@Observable
@MainActor
final class WatchChatConnection: NSObject, WCSessionDelegate {
    enum Availability: Equatable {
        case connecting
        case offline
        case reachable
    }

    private(set) var availability: Availability = .connecting
    var isReachable: Bool { availability == .reachable }
    @ObservationIgnored private var activationTimeout: Task<Void, Never>?

    override init() {
        super.init()
        reconnect()
    }

    func reconnect() {
        guard WCSession.isSupported() else {
            availability = .offline
            return
        }
        let session = WCSession.default
        session.delegate = self
        if session.activationState == .activated {
            readReachability()
            return
        }
        availability = .connecting
        session.activate()
        activationTimeout?.cancel()
        activationTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            self?.readReachability()
        }
    }

    func request(_ request: WatchChatRequest) async throws -> WatchChatReply {
        let session = WCSession.default
        guard session.activationState == .activated, session.isReachable else {
            throw WatchChatError("Open Sloppy on your paired iPhone and try again.")
        }
        let data = try JSONEncoder().encode(request)
        let replyData: Data = try await withCheckedThrowingContinuation { continuation in
            let pending = PendingReply(continuation)
            let replyHandler: @Sendable (Data) -> Void = { reply in
                pending.finish(.success(reply))
            }
            let errorHandler: @Sendable (Error) -> Void = { error in
                pending.finish(.failure(error))
            }
            session.sendMessageData(data, replyHandler: replyHandler, errorHandler: errorHandler)
            Task {
                try await Task.sleep(for: .seconds(12))
                pending.finish(.failure(WatchChatError("iPhone didn’t respond.")))
            }
        }
        try Task.checkCancellation()
        let reply = try JSONDecoder().decode(WatchChatReply.self, from: replyData)
        if case .failure(let message) = reply { throw WatchChatError(message) }
        return reply
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {
        updateReachability()
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        updateReachability()
    }

    private nonisolated func updateReachability() {
        Task { @MainActor in
            readReachability()
        }
    }

    private func readReachability() {
        activationTimeout?.cancel()
        activationTimeout = nil
        let session = WCSession.default
        availability = session.activationState == .activated && session.isReachable ? .reachable : .offline
    }

    private final class PendingReply: Sendable {
        private let storage: Mutex<CheckedContinuation<Data, Error>?>

        init(_ continuation: CheckedContinuation<Data, Error>) {
            storage = Mutex(continuation)
        }

        func finish(_ result: Result<Data, Error>) {
            let continuation = storage.withLock { stored in
                let continuation = stored
                stored = nil
                return continuation
            }
            continuation?.resume(with: result)
        }
    }
}

struct WatchChatError: LocalizedError {
    let errorDescription: String?

    init(_ message: String = "Unexpected response from Sloppy on your iPhone.") {
        errorDescription = message
    }
}
