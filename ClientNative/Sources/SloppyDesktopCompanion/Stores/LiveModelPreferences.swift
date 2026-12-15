import Foundation
import CryptoKit
import Observation
import SloppyClientCore

/// Per-turn overrides. No changes to the agent config or chat preferences.
struct LiveModelRoute: Equatable, Sendable {
    let model: String?
    let effort: String?
    static let agent = Self(model: nil, effort: nil)

    func submit(using client: SloppyAPIClient, agentID: String, sessionID: String, content: String,
                attachments: [ChatAttachmentUpload], clientMessageID: String? = nil) async throws {
        _ = try await client.postSessionMessageWithReceipt(
            agentId: agentID, sessionId: sessionID, content: content, attachments: attachments,
            selectedModel: model, reasoningEffort: effort, clientMessageId: clientMessageID
        )
    }
}

@MainActor
@Observable
final class LiveModelPreferences {
    static let terraID = "openai-oauth:gpt-6.1-terra"
    private struct Choice: Codable, Equatable {
        var id: String
        var reasoning: ChatReasoningEffort
    }

    private let defaults: UserDefaults
    private var key: String?
    private var saved: Choice?
    private(set) var options: [ChatModelOption] = []
    private(set) var selectedID = ""
    var reasoning: ChatReasoningEffort = .default
    private(set) var loading = false
    private(set) var loadError: String?
    private(set) var missingSelection = false
    private(set) var loaded = false

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    var selected: ChatModelOption? { options.first { $0.id == selectedID } }
    var followsAgent: Bool { selectedID == ChatModelSelection.automaticJEVId }
    var supportsEffort: Bool { selected?.supportsReasoningEffort == true }
    var canSave: Bool { loaded && !loading && (followsAgent || selected != nil) }
    private var choice: Choice { Choice(id: selectedID, reasoning: supportsEffort ? reasoning : .default) }
    var ready: Bool { canSave && saved == choice }
    var title: String { followsAgent ? "Agent settings" : selected?.title ?? "Choose a model" }

    func route(forLive live: Bool) -> LiveModelRoute? {
        guard live else { return .agent }
        guard ready else { return nil }
        return followsAgent ? .agent : LiveModelRoute(model: selectedID, effort: choice.reasoning.payloadValue)
    }

    func reset(scope: String? = nil) {
        key = scope.map {
            let hash = SHA256.hash(data: Data($0.utf8)).map { String(format: "%02x", $0) }.joined()
            return "companion.live-model.v1." + hash
        }
        options = []
        saved = nil
        selectedID = ""
        reasoning = .default
        missingSelection = false
        loading = false
        loaded = false
        loadError = nil
    }

    func beginLoading() {
        loading = true
        loaded = false
        loadError = nil
    }

    func failed(_ error: Error) {
        loading = false
        loaded = false
        loadError = error.localizedDescription
    }

    func apply(_ models: [ChatModelOption]) {
        var ids = Set<String>()
        options = models.filter {
            ChatModelSelection.requestOverride(for: $0.id) != nil && ids.insert($0.id).inserted
        }
        loading = false
        loaded = true
        loadError = nil
        saved = key.flatMap { defaults.data(forKey: $0) }.flatMap { try? JSONDecoder().decode(Choice.self, from: $0) }
        missingSelection = false
        if let saved {
            if saved.id == ChatModelSelection.automaticJEVId || ids.contains(saved.id) {
                select(saved.id)
                reasoning = supportsEffort ? saved.reasoning : .default
                return
            }
            missingSelection = true
        }
        // Never pick a different provider just because it is first in the catalog.
        select(saved == nil && ids.contains(Self.terraID) ? Self.terraID : "")
    }

    func select(_ id: String) {
        selectedID = id
        reasoning = id == Self.terraID && supportsEffort ? .low : .default
    }

    @discardableResult
    func save() -> Bool {
        guard canSave, let key, let data = try? JSONEncoder().encode(choice) else { return false }
        defaults.set(data, forKey: key)
        saved = choice
        missingSelection = false
        return true
    }

    static func provider(_ id: String) -> String {
        guard let separator = id.firstIndex(of: ":") else { return "Other" }
        let prefix = String(id[..<separator])
        switch prefix {
        case "openai-oauth": return "OpenAI · ChatGPT"
        case "openai-api", "openai": return "OpenAI · API"
        case "claude-code": return "Claude Code"
        case "anthropic": return "Anthropic"
        case "gemini", "google": return "Google Gemini"
        default: return prefix
        }
    }
}
