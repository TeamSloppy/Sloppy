---
layout: doc
title: Plugins
---

# Plugins

Sloppy is built around a plugin system that allows you to extend its capabilities without modifying the core runtime. Source plugins are installed as standalone packages and run on one of two runtimes:

- `swift` for SwiftPM dynamic-library plugins loaded through the Swift C ABI.
- `nodejs` for JavaScript/TypeScript plugins called over a JSON-lines stdio bridge.

Bundled Swift plugins and legacy HTTP channel plugins are still supported, but new source plugins should choose one of these two manifest runtimes.

## Plugin types

| Type | Protocol | Purpose |
| --- | --- | --- |
| Gateway | `GatewayPlugin` | Bridge an external messaging platform to Sloppy channels |
| Task Sync | `TaskSyncProvider` | Mirror project tasks to an external task system |
| Source Control | `SourceControlProvider` | Provide repository/worktree/diff operations |
| Tool | `ToolPlugin` | Expose custom tools (actions) to the agent runtime |
| Memory | `MemoryPlugin` | Add a custom memory backend for recall and save operations |
| Model Provider | `ModelProvider` | Integrate a new LLM backend |

All plugin protocols are defined in the `PluginSDK` library (`Sources/PluginSDK/PluginProtocols.swift`).

## Runtimes

| Runtime | Language | Loading mechanism | Best for |
| --- | --- | --- | --- |
| `swift` | Swift | Build or load a Swift dynamic library and call the C ABI entrypoint | Native integrations, high-throughput providers, shared `PluginSDK` types |
| `nodejs` | JavaScript/TypeScript | Run the configured Node.js entrypoint and exchange one JSON request/response over stdio | CLI adapters, web API wrappers, fast iteration |

The legacy manifest values `swift-dylib` and `node` are accepted as aliases during migration. When writing new manifests, use `swift` and `nodejs`.

---

## GatewayPlugin

A gateway plugin bridges an external messaging platform (Telegram, Discord, Slack, custom bots, etc.) to Sloppy channels. The core runtime calls the plugin to deliver outbound messages and the plugin calls back into Sloppy to deliver inbound messages.

### Protocol

```swift
public protocol GatewayPlugin: Sendable {
    var id: String { get }
    var channelIds: [String] { get }

    func start(inboundReceiver: any InboundMessageReceiver) async throws
    func stop() async
    func send(channelId: String, message: String) async throws
}
```

`channelIds` declares which Sloppy channel IDs this plugin handles. On startup, `start(inboundReceiver:)` is called with a receiver that the plugin uses to forward inbound messages. On shutdown, `stop()` is called to clean up connections.

### Streaming extension

Platforms that support editing messages in place (e.g. Telegram) can implement `StreamingGatewayPlugin` instead:

```swift
public protocol StreamingGatewayPlugin: GatewayPlugin {
    func beginStreaming(channelId: String, userId: String) async throws -> GatewayOutboundStreamHandle
    func updateStreaming(handle: GatewayOutboundStreamHandle, channelId: String, content: String) async throws
    func endStreaming(handle: GatewayOutboundStreamHandle, channelId: String, userId: String, finalContent: String?) async throws
}
```

Sloppy calls `beginStreaming` when a response starts, `updateStreaming` for each partial chunk, and `endStreaming` when the response is complete.

### Minimal example

```swift
import PluginSDK

public actor MyGatewayPlugin: GatewayPlugin {
    public nonisolated let id = "my-platform"
    public nonisolated let channelIds: [String]

    private var receiver: (any InboundMessageReceiver)?

    public init(channelIds: [String]) {
        self.channelIds = channelIds
    }

    public func start(inboundReceiver: any InboundMessageReceiver) async throws {
        self.receiver = inboundReceiver
        // Start polling or connect to the platform's API here.
        // When a user message arrives, forward it:
        //   await inboundReceiver.postMessage(channelId: "main", userId: "u1", content: "Hello")
    }

    public func stop() async {
        receiver = nil
        // Disconnect from the platform.
    }

    public func send(channelId: String, message: String) async throws {
        // Deliver `message` to the platform user associated with `channelId`.
    }
}
```

---

## ToolPlugin

A tool plugin exposes structured tools that agents can call during a session. Each tool has a name, a set of arguments, and returns a JSON result.

### Protocol

```swift
public protocol ToolPlugin: Sendable {
    var id: String { get }
    var supportedTools: [String] { get }

    func invoke(tool: String, arguments: [String: JSONValue]) async throws -> JSONValue
}
```

`supportedTools` lists every tool name this plugin handles. `invoke` is called by the runtime for each tool call the model produces. The result must be a `JSONValue` (defined in `Protocols`).

### Minimal example

```swift
import Protocols
import PluginSDK

public struct WeatherToolPlugin: ToolPlugin {
    public let id = "weather"
    public let supportedTools = ["get_weather"]

    public func invoke(tool: String, arguments: [String: JSONValue]) async throws -> JSONValue {
        guard tool == "get_weather",
              case .string(let city) = arguments["city"]
        else {
            return .object(["error": .string("unknown tool or missing arguments")])
        }
        // Call a real weather API here.
        return .object([
            "city": .string(city),
            "temperature": .number(22),
            "condition": .string("sunny")
        ])
    }
}
```

---

## MemoryPlugin

A memory plugin adds a custom persistence backend for agent memory. The runtime calls `recall` to search for relevant notes and `save` to persist new ones.

### Protocol

```swift
public protocol MemoryPlugin: Sendable {
    var id: String { get }

    func recall(query: String, limit: Int) async throws -> [MemoryRef]
    func save(note: String) async throws -> MemoryRef
}
```

`MemoryRef` is defined in `Protocols` and carries an `id`, a relevance `score`, and optional metadata (`kind`, `memoryClass`, `source`, `createdAt`).

### Minimal example

```swift
import Protocols
import PluginSDK

public actor InMemoryPlugin: MemoryPlugin {
    public let id = "in-memory"
    private var notes: [(id: String, text: String)] = []

    public func recall(query: String, limit: Int) async throws -> [MemoryRef] {
        notes.filter { $0.text.localizedCaseInsensitiveContains(query) }
            .prefix(limit)
            .map { MemoryRef(id: $0.id, score: 1.0) }
    }

    public func save(note: String) async throws -> MemoryRef {
        let id = UUID().uuidString
        notes.append((id: id, text: note))
        return MemoryRef(id: id, score: 1.0)
    }
}
```

---

## ModelProvider

A model provider integrates a new LLM backend. The runtime uses it to create `LanguageModel` instances (from the `AnyLanguageModel` package) and to build generation options.

### Protocol

```swift
public protocol ModelProvider: Sendable {
    var id: String { get }
    var supportedModels: [String] { get }
    var systemInstructions: String? { get }
    var tools: [any Tool] { get }

    func createLanguageModel(for modelName: String) async throws -> any LanguageModel
    func generationOptions(for modelName: String, maxTokens: Int, reasoningEffort: ReasoningEffort?) -> GenerationOptions
    func reasoningCapture(for modelName: String) -> ReasoningContentCapture?
}
```

`supportedModels` lists the model identifiers this provider handles (including the prefix, e.g. `"mycloud:fast-v1"`). `createLanguageModel(for:)` must return a conforming `LanguageModel` for the requested model. Default implementations of `systemInstructions`, `tools`, `generationOptions`, and `reasoningCapture` are provided by `PluginSDK` — only override them when needed.

### Minimal example

```swift
import AnyLanguageModel
import Foundation
import PluginSDK
import Protocols

public struct MyCloudModelProvider: ModelProvider {
    public let id = "mycloud"
    public let supportedModels: [String]
    private let apiKey: @Sendable () -> String

    public init(supportedModels: [String], apiKey: @escaping @Sendable () -> String) {
        self.supportedModels = supportedModels
        self.apiKey = apiKey
    }

    public func createLanguageModel(for modelName: String) async throws -> any LanguageModel {
        let resolved = modelName.hasPrefix("mycloud:") ? String(modelName.dropFirst(8)) : modelName
        return MyCloudLanguageModel(apiKey: apiKey(), model: resolved)
    }
}
```

`MyCloudLanguageModel` must conform to `LanguageModel` from the `AnyLanguageModel` package. See the existing `OpenAIModelProvider` and `AnthropicModelProvider` implementations in `Sources/PluginSDK/Providers/` for full working examples.

### Composite provider

If you register multiple providers, Sloppy combines them automatically using `CompositeModelProvider`, which routes each request to the sub-provider whose `supportedModels` list contains the requested model identifier.

---

## Writing an in-process Swift plugin

In-process plugins are Swift targets linked directly into the Sloppy binary. The built-in Telegram and Discord plugins follow this pattern.

### 1. Add a SwiftPM target

```swift
// Package.swift
.target(
    name: "ChannelPluginMyPlatform",
    dependencies: [
        "PluginSDK",
        "Protocols",
        .product(name: "Logging", package: "swift-log")
    ],
    path: "Sources/ChannelPluginMyPlatform"
)
```

Add the new target as a dependency of the `sloppy` executable target.

### 2. Implement the protocol

Create your plugin struct or actor in the new target, conforming to the appropriate protocol as shown in the examples above.

### 3. Instantiate and register

For `GatewayPlugin` implementations, bootstrap them inside `CoreService.bootstrapChannelPlugins()` by calling `startBuiltInPlugin(_:id:type:channelIds:)`. Tool, memory, and model provider plugins are registered with `AgentRuntime` through the `RuntimeSystem` facade — consult the corresponding registration points in `Sources/AgentRuntime/RuntimeSystem.swift`.

---

## Source plugins

Source plugins are distributed as standalone packages. Sloppy clones the package into the workspace, reads `plugin.json`, and chooses a runtime adapter from the manifest:

- `"runtime": "swift"` builds or loads a Swift dynamic library and calls the C ABI entrypoint for the plugin type.
- `"runtime": "nodejs"` runs the configured Node.js entrypoint over a JSON-lines stdio bridge.

If `runtime` is omitted, Sloppy defaults to `"swift"`. Existing manifests that use `"swift-dylib"` or `"node"` still load, but those values are compatibility aliases, not the preferred spelling.

Supported source plugin protocols are:

```text
gateway
task_sync
code_review
source_control
tool
memory
model_provider
```

### Swift runtime layout

Swift source plugins are standalone SwiftPM packages. Sloppy builds a dynamic library for the current OS and architecture, caches the binary, and loads it with `dlopen`.

### Directory structure

```
MyPlatformPlugin/
  Package.swift
  plugin.json
  Sources/
    MyPlatformPlugin/
      MyPlatformPlugin.swift
```

### plugin.json manifest

```json
{
  "name": "my-platform",
  "protocol": "gateway",
  "version": "1.0.0",
  "runtime": "swift"
}
```

| Field | Description |
| --- | --- |
| `name` | Unique plugin identifier. Use lowercase letters, numbers, `.`, `_`, or `-`. Must match the source package product name. |
| `protocol` | One of `gateway`, `task_sync`, `code_review`, `source_control`, `tool`, `memory`, or `model_provider`. |
| `version` | Optional semver string for diagnostics. |
| `runtime` | Optional. `"swift"` or `"nodejs"`; defaults to `"swift"`. Legacy aliases: `"swift-dylib"` and `"node"`. |
| `entrypoint` | Required for `nodejs` plugins; ignored for `swift` plugins. |
| `config` | Runtime/plugin-specific JSON configuration. |

The package must expose a dynamic library product named exactly like `plugin.json` `name`:

```swift
.library(
    name: "my-platform",
    type: .dynamic,
    targets: ["MyPlatformPlugin"]
)
```

Install it through the API:

```bash
curl -X POST http://localhost:25101/v1/plugins/install \
  -H 'Content-Type: application/json' \
  -d '{"sourceUrl":"https://github.com/example/my-platform-plugin.git"}'
```

Loopback requests to this install endpoint do not require operator authorization. Requests from other machines remain protected and must include the configured bearer token or identity session.

Or through the CLI:

```bash
sloppy plugin install https://github.com/example/my-platform-plugin.git
sloppy plugin install example@my-platform-plugin
sloppy plugin install ./my-platform-plugin
sloppy plugin install https://github.com/example/my-platform-plugin.git --ref v1.0.0 --force
```

Sloppy stores the cloned source under `<workspace>/plugins/<name>/` and the built binary under `<workspace>/plugin-cache/<name>/<fingerprint>/`. The `plugin.json` file is read as-is and is not rewritten.

### Swift C ABI entry points

The dylib must export a C function matching its plugin protocol:

```c
void* sloppy_gateway_create(const char* manifest_json, void* inbound_receiver_opaque);
void* sloppy_task_sync_create(const char* manifest_json);
void* sloppy_code_review_create(const char* manifest_json);
void* sloppy_source_control_create(const char* manifest_json);
void* sloppy_tool_create(const char* manifest_json);
void* sloppy_memory_create(const char* manifest_json);
void* sloppy_model_provider_create(const char* manifest_json);
```

- `manifest_json` is a UTF-8 JSON string of the manifest.
- `inbound_receiver_opaque` is only passed to gateway plugins; it is an opaque pointer to a retained `GatewayPluginReceiverBox`.
- Return an opaque pointer to a retained `Any...Box` from `PluginSDK` (`AnyGatewayPluginBox`, `AnyTaskSyncProviderBox`, `AnyCodeReviewProviderBox`, `AnySourceControlProviderBox`, `AnyToolPluginBox`, `AnyMemoryPluginBox`, or `AnyModelProviderBox`), or `NULL` on failure.

Sloppy will call `start`, `stop`, and `send` on the returned object through the `GatewayPlugin` protocol.

### Node.js runtime layout

Node.js plugins do not need `Package.swift`; they need `plugin.json` and an entrypoint:

```text
MyNodePlugin/
  plugin.json
  index.js
```

```json
{
  "name": "node-weather",
  "protocol": "tool",
  "runtime": "nodejs",
  "entrypoint": "index.js",
  "config": {
    "supportedTools": ["weather.current"],
    "timeoutMs": 30000
  }
}
```

Sloppy starts `node <entrypoint>`, sends one JSON request on stdin, and expects one JSON response on stdout:

```json
{"id":"...","method":"invoke","params":{"tool":"weather.current","arguments":{"city":"Berlin"}},"manifest":{}}
```

Successful response:

```json
{"id":"...","result":{"temperature":22,"condition":"sunny"}}
```

Error response:

```json
{"id":"...","error":{"code":"unsupported","message":"invoke is not configured"}}
```

Node.js method names match the Swift protocol methods:

| Protocol | Node.js methods |
| --- | --- |
| `gateway` | `start`, `stop`, `send` |
| `task_sync` | `resolveProject`, `importTasks`, `createOrUpdateTask`, `mirrorComment` |
| `code_review` | `listCodeReviews` |
| `source_control` | `inspectRepository`, `workingTreeStatus`, `workingTreeDiff`, `branchDiff`, `currentBranch`, `defaultBranch`, `createWorktree`, `removeWorktree`, `worktreePath`, `restorePathFromHead`, `mergeBranch` |
| `tool` | `invoke` |
| `memory` | `recall`, `save` |
| `model_provider` | `respond` |

### Code-review provider contract

Use `code_review` when a connected service can enumerate pull requests, merge requests, or an equivalent review object for the current account:

```json
{
  "name": "gitlab-reviews",
  "protocol": "code_review",
  "runtime": "nodejs",
  "entrypoint": "index.js",
  "config": {
    "displayName": "GitLab",
    "capabilities": ["list_pull_requests"]
  }
}
```

The host calls `listCodeReviews` with a provider-neutral query:

```json
{
  "state": "open",
  "roles": ["authored", "review_requested"],
  "limit": 100
}
```

The result is an array of `CodeReviewItem` objects. Required fields are `id`, `providerId`, `providerName`, `repository`, `title`, `url`, `state`, `isDraft`, `roles`, and `labels`; providers may also return `number`, `author`, `reviewDecision`, `checksStatus`, `createdAt`, and `updatedAt`. Use ISO-8601 timestamps. Provider failures are isolated: `GET /v1/code-reviews` returns successful items alongside a `failures` map, while `GET /v1/code-reviews/providers` lists every registered provider.

The native client shows comment replies when a provider declares `reply_to_comments`. The `host_credentials` capability enables access-token settings when Sloppy Core can store credentials in the system Keychain. Sloppy's Node.js adapter also uses this capability for providers that declare `read_details` or `reply_to_comments`, since those methods accept a token from Sloppy Core.

To associate reviews with a workspace using a separate source-control provider, include `source_control:<provider-id>` in the review provider's capabilities. Providers that share the same ID are associated automatically. Return `sourceBranch` for the review's source ref and `workspaceBranch` if the corresponding checkout uses a different branch name. The client matches the checkout branch to `workspaceBranch` when supplied and otherwise to `sourceBranch`.

### Node.js Plugin API v2

New Node.js plugins can opt into the schema-first SDK protocol with `apiVersion`:

```json
{
  "name": "weather-plugin",
  "version": "1.0.0",
  "runtime": "nodejs",
  "apiVersion": "2026-05-plugins-v2",
  "entrypoint": "index.js",
  "permissions": {
    "secrets": ["WEATHER_API_KEY"],
    "network": ["api.weather.example"],
    "filesystem": []
  }
}
```

If `apiVersion` is absent, Sloppy loads the plugin through the v1 compatibility protocol above. In v2, `protocol` is optional because the plugin declares capabilities through the handshake.

On startup Sloppy calls:

```json
{"id":"...","method":"plugin.describe","params":{"manifest":{}},"manifest":{}}
```

The plugin returns its declared capabilities and schemas:

```json
{
  "tools": [
    {
      "name": "weather.current",
      "title": "Current Weather",
      "description": "Returns weather for a city.",
      "inputSchema": {
        "type": "object",
        "properties": { "city": { "type": "string" } },
        "required": ["city"]
      }
    }
  ],
  "hooks": [],
  "commands": [],
  "skills": [],
  "providers": []
}
```

Sloppy stores the returned tool schema as the official tool contract and invokes v2 tools through namespaced methods:

```json
{"id":"...","method":"tool.invoke","params":{"tool":"weather.current","arguments":{"city":"Berlin"}},"manifest":{}}
```

Supported v2 method namespaces are:

| Capability | Method |
| --- | --- |
| Tool | `tool.invoke` |
| Hook | `hook.dispatch` |
| Command | `command.run` |
| Gateway | `gateway.start`, `gateway.send` |
| Source control | `source_control.createWorktree`, `source_control.branchDiff`, `source_control.mergeBranch` |
| Code review | `code_review.list` |
| Memory | `memory.recall` |
| Model provider | `model.respond` |

The bundled authoring package at `Plugins/sdk/nodejs` exposes this as `@sloppy/plugin`:

```js
import { definePlugin, z } from "@sloppy/plugin";

export default definePlugin((ctx) => {
  ctx.registerTool({
    name: "weather.current",
    title: "Current Weather",
    description: "Returns a deterministic weather sample for a city.",
    schema: z.object({ city: z.string() }),
    async invoke(arguments_, runtime) {
      runtime.log.info("weather.current", arguments_.city);
      return { city: arguments_.city, temperature: 22, condition: "sunny" };
    }
  });
});
```

Handlers receive a `runtime` object for host-managed services:

```js
runtime.tools.invoke(name, args);
runtime.secrets.get(name);
runtime.store.get(key);
runtime.store.set(key, value);
runtime.llm.complete({ messages });
runtime.events.emit("event.name", payload);
runtime.log.info("message");
```

In the current v2 slice, Sloppy parses permissions and logs declared access. Enforcement is host-owned and will be tightened behind the same manifest fields:

| Permission | Meaning |
| --- | --- |
| `secrets` | Named secrets available through `runtime.secrets.get` |
| `network` | Allowed outbound hosts |
| `filesystem` | Allowed filesystem scopes |
| `tool_dispatch` | Tools the plugin may dispatch |
| `model_calls` | Whether the plugin may call host LLM services |
| `project_context` | Whether the plugin may read project context |
| `channel_send` | Channels the plugin may send to |
| `channel_inject` | Channels the plugin may inject inbound messages into |

Initial lifecycle hook names are `session.start`, `session.end`, `pre_tool_call`, `post_tool_call`, `pre_llm_call`, `post_llm_call`, `gateway.inbound`, `task.started`, and `task.completed`.

Examples live in:

- `Plugins/examples/nodejs-tool-v2`
- `Plugins/examples/nodejs-source-control-v2`
- `Plugins/examples/nodejs-hooks-v2`

Migration path: keep existing v1 plugins unchanged, add `apiVersion` only when the entrypoint can answer `plugin.describe`, then move old `invoke` handlers to `tool.invoke` and return schemas from `ctx.registerTool`.

### Legacy prebuilt plugin layout

Prebuilt dynamic libraries are still supported for backward compatibility:

```
<workspace>/
  plugins/
    my-platform/
      plugin.json
      my-platform.dylib   (or plugin.dylib, libmy-platform.dylib, .so on Linux)
```

---

## Legacy HTTP channel plugins

HTTP channel plugins are standalone servers written in any language. Sloppy communicates with them over a plain JSON protocol. They are supported for older gateway integrations, but new package plugins should use the `nodejs` runtime for non-Swift code.

### How it works

```
Platform (e.g. Slack)
        │
        ▼
  Plugin HTTP Server
        │  POST /v1/channels/{channelId}/messages  (inbound)
        ▼
      Sloppy Core
        │  POST {plugin_base_url}/deliver          (outbound)
        ▼
  Plugin HTTP Server
        │
        ▼
      Platform
```

### Inbound: platform → Sloppy

When a user sends a message, the plugin forwards it to Sloppy:

```
POST {CORE_BASE_URL}/v1/channels/{channelId}/messages
Content-Type: application/json

{
  "userId": "u12345",
  "content": "Hello from Slack"
}
```

`channelId` is the Sloppy channel ID mapped to this conversation.

### Outbound: Sloppy → plugin

Sloppy delivers replies by calling the plugin's `/deliver` endpoint:

```
POST {plugin_base_url}/deliver
Content-Type: application/json

{
  "channelId": "main",
  "userId": "u12345",
  "content": "Hi! How can I help?"
}
```

Response: `200 OK` with `{ "ok": true }`.

### Optional streaming endpoints

Platforms that support editing messages in place can implement three additional endpoints:

**Start a stream:**
```
POST {plugin_base_url}/stream/start
{ "channelId": "main", "userId": "u12345" }
→ { "ok": true, "streamId": "stream-abc" }
```

**Send a chunk:**
```
POST {plugin_base_url}/stream/chunk
{ "streamId": "stream-abc", "channelId": "main", "content": "Partial..." }
→ { "ok": true }
```

**End the stream:**
```
POST {plugin_base_url}/stream/end
{ "streamId": "stream-abc", "channelId": "main", "userId": "u12345", "content": "Final answer." }
→ { "ok": true }
```

If the streaming endpoints are absent (404/501), Sloppy falls back to `/deliver`.

### Minimal Python example

```python
from flask import Flask, request, jsonify
import requests

app = Flask(__name__)

SLOPPY_BASE = "http://localhost:25101"
CHANNEL_ID  = "main"

@app.post("/deliver")
def deliver():
    body = request.json
    # Send body["content"] to the external platform user identified by body["userId"].
    print(f"Outbound → {body['userId']}: {body['content']}")
    return jsonify({"ok": True})

def on_platform_message(user_id: str, text: str):
    """Called when a message arrives from the external platform."""
    requests.post(
        f"{SLOPPY_BASE}/v1/channels/{CHANNEL_ID}/messages",
        json={"userId": user_id, "content": text},
    )

if __name__ == "__main__":
    app.run(port=8080)
```

### Registering an HTTP plugin

Register the plugin via the REST API after Sloppy is running:

```bash
curl -X POST http://localhost:25101/v1/plugins \
  -H "Content-Type: application/json" \
  -d '{
    "type": "my-platform",
    "baseUrl": "http://localhost:8080",
    "channelIds": ["main"],
    "config": {}
  }'
```

Or add it to `sloppy.json` so it is registered on startup (consult the API reference for the full config schema).

| Field | Type | Description |
| --- | --- | --- |
| `type` | string | Plugin kind (`"telegram"`, `"discord"`, `"slack"`, custom) |
| `baseUrl` | string | Root URL of the plugin HTTP server |
| `channelIds` | string[] | Sloppy channel IDs served by this plugin |
| `config` | object | Arbitrary settings (tokens, allow-lists, etc.) |
| `enabled` | bool | Whether Sloppy should deliver to this plugin |

---

## Plugin lifecycle

### Startup

1. Sloppy reads `sloppy.json` and instantiates built-in gateway plugins (Telegram, Discord) if configured.
2. `PluginLoader` scans the `plugins/` directory. `swift` source plugins are built or reused from `plugin-cache`, then loaded via `dlopen`; `nodejs` plugins are initialized from their entrypoint without a Swift build. Legacy prebuilt dynamic libraries are loaded directly.
3. All in-process plugins are registered with `ChannelDeliveryService` and `start(inboundReceiver:)` is called.
4. HTTP plugin records stored in the database become active immediately; source plugins can be installed through `POST /v1/plugins/install` or `sloppy plugin install`.

### Message delivery

- Outbound messages are routed through `ChannelDeliveryService`, which prefers in-process plugins and falls back to HTTP delivery for out-of-process plugins.
- Inbound messages from any plugin arrive via `InboundMessageReceiver.postMessage` and are processed by `ChannelRuntime`.

### Shutdown

Sloppy calls `stop()` on every active in-process gateway plugin during shutdown. Out-of-process plugins are not notified and must handle their own cleanup.

---

## Source-Control Plugins

Source-control providers can optionally implement `SourceControlPullRequestProvider`.
Node.js plugins advertise the capabilities below and implement the corresponding
JSON-RPC methods under `source_control.` with Plugin API v2. Legacy Node.js
plugins use the unprefixed method names. Dates in requests are ISO 8601.

| Capability | Method | Parameters and result |
|---|---|---|
| `pull_request_events` | `pollPullRequestEvents` | Accepts a repository path, account, review IDs, event kinds, start time, and optional opaque cursor. Returns `events`, `nextCursor`, and `hasMore`. |
| `pull_request_context` | `getPullRequestContext` | Accepts the repository path, review reference, optional revision, and byte limit. Returns the existing `CodeReviewDetail` model. |
| `pull_request_comment_reply` | `replyToPullRequestComment` | Accepts the repository path, review reference, parent comment ID, and approved text. Returns the ID and URL of the published reply. |

Emit stable event IDs across retries. Use the same provider and review IDs as the
Pull Requests screen to preserve existing chat links. Supported event kinds are
`review_requested` and `feedback_received`. Providers must filter the latter
to feedback from others on the configured account's open PRs. A page with
`hasMore` must return a cursor that advances to the next page. Reading failures
must leave enough state for the next call to recover missing events.

### Enable PR automation for a project

In the Dashboard, open **Project Settings → PR Auto-review**. Choose the
source, enter the account to watch, select an agent, and enable the triggers
you want. You can restrict the subscription to specific PRs. After the first
event is processed, **Open latest PR chat** takes you to the result.

Use **Review rules** to give the agent project-specific criteria such as
compatibility requirements, testing expectations, or the desired review format.
Saved rules apply when Sloppy prepares new auto-review and feedback messages.
Clear the field to return to standard review criteria.

Select a Source Control provider and repository path for the project. Send
an authenticated `PUT /v1/projects/{projectId}/pr-automation` with this body,
using the login and agent ID for the project:

```json
{
  "enabled": true,
  "agentId": "reviewer",
  "account": "review-login",
  "kinds": ["review_requested", "feedback_received"],
  "reviewIDs": [],
  "intervalSeconds": 60,
  "reviewInstructions": "Check API compatibility and test coverage for migrations."
}
```

An empty `reviewIDs` array watches the account's matching PRs. Use PR IDs to
limit the scope. Read the subscription status and latest chat with `GET` at
the same path. Disable the subscription by sending `enabled: false` with the
current settings.

`reviewInstructions` accepts up to 4,000 characters in UTF-16. Omit it to keep
the saved rules or send an empty string to clear them.

For GitHub, connect GitHub Access in Sloppy so the agent can read the diff and
add `githubRepository` with the repository's `owner/name`. The Core process
needs `SLOPPY_GITHUB_PR_WEBHOOK_SECRET`, and GitHub needs the same
secret at `POST /v1/pr-automation/github/webhook`. Subscribe to pull requests,
pull request reviews, pull request review comments, and issue comments. Set
`reviewNewGitHubPullRequests` to `true` with `review_requested` to also review
newly opened non-draft PRs by others. Add `authored_ready` to `kinds` to review
your own GitHub PR when it opens ready for review or leaves draft. Sloppy
deduplicates ready events for the same PR and head revision.

The agent prepares a result in the linked PR chat. It can apply a fix to a
verified task worktree in a chat configured to ask for tool approval. To publish
an approved response, send an authenticated
`POST /v1/projects/{projectId}/pr-automation/reply` with `eventId` from the
automation message and the final `body`.

Source-control plugins let project review isolation use something other than `git worktree`. The built-in provider remains `git-cli`; projects can opt into another provider from the CLI:

```bash
sloppy source-control list
sloppy project update my-project \
  --repo-path /repos/my-service \
  --source-control-provider command-source-control
```

Node.js source-control plugins use the same JSON-lines stdio protocol as other `nodejs` plugins. Sloppy sends one request:

```json
{"id":"...","method":"createWorktree","params":{"repoPath":"/repo","taskId":"task-1","baseBranch":"HEAD"},"manifest":{}}
```

The plugin responds with either:

```json
{"id":"...","result":{"worktreePath":"/repo/.sloppy-worktrees/task-1","branchName":"sloppy/task-1"}}
```

or:

```json
{"id":"...","error":{"code":"unsupported","message":"mergeBranch is not configured"}}
```

### Command Adapter Example

The repository includes `Plugins/command-source-control`, a Node.js adapter that runs configured CLI commands. Install or copy it into the Sloppy workspace plugins directory and configure your source-control commands in `plugin.json`. This example uses Git to demonstrate the command templates.

```json
{
  "name": "command-source-control",
  "protocol": "source_control",
  "runtime": "nodejs",
  "entrypoint": "index.js",
  "config": {
    "displayName": "Custom Source Control",
    "worktreeRootName": ".sloppy-worktree",
    "capabilities": ["worktrees", "working_tree_diff", "branch_diff"],
    "commands": {
      "createWorktree": ["git", "-C", "{repoPath}", "worktree", "add", "-b", "{branchName}", "{worktreePath}", "{baseBranch}"],
      "removeWorktree": ["git", "-C", "{repoPath}", "worktree", "remove", "{worktreePath}"],
      "workingTreeDiff": ["git", "-C", "{path}", "diff", "HEAD"],
      "branchDiff": ["git", "-C", "{repoPath}", "diff", "{baseBranch}...{branchName}"]
    }
  }
}
```

Command templates receive `{repoPath}`, `{path}`, `{taskId}`, `{worktreePath}`, `{branchName}`, `{baseBranch}`, `{targetBranch}`, and `{relativePath}`. If an operation command is missing, Sloppy receives an unsupported-operation error instead of guessing.

---

## Quick reference

| Type | Protocol | Key methods | Source runtimes |
| --- | --- | --- | --- |
| Gateway | `GatewayPlugin` | `start`, `stop`, `send` | `swift`, `nodejs` |
| Gateway (streaming) | `StreamingGatewayPlugin` | `beginStreaming`, `updateStreaming`, `endStreaming` | `swift` |
| Source Control | `SourceControlProvider` | `createWorktree`, `branchDiff`, `mergeBranch` | `swift`, `nodejs` |
| Tool | `ToolPlugin` | `invoke` | `swift`, `nodejs` |
| Memory | `MemoryPlugin` | `recall`, `save` | `swift`, `nodejs` |
| Model Provider | `ModelProvider` | `createLanguageModel`, `generationOptions` | `swift`, `nodejs` |
