import Foundation
import Testing
import AnyLanguageModel
@testable import PluginSDK

@Test
func oauthRequestUsesSessionInstructionsAndFallsBackToModelDefaults() throws {
    let model = OpenAIOAuthModel(bearerToken: "test", model: "test", instructions: "Default assistant")
    let session = LanguageModelSession(model: model, instructions: "Extract memory. Return only JSON matching the supplied schema.")
    let data = try model.buildRequestBodyForTesting(transcript: session.transcript, options: GenerationOptions())
    let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(body["instructions"] as? String == "Extract memory. Return only JSON matching the supplied schema.")

    let fallback = try model.buildRequestBodyForTesting(transcript: Transcript(entries: []), options: GenerationOptions())
    let fallbackBody = try #require(JSONSerialization.jsonObject(with: fallback) as? [String: Any])
    #expect(fallbackBody["instructions"] as? String == "Default assistant")
}

@Test
func transcriptToResponsesInputConvertsPromptEntries() {
    let model = OpenAIOAuthModel(bearerToken: "test", model: "gpt-5")
    let transcript = Transcript(entries: [
        .prompt(Transcript.Prompt(segments: [.text(.init(content: "Hello"))]))
    ])

    let items = model.transcriptToResponsesInput(transcript)

    #expect(items.count == 1)
    let item = items[0]
    #expect(item["type"] as? String == "message")
    #expect(item["role"] as? String == "user")
    let content = item["content"] as? [[String: String]]
    #expect(content?.first?["type"] == "input_text")
    #expect(content?.first?["text"] == "Hello")
}

@Test
func requestBodyIncludesPromptCacheKeyWithoutUnsupportedRetention() throws {
    let model = OpenAIOAuthModel(bearerToken: "test", model: "gpt-5")
    let transcript = Transcript(entries: [
        .prompt(Transcript.Prompt(segments: [.text(.init(content: "Hello"))]))
    ])

    let data = try model.buildRequestBodyForTesting(
        transcript: transcript,
        options: GenerationOptions(maximumResponseTokens: 1024)
    )
    let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])

    #expect(body["prompt_cache_key"] as? String == "sloppy-openai-oauth-gpt-5")
    #expect(body["prompt_cache_retention"] == nil)
}

@Test
func transcriptToResponsesInputConvertsResponseEntries() {
    let model = OpenAIOAuthModel(bearerToken: "test", model: "gpt-5")
    let transcript = Transcript(entries: [
        .response(Transcript.Response(assetIDs: [], segments: [.text(.init(content: "Hi there!"))]))
    ])

    let items = model.transcriptToResponsesInput(transcript)

    #expect(items.count == 1)
    let item = items[0]
    #expect(item["type"] as? String == "message")
    #expect(item["role"] as? String == "assistant")
    let content = item["content"] as? [[String: String]]
    #expect(content?.first?["type"] == "output_text")
    #expect(content?.first?["text"] == "Hi there!")
}

@Test
func transcriptToResponsesInputConvertsToolCallEntriesWhenOutputIsPresent() {
    let model = OpenAIOAuthModel(bearerToken: "test", model: "gpt-5")
    let toolCall = Transcript.ToolCall(
        id: "call_123",
        toolName: "project.list",
        arguments: GeneratedContent("{}")
    )
    let output = Transcript.ToolOutput(
        id: "call_123",
        toolName: "project.list",
        segments: [.text(.init(content: "{\"projects\":[]}"))]
    )
    let transcript = Transcript(entries: [
        .toolCalls(Transcript.ToolCalls([toolCall])),
        .toolOutput(output)
    ])

    let items = model.transcriptToResponsesInput(transcript)

    #expect(items.count == 2)
    let item = items[0]
    #expect(item["type"] as? String == "function_call")
    #expect(item["call_id"] as? String == "call_123")
    #expect(item["name"] as? String == "project_list")
}

@Test
func transcriptToResponsesInputConvertsToolOutputEntriesWhenCallIsPresent() {
    let model = OpenAIOAuthModel(bearerToken: "test", model: "gpt-5")
    let toolCall = Transcript.ToolCall(
        id: "call_123",
        toolName: "project.list",
        arguments: GeneratedContent("{}")
    )
    let output = Transcript.ToolOutput(
        id: "call_123",
        toolName: "project.list",
        segments: [.text(.init(content: "{\"projects\":[]}"))]
    )
    let transcript = Transcript(entries: [
        .toolCalls(Transcript.ToolCalls([toolCall])),
        .toolOutput(output)
    ])

    let items = model.transcriptToResponsesInput(transcript)

    #expect(items.count == 2)
    let item = items[1]
    #expect(item["type"] as? String == "function_call_output")
    #expect(item["call_id"] as? String == "call_123")
    #expect(item["output"] as? String == "{\"projects\":[]}")
}

@Test
func transcriptToResponsesInputSkipsInstructions() {
    let model = OpenAIOAuthModel(bearerToken: "test", model: "gpt-5")
    let transcript = Transcript(entries: [
        .instructions(Transcript.Instructions(
            segments: [.text(.init(content: "System instructions"))],
            toolDefinitions: []
        )),
        .prompt(Transcript.Prompt(segments: [.text(.init(content: "User message"))]))
    ])

    let items = model.transcriptToResponsesInput(transcript)

    #expect(items.count == 1)
    #expect(items[0]["role"] as? String == "user")
}

@Test
func transcriptToResponsesInputPreservesMultiTurnOrder() {
    let model = OpenAIOAuthModel(bearerToken: "test", model: "gpt-5")
    let transcript = Transcript(entries: [
        .instructions(Transcript.Instructions(
            segments: [.text(.init(content: "You are Sloppy"))],
            toolDefinitions: []
        )),
        .prompt(Transcript.Prompt(segments: [.text(.init(content: "Bootstrap prompt"))])),
        .response(Transcript.Response(assetIDs: [], segments: [.text(.init(content: "Bootstrap response"))])),
        .prompt(Transcript.Prompt(segments: [.text(.init(content: "Привет, поможешь?"))])),
        .response(Transcript.Response(assetIDs: [], segments: [.text(.init(content: "Конечно!"))])),
        .prompt(Transcript.Prompt(segments: [.text(.init(content: "Давай создадим проект"))]))
    ])

    let items = model.transcriptToResponsesInput(transcript)

    #expect(items.count == 5)
    #expect(items[0]["role"] as? String == "user")
    #expect(items[1]["role"] as? String == "assistant")
    #expect(items[2]["role"] as? String == "user")
    #expect(items[3]["role"] as? String == "assistant")
    #expect(items[4]["role"] as? String == "user")
}

@Test
func transcriptToResponsesInputSanitizesToolNamesWhenOutputIsPresent() {
    let model = OpenAIOAuthModel(bearerToken: "test", model: "gpt-5")
    let toolCall = Transcript.ToolCall(
        id: "call_456",
        toolName: "channel.history",
        arguments: GeneratedContent("{}")
    )
    let output = Transcript.ToolOutput(
        id: "call_456",
        toolName: "channel.history",
        segments: [.text(.init(content: "{}"))]
    )
    let transcript = Transcript(entries: [
        .toolCalls(Transcript.ToolCalls([toolCall])),
        .toolOutput(output)
    ])

    let items = model.transcriptToResponsesInput(transcript)

    #expect(items[0]["name"] as? String == "channel_history")
}

@Test
func transcriptToResponsesInputSanitizesAllProviderUnsafeToolNameCharacters() {
    let model = OpenAIOAuthModel(bearerToken: "test", model: "gpt-5")
    let toolCall = Transcript.ToolCall(
        id: "call_789",
        toolName: "mcp.fs/read-file",
        arguments: GeneratedContent("{}")
    )
    let output = Transcript.ToolOutput(
        id: "call_789",
        toolName: "mcp.fs/read-file",
        segments: [.text(.init(content: "{}"))]
    )
    let transcript = Transcript(entries: [
        .toolCalls(Transcript.ToolCalls([toolCall])),
        .toolOutput(output)
    ])

    let items = model.transcriptToResponsesInput(transcript)

    #expect(items[0]["name"] as? String == "mcp_fs_read-file")
}

@Test
func transcriptToResponsesInputDropsOrphanToolCalls() {
    let model = OpenAIOAuthModel(bearerToken: "test", model: "gpt-5")
    let toolCall = Transcript.ToolCall(
        id: "session-event-EF46A3D0-FBB2-457A-8166-C48919086BE9",
        toolName: "agents.delegate_task",
        arguments: GeneratedContent("{}")
    )
    let transcript = Transcript(entries: [
        .prompt(Transcript.Prompt(segments: [.text(.init(content: "Start"))])),
        .toolCalls(Transcript.ToolCalls([toolCall])),
        .prompt(Transcript.Prompt(segments: [.text(.init(content: "Continue"))]))
    ])

    let items = model.transcriptToResponsesInput(transcript)

    #expect(items.count == 2)
    #expect(items.allSatisfy { $0["type"] as? String != "function_call" })
}

@Test
func transcriptToResponsesInputDropsOrphanToolOutputs() {
    let model = OpenAIOAuthModel(bearerToken: "test", model: "gpt-5")
    let output = Transcript.ToolOutput(
        id: "missing_call",
        toolName: "project.list",
        segments: [.text(.init(content: "{}"))]
    )
    let transcript = Transcript(entries: [
        .prompt(Transcript.Prompt(segments: [.text(.init(content: "Start"))])),
        .toolOutput(output)
    ])

    let items = model.transcriptToResponsesInput(transcript)

    #expect(items.count == 1)
    #expect(items.allSatisfy { $0["type"] as? String != "function_call_output" })
}

@Test
func transcriptToResponsesInputSkipsEmptyAssistantResponses() {
    let model = OpenAIOAuthModel(bearerToken: "test", model: "gpt-5")
    let transcript = Transcript(entries: [
        .response(Transcript.Response(assetIDs: [], segments: []))
    ])

    let items = model.transcriptToResponsesInput(transcript)

    #expect(items.count == 0)
}

@Test
func scopedOAuthModelSendsStableAffinityHeadersAndSessionCacheKey() throws {
    func model(scope: String?) -> OpenAIOAuthModel {
        OpenAIOAuthModel(bearerTokenProvider: { "t" }, model: "gpt-6.1-sol", promptCacheScope: scope)
    }
    let first = model(scope: "agent:a:session:one")
    let again = model(scope: "agent:a:session:one")
    let other = model(scope: "agent:a:session:two")

    let headers = first.affinityHeadersForTesting
    let id = try #require(headers["session_id"])
    #expect(headers["conversation_id"] == id)
    #expect(id == again.affinityHeadersForTesting["session_id"], "must be stable across model instances")
    #expect(id != other.affinityHeadersForTesting["session_id"], "different sessions get different ids")
    #expect(UUID(uuidString: id) != nil, "must be UUID-shaped")

    #expect(first.promptCacheKeyForTesting() == again.promptCacheKeyForTesting())
    #expect(first.promptCacheKeyForTesting() != other.promptCacheKeyForTesting())
    #expect(first.promptCacheKeyForTesting().count <= 64)
}

@Test
func unscopedOAuthModelKeepsModelLevelCacheKeyAndSendsNoAffinityHeaders() {
    let model = OpenAIOAuthModel(bearerTokenProvider: { "t" }, model: "gpt-6.1-sol")

    #expect(model.affinityHeadersForTesting.isEmpty)
    #expect(model.promptCacheKeyForTesting() == "sloppy-openai-oauth-gpt-6-1-sol")
}

@Test
func chatGPTPlanUsesPublicStreamingResponsesAndToolNamespace() async throws {
    let baseURL = try #require(URL(string: "https://api.openai.com/v1"))
    let model = OpenAIOAuthModel(
        baseURL: baseURL, bearerTokenProvider: { "plan-token" }, model: "fixture",
        promptCacheScope: "session", useChatGPTPlan: true
    )
    let bodyData = try model.buildRequestBodyForTesting(
        transcript: Transcript(entries: []),
        options: GenerationOptions(temperature: 0.4, maximumResponseTokens: 100),
        tools: [["type": "function", "name": "lookup"]]
    )
    let request = try await model.buildHTTPRequestForTesting(body: bodyData)
    #expect(request.url?.absoluteString == "https://api.openai.com/v1/responses")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer plan-token")
    #expect(request.value(forHTTPHeaderField: "ChatGPT-Account-Id") == nil)
    #expect(request.value(forHTTPHeaderField: "conversation_id") == nil)

    let body = try #require(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
    #expect(body["stream"] as? Bool == true)
    #expect(body["store"] as? Bool == false)
    #expect(body["temperature"] == nil)
    #expect(body["max_output_tokens"] == nil)
    let namespace = (body["tools"] as? [[String: Any]])?.first
    #expect(namespace?["type"] as? String == "namespace")
    #expect((namespace?["tools"] as? [[String: Any]])?.first?["name"] as? String == "lookup")
}
