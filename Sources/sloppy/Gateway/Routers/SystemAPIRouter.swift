import ChannelPluginSupport
import Foundation
import Protocols
import PluginSDK

private struct RuntimeConfigResponse: Encodable {
    var config: CoreConfig
    var debugEnabled: Bool

    func encode(to encoder: Encoder) throws {
        try config.encode(to: encoder)
        var container = encoder.container(keyedBy: RuntimeConfigResponseKeys.self)
        try container.encode(debugEnabled, forKey: .debugEnabled)
    }

    private enum RuntimeConfigResponseKeys: String, CodingKey {
        case debugEnabled
    }
}

private struct UpdateStatusResponse: Encodable {
    var currentVersion: String
    var latestVersion: String?
    var updateAvailable: Bool
    var releaseUrl: String?
    var publishedAt: Date?
    var lastCheckedAt: Date?
    var isReleaseBuild: Bool
    var deploymentKind: DeploymentKind
    var currentCommit: String?
    var currentBranch: String?
    var currentCommitDate: Date?
    var latestCommit: String?
    var latestCommitDate: Date?
    var latestBranch: String?
    var updateKind: UpdateKind
}

private struct SelectDirectoryResponse: Encodable {
    var path: String?
}

private struct SelectDirectoriesResponse: Encodable {
    var paths: [String]
}

private struct DashboardAuthValidateResponse: Encodable {
    struct Capabilities: Encodable {
        var acceptsLegacyToken: Bool
        var mutatingRoutesProtected: Bool
        var terminalWebSocketProtected: Bool
    }

    var ok: Bool
    var capabilities: Capabilities
}

private struct DashboardAuthStatusResponse: Encodable {
    var enabled: Bool
    var capabilities: DashboardAuthValidateResponse.Capabilities
}

private struct HealthResponse: Encodable {
    var status: String
    var pid: Int32
}

private extension UpdateStatusResponse {
    init(_ status: UpdateStatus) {
        self.currentVersion = status.currentVersion
        self.latestVersion = status.latestVersion
        self.updateAvailable = status.updateAvailable
        self.releaseUrl = status.releaseUrl
        self.publishedAt = status.publishedAt
        self.lastCheckedAt = status.lastCheckedAt
        self.isReleaseBuild = status.isReleaseBuild
        self.deploymentKind = status.deploymentKind
        self.currentCommit = status.currentCommit
        self.currentBranch = status.currentBranch
        self.currentCommitDate = status.currentCommitDate
        self.latestCommit = status.latestCommit
        self.latestCommitDate = status.latestCommitDate
        self.latestBranch = status.latestBranch
        self.updateKind = status.updateKind
    }
}

struct SystemAPIRouter: APIRouter {
    private let service: CoreService

    init(service: CoreService) {
        self.service = service
    }

    func configure(on router: CoreRouterRegistrar) {
        router.get("/health", metadata: RouteMetadata(summary: "Health check", description: "Returns the current status of the sloppy service", tags: ["System"])) { _ in
            CoreRouter.encodable(
                status: HTTPStatus.ok,
                payload: HealthResponse(status: "ok", pid: ProcessInfo.processInfo.processIdentifier)
            )
        }

        router.get("/v1/system/edition", metadata: RouteMetadata(summary: "Get product edition", description: "Returns Community or Enterprise module capabilities without requiring a phone-home check", tags: ["System"])) { _ in
            let status = await service.enterpriseRuntimeStatus()
            return CoreRouter.encodable(status: HTTPStatus.ok, payload: status)
        }

        router.get("/v1/system/performance", metadata: RouteMetadata(summary: "Get runtime performance telemetry", description: "Returns recent model streaming and tool execution latency samples", tags: ["System"])) { request in
            let requestedLimit = request.queryParam("limit").flatMap(Int.init) ?? 60
            let snapshot = await service.runtimePerformanceSnapshot(limit: max(1, min(requestedLimit, 240)))
            return CoreRouter.encodable(status: HTTPStatus.ok, payload: snapshot)
        }

        router.get("/v1/channel/slash-commands", metadata: RouteMetadata(summary: "List channel slash commands", description: "Returns the same command metadata as Telegram/Discord channel plugins (ChannelCommandHandler)", tags: ["System"])) { _ in
            let items: [ChannelSlashCommandItem] = ChannelCommandHandler.commands.map { cmd in
                ChannelSlashCommandItem(name: cmd.name, description: cmd.description, argument: cmd.argument)
            }
            let payload = ChannelSlashCommandsResponse(commands: items)
            return CoreRouter.encodable(status: HTTPStatus.ok, payload: payload)
        }

        router.get("/v1/bulletins", metadata: RouteMetadata(summary: "List bulletins", description: "Returns a list of active system bulletins", tags: ["System"])) { _ in
            let bulletins = await service.getBulletins()
            return CoreRouter.encodable(status: HTTPStatus.ok, payload: bulletins)
        }

        router.get("/v1/visor/ready", metadata: RouteMetadata(summary: "Visor readiness", description: "Returns whether Visor has completed its first supervision tick", tags: ["System"])) { _ in
            let ready = await service.isVisorReady()
            return CoreRouter.encodable(status: HTTPStatus.ok, payload: VisorReadyResponse(ready: ready))
        }

        router.post("/v1/visor/chat", metadata: RouteMetadata(summary: "Ask Visor", description: "Sends a question to Visor and returns an answer", tags: ["System"])) { request in
            guard let body = request.body,
                  let payload = CoreRouter.decode(body, as: VisorChatRequest.self)
            else {
                return CoreRouter.json(status: HTTPStatus.badRequest, payload: ["error": ErrorCode.invalidBody])
            }
            let answer = await service.postVisorChat(question: payload.question)
            return CoreRouter.encodable(status: HTTPStatus.ok, payload: VisorChatResponse(answer: answer))
        }

        router.get("/v1/visor/chat/stream", metadata: RouteMetadata(summary: "Stream Visor answer", description: "Streams a Visor answer as SSE delta events for a given question query param", tags: ["System"])) { request in
            let question = request.queryParam("question") ?? ""
            guard !question.isEmpty else {
                return CoreRouter.json(status: HTTPStatus.badRequest, payload: ["error": ErrorCode.invalidBody])
            }
            let stream = await service.streamVisorChat(question: question)
            return CoreRouter.sseText(status: HTTPStatus.ok, stream: stream)
        }

        router.get("/v1/workers", metadata: RouteMetadata(summary: "List workers", description: "Returns a list of active worker runtimes", tags: ["System"])) { _ in
            let workers = await service.workerSnapshots()
            return CoreRouter.encodable(status: HTTPStatus.ok, payload: workers)
        }

        router.post("/v1/workers/:workerId/cancel", metadata: RouteMetadata(summary: "Cancel worker", description: "Cancels a specific worker runtime by id", tags: ["System"])) { request in
            let workerId = request.pathParam("workerId") ?? ""
            let payload: WorkerCancelRequest
            if let body = request.body {
                guard let decoded = CoreRouter.decode(body, as: WorkerCancelRequest.self) else {
                    return CoreRouter.json(status: HTTPStatus.badRequest, payload: ["error": ErrorCode.invalidBody])
                }
                payload = decoded
            } else {
                payload = WorkerCancelRequest()
            }

            let accepted = await service.cancelWorker(workerId: workerId, reason: payload.reason)
            return CoreRouter.encodable(
                status: accepted ? HTTPStatus.ok : HTTPStatus.notFound,
                payload: WorkerCancelResponse(workerId: workerId, cancelled: accepted)
            )
        }

        router.get("/v1/config", metadata: RouteMetadata(summary: "Get config", description: "Returns the current sloppy configuration", tags: ["System"])) { _ in
            let config = await service.getConfig()
            let response = RuntimeConfigResponse(config: config, debugEnabled: !SloppyVersion.isReleaseBuild)
            return CoreRouter.encodable(status: HTTPStatus.ok, payload: response)
        }

        router.get("/v1/config/chat-approval-default", metadata: RouteMetadata(summary: "Get default chat approval mode", description: "Returns the approval mode used for new root chats", tags: ["System"])) { _ in
            CoreRouter.encodable(status: HTTPStatus.ok, payload: await service.getDefaultChatApprovalPolicy())
        }

        router.get("/v1/config/worktrees", metadata: RouteMetadata(summary: "Get worktree storage", description: "Returns disk usage and the limit for managed worktrees", tags: ["System"])) { _ in
            do {
                return CoreRouter.encodable(status: HTTPStatus.ok, payload: try await service.worktreeStorageStatus())
            } catch {
                return CoreRouter.json(status: HTTPStatus.internalServerError, payload: ["error": "worktree_storage_read_failed", "message": error.localizedDescription])
            }
        }

        router.put("/v1/config/worktrees", metadata: RouteMetadata(summary: "Set worktree storage limit", description: "Sets the worktree quota in whole gigabytes", tags: ["System"])) { request in
            guard let body = request.body, let settings = CoreRouter.decode(body, as: WorktreeStorageLimit.self) else {
                return CoreRouter.json(status: HTTPStatus.badRequest, payload: ["error": ErrorCode.invalidBody])
            }
            do {
                return CoreRouter.encodable(status: HTTPStatus.ok, payload: try await service.setWorktreeStorageLimit(settings))
            } catch WorktreeStorageError.invalidLimit {
                return CoreRouter.json(status: HTTPStatus.badRequest, payload: ["error": "invalid_worktree_storage_limit"])
            } catch {
                return CoreRouter.json(status: HTTPStatus.internalServerError, payload: ["error": "worktree_storage_write_failed", "message": error.localizedDescription])
            }
        }

        router.post("/v1/config/worktrees/cleanup", metadata: RouteMetadata(summary: "Clean up worktrees", description: "Removes clean worktrees of completed, merged tasks", tags: ["System"])) { _ in
            do {
                return CoreRouter.encodable(status: HTTPStatus.ok, payload: try await service.cleanWorktreeStorage())
            } catch {
                return CoreRouter.json(status: HTTPStatus.internalServerError, payload: ["error": "worktree_storage_cleanup_failed", "message": error.localizedDescription])
            }
        }

        router.put("/v1/config/chat-approval-default", metadata: RouteMetadata(summary: "Set default chat approval mode", description: "Updates the server default without changing existing chats or other settings", tags: ["System"])) { request in
            guard let body = request.body, let policy = CoreRouter.decode(body, as: SessionApprovalPolicy.self) else {
                return CoreRouter.json(status: HTTPStatus.badRequest, payload: ["error": ErrorCode.invalidBody])
            }
            do {
                return CoreRouter.encodable(status: HTTPStatus.ok, payload: try await service.setDefaultChatApprovalPolicy(policy))
            } catch {
                return CoreRouter.json(status: HTTPStatus.internalServerError, payload: ["error": ErrorCode.configWriteFailed])
            }
        }

        router.get("/v1/voice/config", metadata: RouteMetadata(summary: "Get voice mode config", description: "Returns the sanitized effective voice mode configuration", tags: ["System"])) { _ in
            let response = await service.voiceModeConfig()
            return CoreRouter.encodable(status: HTTPStatus.ok, payload: response)
        }

        router.get("/v1/voice/capabilities", metadata: RouteMetadata(summary: "Get voice mode capabilities", description: "Returns available OpenAI voice mode models and built-in voices", tags: ["System"])) { _ in
            let response = await service.voiceModeCapabilities()
            return CoreRouter.encodable(status: HTTPStatus.ok, payload: response)
        }

        router.post("/v1/voice/transcriptions", metadata: RouteMetadata(summary: "Transcribe voice audio", description: "Transcribes bounded browser audio through the configured speech-to-text provider (OpenAI or Groq)", tags: ["System"])) { request in
            guard let body = request.body,
                  let payload = CoreRouter.decode(body, as: VoiceModeTranscriptionRequest.self)
            else {
                return CoreRouter.json(status: HTTPStatus.badRequest, payload: ["error": ErrorCode.invalidBody])
            }
            do {
                let response = try await service.transcribeVoice(payload)
                return CoreRouter.encodable(status: HTTPStatus.ok, payload: response)
            } catch CoreService.VoiceModeError.invalidPayload {
                return CoreRouter.json(status: HTTPStatus.badRequest, payload: ["error": ErrorCode.invalidBody])
            } catch CoreService.VoiceModeError.openAINotConfigured {
                return CoreRouter.json(status: HTTPStatus.conflict, payload: ["error": "voice_openai_not_configured"])
            } catch CoreService.VoiceModeError.providerNotConfigured(let provider) {
                return CoreRouter.json(status: HTTPStatus.conflict, payload: ["error": "voice_\(provider)_not_configured"])
            } catch {
                return CoreRouter.json(status: HTTPStatus.internalServerError, payload: ["error": "voice_transcription_failed"])
            }
        }

        router.post("/v1/voice/speech", metadata: RouteMetadata(summary: "Generate voice speech", description: "Generates spoken audio through the configured text-to-speech provider (OpenAI, ElevenLabs or system)", tags: ["System"])) { request in
            guard let body = request.body,
                  let payload = CoreRouter.decode(body, as: VoiceModeSpeechRequest.self)
            else {
                return CoreRouter.json(status: HTTPStatus.badRequest, payload: ["error": ErrorCode.invalidBody])
            }
            do {
                let response = try await service.synthesizeVoice(payload)
                return CoreRouter.encodable(status: HTTPStatus.ok, payload: response)
            } catch CoreService.VoiceModeError.invalidPayload {
                return CoreRouter.json(status: HTTPStatus.badRequest, payload: ["error": ErrorCode.invalidBody])
            } catch CoreService.VoiceModeError.openAINotConfigured {
                return CoreRouter.json(status: HTTPStatus.conflict, payload: ["error": "voice_openai_not_configured"])
            } catch CoreService.VoiceModeError.providerNotConfigured(let provider) {
                return CoreRouter.json(status: HTTPStatus.conflict, payload: ["error": "voice_\(provider)_not_configured"])
            } catch {
                return CoreRouter.json(status: HTTPStatus.internalServerError, payload: ["error": "voice_speech_failed"])
            }
        }

        router.get("/v1/voice/whisper/status", metadata: RouteMetadata(summary: "Get on-device recognition status", description: "Reports whether whisper.cpp, ffmpeg and a speech model are installed, plus the current install job", tags: ["System"])) { _ in
            let response = await service.whisperStatus()
            return CoreRouter.encodable(status: HTTPStatus.ok, payload: response)
        }

        router.post("/v1/voice/whisper/install", metadata: RouteMetadata(summary: "Install on-device recognition", description: "Starts installing whisper.cpp and ffmpeg with Homebrew and downloads the selected speech model", tags: ["System"])) { request in
            guard let body = request.body,
                  let payload = CoreRouter.decode(body, as: VoiceModeWhisperInstallRequest.self)
            else {
                return CoreRouter.json(status: HTTPStatus.badRequest, payload: ["error": ErrorCode.invalidBody])
            }
            do {
                let job = try await service.startWhisperInstall(payload)
                return CoreRouter.encodable(status: HTTPStatus.ok, payload: job)
            } catch CoreService.VoiceModeError.invalidPayload {
                return CoreRouter.json(status: HTTPStatus.badRequest, payload: ["error": ErrorCode.invalidBody])
            } catch CoreService.VoiceModeError.installInProgress {
                return CoreRouter.json(status: HTTPStatus.conflict, payload: ["error": "voice_whisper_install_in_progress"])
            } catch {
                return CoreRouter.json(status: HTTPStatus.internalServerError, payload: ["error": "voice_whisper_install_failed"])
            }
        }

        router.post("/v1/voice/realtime/session", metadata: RouteMetadata(summary: "Create realtime voice session", description: "Mints a short-lived, single-use credential for a browser-direct realtime voice session. Provider API keys are never returned", tags: ["System"])) { _ in
            do {
                let response = try await service.createRealtimeVoiceSession()
                return CoreRouter.encodable(status: HTTPStatus.ok, payload: response)
            } catch CoreService.VoiceModeError.providerNotConfigured(let provider) {
                return CoreRouter.json(status: HTTPStatus.conflict, payload: ["error": "voice_\(provider)_not_configured"])
            } catch {
                return CoreRouter.json(status: HTTPStatus.internalServerError, payload: ["error": "voice_realtime_session_failed"])
            }
        }

        router.post("/v1/git-sync/run", metadata: RouteMetadata(summary: "Run workspace Git Sync", description: "Synchronizes the workspace configuration snapshot to the configured Git repository", tags: ["System"])) { _ in
            do {
                let response = try await service.runWorkspaceGitSyncNow()
                return CoreRouter.encodable(status: HTTPStatus.ok, payload: response)
            } catch let error as WorkspaceGitSyncRunError {
                return CoreRouter.encodable(status: HTTPStatus.badRequest, payload: error.response)
            } catch {
                return CoreRouter.encodable(
                    status: HTTPStatus.badRequest,
                    payload: WorkspaceGitSyncResponse(
                        ok: false,
                        message: error.localizedDescription,
                        branch: ""
                    )
                )
            }
        }

        router.post("/v1/dashboard/auth/validate", metadata: RouteMetadata(summary: "Validate dashboard token", description: "Validates dashboard operator auth and returns current capability flags", tags: ["System"])) { _ in
            let status = await service.dashboardAuthStatus()
            return CoreRouter.encodable(
                status: HTTPStatus.ok,
                payload: DashboardAuthValidateResponse(
                    ok: true,
                    capabilities: .init(
                        acceptsLegacyToken: status.acceptsLegacyToken,
                        mutatingRoutesProtected: status.protectsMutatingRoutes,
                        terminalWebSocketProtected: status.protectsTerminalWebSocket
                    )
                )
            )
        }

        router.get("/v1/dashboard/auth/status", metadata: RouteMetadata(summary: "Dashboard auth status", description: "Returns whether dashboard operator auth is enabled without exposing the token", tags: ["System"])) { _ in
            let status = await service.dashboardAuthStatus()
            return CoreRouter.encodable(
                status: HTTPStatus.ok,
                payload: DashboardAuthStatusResponse(
                    enabled: status.enabled,
                    capabilities: .init(
                        acceptsLegacyToken: status.acceptsLegacyToken,
                        mutatingRoutesProtected: status.protectsMutatingRoutes,
                        terminalWebSocketProtected: status.protectsTerminalWebSocket
                    )
                )
            )
        }

        router.get("/v1/logs", metadata: RouteMetadata(summary: "Get logs", description: "Returns the system logs", tags: ["System"])) { _ in
            do {
                let response = try await service.getSystemLogs()
                return CoreRouter.encodable(status: HTTPStatus.ok, payload: response)
            } catch let error as CoreService.SystemLogsError {
                return CoreRouter.systemLogsErrorResponse(error, fallback: ErrorCode.systemLogsReadFailed)
            } catch {
                return CoreRouter.json(status: HTTPStatus.internalServerError, payload: ["error": ErrorCode.systemLogsReadFailed])
            }
        }

        router.post("/v1/support/issue-report", metadata: RouteMetadata(summary: "Create issue report", description: "Builds a GitHub issue URL with sanitized diagnostic logs", tags: ["System"])) { request in
            let payload: IssueReportRequest
            if let body = request.body {
                guard let decoded = CoreRouter.decode(body, as: IssueReportRequest.self) else {
                    return CoreRouter.json(status: HTTPStatus.badRequest, payload: ["error": ErrorCode.invalidBody])
                }
                payload = decoded
            } else {
                payload = IssueReportRequest()
            }

            do {
                let response = try await service.createIssueReport(request: payload)
                return CoreRouter.encodable(status: HTTPStatus.ok, payload: response)
            } catch {
                return CoreRouter.json(status: HTTPStatus.internalServerError, payload: ["error": ErrorCode.issueReportFailed])
            }
        }

        router.put("/v1/config", metadata: RouteMetadata(summary: "Update config", description: "Updates the sloppy configuration", tags: ["System"])) { request in
            guard let body = request.body,
                  let payload = CoreRouter.decode(body, as: CoreConfig.self)
            else {
                return CoreRouter.json(status: HTTPStatus.badRequest, payload: ["error": ErrorCode.invalidBody])
            }

            do {
                let config = try await service.updateConfig(payload)
                return CoreRouter.encodable(status: HTTPStatus.ok, payload: config)
            } catch {
                return CoreRouter.json(status: HTTPStatus.internalServerError, payload: ["error": ErrorCode.configWriteFailed])
            }
        }

        router.post("/v1/workers", metadata: RouteMetadata(summary: "Create worker", description: "Registers a new worker runtime", tags: ["System"])) { request in
            guard let body = request.body,
                  let payload = CoreRouter.decode(body, as: WorkerCreateRequest.self)
            else {
                return CoreRouter.json(status: HTTPStatus.badRequest, payload: ["error": ErrorCode.invalidBody])
            }

            let workerId = await service.postWorker(request: payload)
            return CoreRouter.encodable(status: HTTPStatus.created, payload: WorkerCreateResponse(workerId: workerId))
        }

        router.get("/v1/token-usage", metadata: RouteMetadata(summary: "List token usage", description: "Returns token usage statistics across all projects and agents", tags: ["System"])) { request in
            let channelId = request.queryParam("channelId")
            let taskId = request.queryParam("taskId")
            let from: Date? = request.queryParam("from").flatMap { CoreRouter.isoDate(from: $0) }
            let to: Date? = request.queryParam("to").flatMap { CoreRouter.isoDate(from: $0) }

            let response = await service.listTokenUsage(channelId: channelId, taskId: taskId, from: from, to: to, contextModel: request.queryParam("contextModel"))
            return CoreRouter.encodable(status: HTTPStatus.ok, payload: response)
        }

        router.get("/v1/semantic-decisions/spending", metadata: RouteMetadata(
            summary: "Get JEV spending",
            description: "Returns persisted semantic-decision cost, calls, and token usage grouped by UTC day",
            tags: ["System"]
        )) { request in
            let rawFrom = request.queryParam("from")
            let rawTo = request.queryParam("to")
            let from = rawFrom.flatMap { CoreRouter.isoDate(from: $0) }
            let to = rawTo.flatMap { CoreRouter.isoDate(from: $0) }
            guard (rawFrom == nil || from != nil), (rawTo == nil || to != nil) else {
                return CoreRouter.json(status: HTTPStatus.badRequest, payload: ["error": "invalid_date_range"])
            }
            if let from, let to, from > to {
                return CoreRouter.json(status: HTTPStatus.badRequest, payload: ["error": "invalid_date_range"])
            }
            return CoreRouter.encodable(status: HTTPStatus.ok, payload: await service.semanticDecisionSpending(from: from, to: to))
        }

        router.get("/v1/updates/check", metadata: RouteMetadata(summary: "Get update status", description: "Returns the current and latest available version of Sloppy", tags: ["System"])) { _ in
            let status = await service.getUpdateStatus()
            return CoreRouter.encodable(status: HTTPStatus.ok, payload: UpdateStatusResponse(status))
        }

        router.post("/v1/updates/check", metadata: RouteMetadata(summary: "Force update check", description: "Forces a fresh check against GitHub releases and returns the result", tags: ["System"])) { _ in
            let status = await service.forceUpdateCheck()
            return CoreRouter.encodable(status: HTTPStatus.ok, payload: UpdateStatusResponse(status))
        }

        router.post("/v1/generate", metadata: RouteMetadata(summary: "Generate text", description: "Generates text using the configured model provider for one-shot completion tasks", tags: ["System"])) { request in
            guard let body = request.body,
                  let payload = CoreRouter.decode(body, as: GenerateTextRequest.self)
            else {
                return CoreRouter.json(status: HTTPStatus.badRequest, payload: ["error": ErrorCode.invalidBody])
            }

            do {
                let response = try await service.generateText(request: payload)
                return CoreRouter.encodable(status: HTTPStatus.ok, payload: response)
            } catch {
                return CoreRouter.json(status: HTTPStatus.internalServerError, payload: ["error": "generation_failed"])
            }
        }

        router.post("/v1/system/select-directory", metadata: RouteMetadata(summary: "Select local directory", description: "Opens a native directory picker and returns the selected directory path", tags: ["System"])) { _ in
            let path = await service.selectDirectory()
            return CoreRouter.encodable(status: HTTPStatus.ok, payload: SelectDirectoryResponse(path: path))
        }

        router.post("/v1/system/select-directories", metadata: RouteMetadata(summary: "Select local directories", description: "Opens a native directory picker and returns the selected directory paths", tags: ["System"])) { _ in
            let paths = await service.selectDirectories()
            return CoreRouter.encodable(status: HTTPStatus.ok, payload: SelectDirectoriesResponse(paths: paths))
        }
    }
}
