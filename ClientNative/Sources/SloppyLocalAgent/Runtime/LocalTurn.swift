import Foundation
import AgentRuntime
import PluginSDK
import Protocols
import SloppyRuntime

struct LocalTurn: Sendable {
    let profile: LocalProfile
    let notes: [LocalNote]
    let history: AgentSessionDetail
    let prompt: String
    var channel: String { "agent:\(profile.agentID):session:\(history.summary.id)" }

    /// Build a fresh, scoped working set every turn. Only explicit saves in the library are durable.
    /// This also drops stale instructions and recalled items after another device edits the profile.
    func system(provider: any ModelProvider, modelID: String, tools: LocalToolRouter? = nil) async -> RuntimeSystem {
        let view = InMemoryMemoryStore()
        let words = Set(prompt.lowercased().split { !$0.isLetter && !$0.isNumber })
        let useMemory = tools?.environment.capabilities.contains(.memory) ?? true
        for note in notes where useMemory && note.agentID == profile.id {
            let tokens = Set(note.text.lowercased().split { !$0.isLetter && !$0.isNumber })
            let relevance = Double(words.intersection(tokens).count) / Double(max(1, words.count))
            _ = await view.save(entry: MemoryWriteRequest(
                note: note.text, kind: note.kind == .preference ? .preference : .fact,
                memoryClass: note.kind == .procedure ? .procedural : .semantic,
                scope: .agent(profile.agentID), importance: 0.5 + 0.5 * relevance, updatedAt: note.updatedAt
            ))
        }

        let runtime = SloppyRuntimeBootstrap.makeSystem(
            modelProvider: provider, memoryStore: view,
            configuration: SloppyRuntimeConfiguration(defaultModel: modelID, preResponseMemoryLimit: 0)
        )
        let context = await runtime.persistentMemoryContext(channelId: channel)
        let instructions = [
            "Your name is \(profile.name). Only confirmed memory edits are permanent.",
            tools?.instructions ?? "",
            profile.instructions,
            profile.preferences.isEmpty ? "" : "User preferences:\n" + profile.preferences,
            profile.reminder, context
        ].filter { !$0.isEmpty }.joined(separator: "\n\n")
        await runtime.setChannelBootstrap(channelId: channel, content: instructions)
        let transcript = AgentSessionTranscriptBuilder.buildRecoveryTranscript(current: history)
        if AgentSessionTranscriptBuilder.hasRecoverableEntries(transcript) {
            await runtime.setChannelRecoveryTranscript(channelId: channel, transcript: transcript)
        }
        return runtime
    }

    func run(
        provider: any ModelProvider, modelID: String, tools: LocalToolRouter? = nil,
        onText: @escaping @Sendable (String) async -> Void
    ) async throws -> String {
        let runtime = await system(provider: provider, modelID: modelID, tools: tools)
        let invoker: (@Sendable (ToolInvocationRequest) async -> ToolInvocationResult)?
        if let tools {
            invoker = { request in await tools.invoke(request) }
        } else {
            invoker = nil
        }
        let response = Response()
        try Task.checkCancellation()
        _ = await runtime.postMessage(
            channelId: channel,
            request: ChannelMessageRequest(userId: "user", content: prompt, model: modelID),
            onResponseChunk: { text in
                guard !Task.isCancelled else { return false }
                await response.update(text)
                await onText(text)
                return !Task.isCancelled
            },
            toolInvoker: invoker,
            forceInlineResponse: true,
            nativeLoopOutcomeHandler: { await response.finish($0) }
        )
        try Task.checkCancellation()
        return try await response.value()
    }

    private actor Response {
        var text = ""
        var result: NativeAgentLoopOutcome?

        func update(_ text: String) { self.text = text }
        func finish(_ result: NativeAgentLoopOutcome) { self.result = result }

        func value() throws -> String {
            guard let result, result.finishedNaturally, result.turnExitReason != .fallbackNoModel else {
                throw LocalFailure.interrupted
            }
            let value = (text.isEmpty ? result.lastAssistantText : text).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { throw LocalFailure.interrupted }
            return value
        }
    }
}

extension LocalLibrary {
    /// A nil prompt explicitly retries the last unanswered turn. An interrupted request stays
    /// visible after relaunch without silently making another billable model request.
    public func send(
        _ prompt: String?, in chat: LocalConversation, modelID: String,
        connection: LocalPlanConnection, environment: LocalToolEnvironment = .init(),
        onText: @escaping @Sendable (String) async -> Void
    ) async throws {
        try await perform(prompt, in: chat) { turn in
            let router = LocalToolRouter(
                library: self, profile: turn.profile, catalog: try await self.catalog(), environment: environment
            ) { agentID, task in
                // Delegation is a single, isolated text turn. No recursive tool authority.
                let child = try await self.newConversation(for: agentID)
                try await self.perform(task, in: child) { question in
                    let provider = try await connection.provider(for: modelID)
                    return try await question.run(provider: provider, modelID: modelID) { _ in }
                }
                guard let answer = try await self.messages(in: child).last, !answer.isUser else {
                    throw LocalFailure.interrupted
                }
                return answer.text
            }
            let provider = try await connection.provider(for: modelID, tools: router.definitions())
            return try await turn.run(provider: provider, modelID: modelID, tools: router, onText: onText)
        }
    }

    func perform(
        _ prompt: String?, in chat: LocalConversation,
        respond: @Sendable (LocalTurn) async throws -> String
    ) async throws {
        guard activeTurns[chat.id] == nil else { throw LocalFailure.busy }
        activeTurns[chat.id] = UUID()
        defer { activeTurns[chat.id] = nil }
        let profile = try profile(chat.agentID)
        var history = try sessions.loadSession(agentID: profile.agentID, sessionID: chat.id)
        let content: String
        if let prompt {
            content = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !content.isEmpty, content.utf8.count <= 256_000 else { throw LocalFailure.invalidInput }
            try Task.checkCancellation()
            try append(content, role: .user, to: chat)
        } else {
            guard let index = history.events.lastIndex(where: { $0.message != nil }),
                  let last = LocalMessage(history.events[index]), last.isUser else {
                throw LocalFailure.missingChat
            }
            content = last.text
            history.events.remove(at: index)
        }
        let notes = try catalog().notes.filter { $0.agentID == chat.agentID }
        let turn = LocalTurn(profile: profile, notes: notes, history: history, prompt: content)
        let answer = try await respond(turn)
        try Task.checkCancellation()
        guard !answer.isEmpty else { throw LocalFailure.interrupted }
        try append(answer, role: .assistant, to: chat)
    }
}
