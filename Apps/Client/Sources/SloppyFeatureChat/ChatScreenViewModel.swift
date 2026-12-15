import AdaEngine
import Foundation
import Observation
import SloppyClientCore

@Observable
@MainActor
public final class ChatTranscriptState {
    // ChatChrome observes only the transition between greeting and transcript.
    private(set) var isEmpty = true
    @ObservationIgnored private(set) var revision: UInt64 = 0
    @ObservationIgnored var scrollPolicy = ChatTranscriptScrollPolicy()
    public private(set) var messages: [ChatMessage] = [] {
        didSet {
            revision &+= 1
            if isEmpty != messages.isEmpty { isEmpty = messages.isEmpty }
            if isEmpty { scrollPolicy = ChatTranscriptScrollPolicy() }
        }
    }

    var lastMessage: ChatMessage? {
        messages.last
    }

    var hasEarlierMessages: Bool {
        false
    }

    var hiddenMessageCount: Int {
        0
    }

    func replaceAll(_ newMessages: [ChatMessage]) {
        messages = newMessages
    }

    func hydrate(_ history: [ChatMessage]) {
        // A send may already be visible while the initial REST snapshot is in flight.
        let pending = messages.filter { $0.id.hasPrefix("optimistic-user-") }
        messages = history + pending
    }

    func clear() {
        messages = []
    }

    func append(_ message: ChatMessage) {
        messages.append(message)
    }

    func removeAll(where shouldBeRemoved: (ChatMessage) -> Bool) {
        messages.removeAll(where: shouldBeRemoved)
    }

    func upsert(_ message: ChatMessage) {
        // The streaming assistant normally updates the tail of a long transcript.
        if let idx = messages.lastIndex(where: { $0.id == message.id }) {
            if messages[idx] != message { messages[idx] = message }
        } else {
            messages.append(message)
        }
    }

    func appendAssistantDelta(_ text: String, id: String) {
        if let index = messages.lastIndex(where: { $0.id == id }), !messages[index].segments.isEmpty {
            messages[index].segments[0].text?.append(text)
        } else {
            messages.append(ChatMessage(
                id: id,
                role: .assistant,
                segments: [ChatMessageSegment(kind: .text, text: text)]
            ))
        }
    }

    func revealEarlierMessages() {
        // Kept as a no-op for compatibility with older views/tests: all
        // loaded session messages are now visible and scrollable at once.
    }
}

@MainActor
public protocol ChatProjectSource: AnyObject {
    var projects: [APIProjectRecord] { get }
}

@Observable
@MainActor
public final class ChatScreenViewModel {
    public private(set) var agents: [APIAgentRecord] = []
    public private(set) var selectedAgent: APIAgentRecord?
    public weak var projectSource: (any ChatProjectSource)?
    private var standaloneProjects: [APIProjectRecord] = []
    public var projects: [APIProjectRecord] { projectSource?.projects ?? standaloneProjects }
    public var selectedProjectId: String? { activeProjectId }
    public var selectedProjectName: String? { projects.first { $0.id == activeProjectId }?.name }
    public private(set) var sessions: [ChatSessionSummary] = []
    public var selectedSessionId: String?
    public var pinnedSessionIds: Set<String> { settings.pinnedSessionIds }
    public private(set) var activeContextTitle: String?
    public private(set) var sessionActionStatus: String?
    public private(set) var isLoadingSessions = false
    public private(set) var isSending = false
    public private(set) var sendError: String?
    public var showAgentPicker = false
    public var showSessionPicker = false
    public let transcript = ChatTranscriptState()
    public let composerDraft = ChatComposerDraft()
    var composerAPI: SloppyAPIClient { apiClient }

    public var messages: [ChatMessage] {
        transcript.messages
    }

    @ObservationIgnored private let apiClient: SloppyAPIClient
    @ObservationIgnored private let settings: ClientSettings
    public let connectionMonitor: ConnectionMonitor
    @ObservationIgnored private let onOpenSettings: @MainActor () -> Void
    @ObservationIgnored private let restoresLastSession: Bool
    @ObservationIgnored private var pendingSession: ChatSessionSummary?

    @ObservationIgnored private var socketManager: SessionSocketManager?
    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var sessionStatusTask: Task<Void, Never>?
    @ObservationIgnored private var streamingFlushTask: Task<Void, Never>?
    @ObservationIgnored private var pendingStreamingSessionId: String?
    @ObservationIgnored private var pendingStreamingAssistantText = ""
    @ObservationIgnored private var pendingNavigationRequest: ChatNavigationRequest?
    @ObservationIgnored private var lastAppliedNavigationRequestId: Int?
    private var activeProjectId: String?
    @ObservationIgnored private var didLoadInitialData = false
    @ObservationIgnored private var isLoadingInitialData = false
    @ObservationIgnored private var initialLoadTask: Task<Void, Never>?
    @ObservationIgnored private var isStopped = false
    @ObservationIgnored private var sessionLoadGeneration = 0

    public init(
        apiClient: SloppyAPIClient,
        settings: ClientSettings,
        connectionMonitor: ConnectionMonitor,
        onOpenSettings: @escaping @MainActor () -> Void,
        restoresLastSession: Bool = true
    ) {
        self.apiClient = apiClient
        self.settings = settings
        self.connectionMonitor = connectionMonitor
        self.onOpenSettings = onOpenSettings
        self.restoresLastSession = restoresLastSession
    }

    public func openSettings() {
        onOpenSettings()
    }

    public func dismissOverlays() {
        showAgentPicker = false
        showSessionPicker = false
    }

    public func loadInitialData() {
        guard !isStopped, !didLoadInitialData, !isLoadingInitialData else { return }

        isLoadingInitialData = true
        initialLoadTask = Task { @MainActor in
            defer {
                didLoadInitialData = true
                isLoadingInitialData = false
            }

            async let projectList: Void = loadStandaloneProjects()
            let fetched = (try? await apiClient.fetchAgents()) ?? []
            guard !Task.isCancelled else { return }
            agents = fetched

            let lastId = settings.lastAgentId
            selectedAgent = fetched.first(where: { $0.id == lastId }) ?? fetched.first
            if let pendingSession {
                self.pendingSession = nil
                openSession(pendingSession)
                if let agent = selectedAgent { await loadSessions(for: agent) }
            } else if let pendingNavigationRequest {
                // Routing loads the appropriate agent/project list itself.
                applyNavigationRequest(pendingNavigationRequest)
            } else if let agent = selectedAgent {
                let lastSessionId = settings.lastSessionId
                await loadSessions(for: agent)
                if !Task.isCancelled, restoresLastSession, selectedAgent?.id == agent.id,
                   selectedSessionId == nil, lastAppliedNavigationRequestId == nil {
                    if let lastSessionId, let session = sessions.first(where: { $0.id == lastSessionId }) {
                        selectSession(lastSessionId, projectId: session.projectId)
                    } else {
                        settings.lastSessionId = nil
                    }
                }
            }

            await projectList
        }
    }

    private func loadStandaloneProjects() async {
        guard projectSource == nil else { return }
        let loaded = (try? await apiClient.fetchProjects()) ?? []
        guard !Task.isCancelled else { return }
        standaloneProjects = loaded
    }

    public func openSessionWhenReady(_ session: ChatSessionSummary) {
        if didLoadInitialData || !agents.isEmpty {
            openSession(session)
        } else {
            pendingSession = session
            loadInitialData()
        }
    }

    public func stop() {
        isStopped = true
        initialLoadTask?.cancel()
        initialLoadTask = nil
        sessionLoadGeneration += 1
        sessionStatusTask?.cancel()
        disconnectCurrentSession()
    }

    public func removeDeletedSession(_ session: ChatSessionSummary) {
        sessions.removeAll { $0.id == session.id && $0.agentId == session.agentId }
    }

    public func selectPersonalContext() {
        applyNavigationRequest(ChatNavigationRequest(id: (lastAppliedNavigationRequestId ?? 0) + 1, context: .blank))
    }

    public func selectProjectContext(_ project: APIProjectRecord) {
        applyNavigationRequest(ChatNavigationRequest(
            id: (lastAppliedNavigationRequestId ?? 0) + 1,
            context: .project(projectId: project.id, projectName: project.name, agentId: project.actors?.first)
        ))
    }

    public func loadSessions(for agent: APIAgentRecord, projectId: String? = nil) async {
        sessionLoadGeneration += 1
        let generation = sessionLoadGeneration
        isLoadingSessions = true
        let fetched = (try? await apiClient.fetchAgentSessions(agentId: agent.id, projectId: projectId)) ?? []
        guard generation == sessionLoadGeneration else { return }
        sessions = sortSessions(fetched.filter { $0.kind != "heartbeat" })
        isLoadingSessions = false
    }

    public func pickAgent(_ agent: APIAgentRecord) {
        showAgentPicker = false
        switchAgent(agent)
    }

    public func pickSession(_ session: ChatSessionSummary) {
        showSessionPicker = false
        openSession(session)
    }

    public func pickNewSession() {
        showSessionPicker = false
        startNewSession()
    }

    public func deleteSession(_ session: ChatSessionSummary) {
        guard let agent = selectedAgent else { return }
        Task { @MainActor in
            do {
                try await apiClient.deleteAgentSession(agentId: agent.id, sessionId: session.id)
                settings.setSessionPinned(session.id, isPinned: false)
                sessions.removeAll { $0.id == session.id }

                if selectedSessionId == session.id {
                    disconnectCurrentSession()
                    selectedSessionId = nil
                    settings.lastSessionId = nil
                    transcript.clear()
                    activeContextTitle = nil
                    activeProjectId = nil
                }

                showSessionStatus("Deleted \(displayTitle(for: session))")
            } catch {
                showSessionStatus("Could not delete \(displayTitle(for: session))")
            }
        }
    }


    public func toggleSessionPinned(_ session: ChatSessionSummary) {
        let nextPinned = !settings.isSessionPinned(session.id)
        settings.setSessionPinned(session.id, isPinned: nextPinned)
        sessions = sortSessions(sessions)
        showSessionStatus(nextPinned ? "Pinned \(displayTitle(for: session))" : "Unpinned \(displayTitle(for: session))")
    }

    public func copyDebugSessionLink(_ session: ChatSessionSummary) {
        copyDebugSessionFileLink(session)
    }

    public func copyDebugSessionFileLink(_ session: ChatSessionSummary) {
        let url = debugSessionFilePathURL(for: session)
        UIClipboard.setString(url.absoluteString)
        showSessionStatus("Copied session file debug link")
    }

    #if DEBUG
    public func downloadSession(_ session: ChatSessionSummary) {
        guard let agent = selectedAgent else { return }
        Task { @MainActor in
            do {
                let data = try await apiClient.fetchAgentSessionData(agentId: agent.id, sessionId: session.id)
                let fileURL = try saveDebugSessionData(data, session: session)
                showSessionStatus("Saved \(fileURL.lastPathComponent)")
            } catch {
                showSessionStatus("Could not save \(displayTitle(for: session))")
            }
        }
    }
    #endif

    public func applyNavigationRequest(_ request: ChatNavigationRequest?) {
        guard let request else { return }
        guard lastAppliedNavigationRequestId != request.id else { return }

        if agents.isEmpty {
            pendingNavigationRequest = request
            return
        }

        pendingNavigationRequest = nil
        lastAppliedNavigationRequestId = request.id
        dismissOverlays()

        switch request.context {
        case .blank:
            routeToBlankChat()
        case .agent:
            if let agent = agentForNavigation(request) {
                activateDraft(agent: agent, contextTitle: nil)
            }
        case .project(let projectId, let projectName, _):
            routeToContext(request, projectId: projectId, title: "Project: \(projectName)")
        case .task(let projectId, let projectName, let taskId, let taskTitle, _):
            routeToContext(
                request,
                projectId: projectId,
                title: "\(projectName) / \(taskTitle)",
                preferredSessionTitle: taskTitle,
                preferredTaskId: taskId
            )
        }
    }

    private func switchAgent(_ agent: APIAgentRecord) {
        disconnectCurrentSession()
        selectedAgent = agent
        selectedSessionId = nil
        transcript.clear()
        activeContextTitle = nil
        activeProjectId = nil
        settings.lastAgentId = agent.id
        settings.lastSessionId = nil
        Task { @MainActor in
            await loadSessions(for: agent)
        }
    }

    private func startNewSession() {
        guard let agent = selectedAgent else { return }
        disconnectCurrentSession()
        let contextTitle = activeContextTitle
        let projectId = activeProjectId
        transcript.clear()
        selectedSessionId = nil
        activeContextTitle = contextTitle
        activeProjectId = projectId
        Task { @MainActor in
            guard let summary = try? await apiClient.createAgentSession(
                agentId: agent.id,
                title: nil,
                projectId: projectId
            ) else { return }
            sessions.insert(summary, at: 0)
            selectedSessionId = summary.id
            settings.lastSessionId = summary.id
            connectToSession(agentId: agent.id, sessionId: summary.id)
        }
    }

    private func openSession(_ session: ChatSessionSummary) {
        let nextAgent = agents.first {
            $0.id.caseInsensitiveCompare(session.agentId) == .orderedSame
        } ?? selectedAgent

        if let nextAgent, selectedAgent?.id != nextAgent.id {
            selectedAgent = nextAgent
            settings.lastAgentId = nextAgent.id
        }

        selectSession(session.id, contextTitle: displayTitle(for: session), projectId: session.projectId)
    }

    private func selectSession(
        _ sessionId: String,
        contextTitle: String? = nil,
        projectId: String? = nil
    ) {
        guard let agent = selectedAgent else { return }
        let retainedContextTitle = contextTitle ?? activeContextTitle
        let retainedProjectId = projectId ?? activeProjectId
        disconnectCurrentSession()
        transcript.clear()
        selectedSessionId = sessionId
        activeContextTitle = retainedContextTitle
        activeProjectId = retainedProjectId
        settings.lastSessionId = sessionId
        connectToSession(agentId: agent.id, sessionId: sessionId)
    }

    private func routeToBlankChat() {
        let agent = selectedAgent ?? agents.first
        guard let agent else {
            selectedAgent = nil
            selectedSessionId = nil
            transcript.clear()
            activeContextTitle = nil
            activeProjectId = nil
            return
        }

        activateDraft(agent: agent, contextTitle: nil)
    }

    private func routeToContext(
        _ request: ChatNavigationRequest,
        projectId: String,
        title: String,
        preferredSessionTitle: String? = nil,
        preferredTaskId: String? = nil
    ) {
        let agent = agentForNavigation(request) ?? selectedAgent ?? agents.first
        guard let agent else {
            selectedAgent = nil
            selectedSessionId = nil
            transcript.clear()
            activeContextTitle = title
            activeProjectId = projectId
            return
        }

        activateProjectContext(
            agent: agent,
            projectId: projectId,
            contextTitle: title,
            preferredSessionTitle: preferredSessionTitle,
            preferredTaskId: preferredTaskId
        )
    }

    private func agentForNavigation(_ request: ChatNavigationRequest) -> APIAgentRecord? {
        guard let preferredAgentId = request.preferredAgentId else { return nil }
        return agents.first {
            $0.id.caseInsensitiveCompare(preferredAgentId) == .orderedSame
        }
    }

    private func activateDraft(agent: APIAgentRecord, contextTitle: String?) {
        disconnectCurrentSession()
        selectedAgent = agent
        selectedSessionId = nil
        transcript.clear()
        activeContextTitle = contextTitle
        activeProjectId = nil
        settings.lastAgentId = agent.id
        settings.lastSessionId = nil

        Task { @MainActor in
            await loadSessions(for: agent)
        }
    }

    private func activateProjectContext(
        agent: APIAgentRecord,
        projectId: String,
        contextTitle: String,
        preferredSessionTitle: String?,
        preferredTaskId: String?
    ) {
        disconnectCurrentSession()
        selectedAgent = agent
        selectedSessionId = nil
        transcript.clear()
        activeContextTitle = contextTitle
        activeProjectId = projectId
        settings.lastAgentId = agent.id
        settings.lastSessionId = nil

        Task { @MainActor in
            await loadSessions(for: agent, projectId: preferredTaskId == nil ? projectId : nil)
            guard !isStopped, selectedAgent?.id == agent.id,
                  activeProjectId == projectId,
                  selectedSessionId == nil else {
                return
            }

            guard let session = preferredSession(
                in: sessions,
                title: preferredSessionTitle,
                taskId: preferredTaskId,
                projectId: projectId,
                allowsFallback: preferredTaskId == nil
            ) else {
                guard let taskId = preferredTaskId else {
                    return
                }

                guard let summary = try? await apiClient.createAgentSession(
                    agentId: agent.id,
                    title: taskSessionTitle(for: taskId),
                    projectId: projectId
                ) else {
                    return
                }

                guard !isStopped, selectedAgent?.id == agent.id,
                      activeProjectId == projectId,
                      selectedSessionId == nil else {
                    return
                }

                sessions.insert(summary, at: 0)
                selectSession(summary.id, contextTitle: contextTitle, projectId: projectId)
                return
            }

            selectSession(session.id, contextTitle: contextTitle, projectId: projectId)
        }
    }

    private func disconnectCurrentSession() {
        let manager = socketManager
        streamTask?.cancel()
        streamTask = nil
        cancelPendingStreamingAssistantText()
        socketManager = nil
        if let manager {
            Task { await manager.disconnect() }
        }
    }

    private func connectToSession(agentId: String, sessionId: String) {
        guard !isStopped else { return }
        let manager = SessionSocketManager(baseURL: apiClient.baseURL, agentId: agentId, sessionId: sessionId)
        socketManager = manager

        streamTask = Task { @MainActor in
            defer {
                Task { await manager.disconnect() }
            }

            // Buffer events while REST history is loading so early response chunks are not lost.
            let stream = await manager.connect()
            let detail = try? await apiClient.fetchAgentSession(agentId: agentId, sessionId: sessionId)
            guard isCurrentSession(agentId: agentId, sessionId: sessionId) else { return }
            if let detail { transcript.hydrate(detail.messages) }

            for await update in stream {
                guard isCurrentSession(agentId: agentId, sessionId: sessionId) else { return }
                await handleStreamUpdate(update, agentId: agentId, sessionId: sessionId)
            }
        }
    }

    func handleStreamUpdate(
        _ update: ChatStreamUpdate,
        agentId: String,
        sessionId: String
    ) async {
        switch update.kind {
        case .sessionReady:
            guard transcript.isEmpty else { break }
            if let detail = try? await apiClient.fetchAgentSession(agentId: agentId, sessionId: sessionId) {
                guard isCurrentSession(agentId: agentId, sessionId: sessionId) else { return }
                transcript.hydrate(detail.messages)
            }
        case .sessionEvent, .sessionDelta:
            if update.kind == .sessionDelta, let text = update.messageText {
                scheduleStreamingAssistantText(text, sessionId: sessionId)
            } else if let msg = update.message {
                upsertMessage(msg, sessionId: sessionId)
            }
        case .sessionClosed, .sessionError:
            flushPendingStreamingAssistantText()
        case .heartbeat:
            break
        }
    }

    private func isCurrentSession(agentId: String, sessionId: String) -> Bool {
        !Task.isCancelled && !isStopped && selectedAgent?.id == agentId && selectedSessionId == sessionId
    }

    private func upsertMessage(_ message: ChatMessage, sessionId: String) {
        if message.role == .assistant {
            cancelPendingStreamingAssistantText(for: sessionId)
            transcript.removeAll { $0.id == streamingAssistantMessageId(for: sessionId) }
        } else if message.role == .user {
            transcript.removeAll { $0.id.hasPrefix("optimistic-user-") }
        }

        transcript.upsert(message)
    }

    private func scheduleStreamingAssistantText(_ text: String, sessionId: String) {
        guard !text.isEmpty else { return }
        if pendingStreamingSessionId != sessionId {
            cancelPendingStreamingAssistantText()
            pendingStreamingSessionId = sessionId
        }
        pendingStreamingAssistantText.append(text)

        guard streamingFlushTask == nil else {
            return
        }

        streamingFlushTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard !Task.isCancelled else { return }
            streamingFlushTask = nil
            flushPendingStreamingAssistantText()
        }
    }

    func flushPendingStreamingAssistantText() {
        guard let sessionId = pendingStreamingSessionId else { return }
        let text = pendingStreamingAssistantText
        cancelPendingStreamingAssistantText()
        transcript.appendAssistantDelta(text, id: streamingAssistantMessageId(for: sessionId))
    }

    private func cancelPendingStreamingAssistantText(for sessionId: String? = nil) {
        guard sessionId == nil || pendingStreamingSessionId == sessionId else {
            return
        }

        streamingFlushTask?.cancel()
        streamingFlushTask = nil
        pendingStreamingSessionId = nil
        pendingStreamingAssistantText = ""
    }

    private func streamingAssistantMessageId(for sessionId: String) -> String {
        "streaming-assistant-\(sessionId)"
    }

    private func displayTitle(for session: ChatSessionSummary) -> String {
        session.title.isEmpty ? "Chat" : session.title
    }

    private func taskSessionTitle(for taskId: String) -> String {
        "task-\(taskId)"
    }

    private func sortSessions(_ sessions: [ChatSessionSummary]) -> [ChatSessionSummary] {
        sessions.sorted { lhs, rhs in
            let lhsPinned = settings.isSessionPinned(lhs.id)
            let rhsPinned = settings.isSessionPinned(rhs.id)
            if lhsPinned != rhsPinned {
                return lhsPinned
            }
            return lhs.updatedAt > rhs.updatedAt
        }
    }

    private func debugSessionFilePathURL(for session: ChatSessionSummary) -> URL {
        var components = URLComponents(url: apiClient.baseURL, resolvingAgainstBaseURL: false)
            ?? URLComponents()
        let agentId = selectedAgent?.id ?? session.agentId
        components.path = "/v1/debug/session-file-path/\(Self.urlPathEscape(agentId))/\(Self.urlPathEscape(session.id))"
        components.queryItems = nil
        return components.url ?? apiClient.baseURL
    }

    private static func urlPathEscape(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? value
    }

    private func preferredSession(
        in sessions: [ChatSessionSummary],
        title: String?,
        taskId: String? = nil,
        projectId: String? = nil,
        allowsFallback: Bool = true
    ) -> ChatSessionSummary? {
        let candidates = sessions
            .filter { $0.kind != "heartbeat" }
            .sorted { $0.updatedAt > $1.updatedAt }

        if let taskId = taskId?.trimmingCharacters(in: .whitespacesAndNewlines), !taskId.isEmpty {
            var normalizedTaskTitles = [taskSessionTitle(for: taskId)]
            if let projectId = projectId?.trimmingCharacters(in: .whitespacesAndNewlines), !projectId.isEmpty {
                normalizedTaskTitles.append("task-comment:\(projectId):\(taskId)")
            }
            normalizedTaskTitles = normalizedTaskTitles.map { $0.lowercased() }

            if let taskSession = candidates.first(where: { session in
                normalizedTaskTitles.contains(session.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
            }) {
                return taskSession
            }
        }

        guard let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
            return allowsFallback ? candidates.first : nil
        }

        let normalizedTitle = title.lowercased()
        let titleMatch = candidates.first {
            let sessionTitle = $0.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return sessionTitle == normalizedTitle || sessionTitle.contains(normalizedTitle)
        }

        return titleMatch ?? (allowsFallback ? candidates.first : nil)
    }

    private func showSessionStatus(_ status: String) {
        sessionStatusTask?.cancel()
        sessionActionStatus = status
        sessionStatusTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if !Task.isCancelled {
                sessionActionStatus = nil
            }
        }
    }

    #if DEBUG
    private func saveDebugSessionData(_ data: Data, session: ChatSessionSummary) throws -> URL {
        let fileManager = FileManager.default
        let fileName = "sloppy-session-\(safeFileName(displayTitle(for: session)))-\(session.id).json"
        let searchDirectories: [FileManager.SearchPathDirectory] = [
            .downloadsDirectory,
            .documentDirectory,
        ]

        var lastError: Error?
        for directory in searchDirectories {
            do {
                let directoryURL = try fileManager.url(
                    for: directory,
                    in: .userDomainMask,
                    appropriateFor: nil,
                    create: true
                )
                let fileURL = directoryURL.appendingPathComponent(fileName)
                try data.write(to: fileURL, options: .atomic)
                return fileURL
            } catch {
                lastError = error
            }
        }

        throw lastError ?? CocoaError(.fileWriteUnknown)
    }

    private func safeFileName(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let sanitizedScalars = value.unicodeScalars.map { scalar in
            allowed.contains(scalar) ? Character(scalar) : "-"
        }
        let collapsed = String(sanitizedScalars)
            .split(separator: "-", omittingEmptySubsequences: true)
            .joined(separator: "-")
        return collapsed.isEmpty ? "chat" : String(collapsed.prefix(48))
    }
    #endif

    public func sendMessage(content: String) {
        guard let agent = selectedAgent, !isSending else { return }
        isSending = true
        sendError = nil
        let initialSessionID = selectedSessionId
        let projectID = activeProjectId
        Task { @MainActor in
            defer { isSending = false }
            do {
                let sessionID: String
                if let initialSessionID { sessionID = initialSessionID }
                else {
                    let summary = try await apiClient.createAgentSession(agentId: agent.id, title: nil, projectId: projectID)
                    guard selectedAgent?.id == agent.id, activeProjectId == projectID, selectedSessionId == nil else { return }
                    sessions.insert(summary, at: 0)
                    selectedSessionId = summary.id
                    settings.lastSessionId = summary.id
                    sessionID = summary.id
                    connectToSession(agentId: agent.id, sessionId: summary.id)
                }
                try await postMessage(content: content, agentId: agent.id, sessionId: sessionID)
            } catch {
                sendError = error.localizedDescription
                if composerDraft.text.isEmpty { composerDraft.text = content }
            }
        }
    }

    private func postMessage(content: String, agentId: String, sessionId: String) async throws {
        let optimistic = ChatMessage(
            id: "optimistic-user-\(UUID().uuidString)",
            role: .user,
            segments: [ChatMessageSegment(kind: .text, text: content)]
        )
        transcript.append(optimistic)
        do {
            _ = try await apiClient.postSessionMessage(agentId: agentId, sessionId: sessionId, content: content)
        } catch {
            transcript.removeAll { $0.id == optimistic.id }
            throw error
        }
    }
}
