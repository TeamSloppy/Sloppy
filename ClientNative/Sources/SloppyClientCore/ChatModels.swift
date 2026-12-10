import Foundation

public enum ChatStreamUpdateKind: String, Codable, Sendable {
    case sessionReady = "session_ready"
    case sessionEvent = "session_event"
    case sessionDelta = "session_delta"
    case heartbeat
    case sessionClosed = "session_closed"
    case sessionError = "session_error"
}

public enum ChatMessageRole: String, Codable, Sendable {
    case user
    case assistant
    case system
}

public enum ChatMessageSegmentKind: String, Codable, Sendable {
    case text
    case thinking
    case attachment
    case toolCall = "tool_call"
    case toolResult = "tool_result"
    case status
    case buildProgress = "build_progress"
}

public struct ChatAttachment: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var mimeType: String
    public var sizeBytes: Int
    public var relativePath: String?
    /// Optimistic-only bytes. Not serialized into history or the disk cache.
    public var previewData: Data? = nil

    private enum CodingKeys: String, CodingKey {
        case id, name, mimeType, sizeBytes, relativePath
    }

    public init(
        id: String,
        name: String,
        mimeType: String,
        sizeBytes: Int,
        relativePath: String? = nil,
        previewData: Data? = nil
    ) {
        self.id = id
        self.name = name
        self.mimeType = mimeType
        self.sizeBytes = sizeBytes
        self.relativePath = relativePath
        self.previewData = previewData
    }
}

public enum ChatBuildProgressStatus: String, Codable, Sendable, Equatable, CaseIterable {
    case pending
    case inProgress = "in_progress"
    case done
    case blocked
    case skipped
}

public struct ChatBuildProgressItem: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var status: ChatBuildProgressStatus
    public var definitionOfDone: String
    public var details: String?

    public init(
        id: String,
        title: String,
        status: ChatBuildProgressStatus,
        definitionOfDone: String,
        details: String? = nil
    ) {
        self.id = id
        self.title = title
        self.status = status
        self.definitionOfDone = definitionOfDone
        self.details = details
    }
}

public struct ChatBuildProgress: Codable, Sendable, Equatable {
    public var title: String
    public var items: [ChatBuildProgressItem]
    public var createdAt: Date

    public init(
        title: String,
        items: [ChatBuildProgressItem],
        createdAt: Date = Date()
    ) {
        self.title = title
        self.items = items
        self.createdAt = createdAt
    }

    public var currentStepNumber: Int {
        if let index = items.firstIndex(where: { $0.status == .inProgress }) {
            return index + 1
        }
        if let index = items.firstIndex(where: { $0.status == .blocked }) {
            return index + 1
        }
        if let index = items.firstIndex(where: { $0.status == .pending }) {
            return index + 1
        }
        return items.count
    }

    fileprivate var timelineMessage: ChatMessage {
        ChatMessage(
            id: "build-progress-current",
            role: .system,
            segments: [ChatMessageSegment(kind: .buildProgress, buildProgress: self)],
            createdAt: createdAt
        )
    }
}

public struct ChatMessageSegment: Codable, Sendable, Equatable {
    public var kind: ChatMessageSegmentKind
    public var text: String?
    public var title: String?
    public var status: String?
    public var startedAt: Date?
    public var finishedAt: Date?
    public var metadata: [String: String]?
    public var buildProgress: ChatBuildProgress?
    public var attachment: ChatAttachment?

    public init(
        kind: ChatMessageSegmentKind,
        text: String? = nil,
        title: String? = nil,
        status: String? = nil,
        startedAt: Date? = nil,
        finishedAt: Date? = nil,
        metadata: [String: String]? = nil,
        buildProgress: ChatBuildProgress? = nil,
        attachment: ChatAttachment? = nil
    ) {
        self.kind = kind
        self.text = text
        self.title = title
        self.status = status
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.metadata = metadata
        self.buildProgress = buildProgress
        self.attachment = attachment
    }
}

public struct ChatMessage: Codable, Sendable, Equatable, Identifiable {
    public var longChatTask: LongChatTaskEvent?
    public var turnDiff: ChatTurnDiff?
    public var workerSession: ChatSubSessionEvent?
    public var id: String
    public var role: ChatMessageRole
    public var segments: [ChatMessageSegment]
    public var createdAt: Date
    public var peerOrigin: ChatSessionPeerOrigin?
    public var sessionReferences: [ChatSessionReference]?

    public var inputRequestId: String?
    public var inputExchange: ChatInputExchange?

    public var textContent: String {
        segments.filter { $0.kind == .text }.compactMap { $0.text }.joined()
    }

    public init(
        id: String = UUID().uuidString,
        role: ChatMessageRole,
        segments: [ChatMessageSegment],
        createdAt: Date = Date(),
        peerOrigin: ChatSessionPeerOrigin? = nil,
        sessionReferences: [ChatSessionReference]? = nil
    ) {
        self.id = id
        self.role = role
        self.segments = segments
        self.createdAt = createdAt
        self.peerOrigin = peerOrigin
        self.sessionReferences = sessionReferences
    }
}

public struct ChatPlanInputOption: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var label: String
    public var description: String?

    public init(id: String, label: String, description: String? = nil) {
        self.id = id
        self.label = label
        self.description = description
    }
}

public struct ChatPlanInputQuestion: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var header: String?
    public var question: String
    public var options: [ChatPlanInputOption]
    public var allowCustomAnswer: Bool

    public init(
        id: String,
        header: String? = nil,
        question: String,
        options: [ChatPlanInputOption],
        allowCustomAnswer: Bool = true
    ) {
        self.id = id
        self.header = header
        self.question = question
        self.options = options
        self.allowCustomAnswer = allowCustomAnswer
    }

    private enum CodingKeys: String, CodingKey {
        case id, header, question, options, allowCustomAnswer
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        header = try container.decodeIfPresent(String.self, forKey: .header)
        question = try container.decode(String.self, forKey: .question)
        options = try container.decode([ChatPlanInputOption].self, forKey: .options)
        allowCustomAnswer = try container.decodeIfPresent(Bool.self, forKey: .allowCustomAnswer) ?? true
    }
}

public struct ChatPlanInputRequest: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var mode: String
    public var title: String?
    public var questions: [ChatPlanInputQuestion]
    public var createdAt: Date

    public init(
        id: String,
        mode: String = "plan",
        title: String? = nil,
        questions: [ChatPlanInputQuestion],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.mode = mode
        self.title = title
        self.questions = questions
        self.createdAt = createdAt
    }
}

public enum ChatPlanInputResponseStatus: String, Codable, Sendable, Equatable {
    case answered
    case cancelled
}

public struct ChatPlanInputAnswer: Codable, Sendable, Equatable {
    public var questionId: String
    public var selectedOptionId: String?
    public var customAnswer: String?

    public init(
        questionId: String,
        selectedOptionId: String? = nil,
        customAnswer: String? = nil
    ) {
        self.questionId = questionId
        self.selectedOptionId = selectedOptionId
        self.customAnswer = customAnswer
    }
}

public struct ChatPlanInputAnswerRequest: Codable, Sendable, Equatable {
    public var status: ChatPlanInputResponseStatus
    public var answers: [ChatPlanInputAnswer]
    public var userId: String

    public init(
        status: ChatPlanInputResponseStatus = .answered,
        answers: [ChatPlanInputAnswer],
        userId: String = "apple-client"
    ) {
        self.status = status
        self.answers = answers
        self.userId = userId
    }
}

public struct ChatPlanInputResponse: Codable, Sendable, Equatable {
    public var requestId: String
    public var status: ChatPlanInputResponseStatus
    public var answers: [ChatPlanInputAnswer]
    public var userId: String
    public var autoApproved: Bool?

    public init(
        requestId: String,
        status: ChatPlanInputResponseStatus,
        answers: [ChatPlanInputAnswer],
        userId: String,
        autoApproved: Bool? = nil
    ) {
        self.requestId = requestId
        self.status = status
        self.answers = answers
        self.userId = userId
        self.autoApproved = autoApproved
    }
}

/// A single transcript row anchored to its request, even after the answer arrives.
public struct ChatInputExchange: Codable, Sendable, Equatable {
    public struct Answer: Identifiable, Equatable {
        public let id: String
        public let title: String
        public let value: String
    }

    public var request: ChatPlanInputRequest
    public var response: ChatPlanInputResponse?

    public init(request: ChatPlanInputRequest, response: ChatPlanInputResponse? = nil) {
        self.request = request
        self.response = response
    }

    public static func messageID(for requestID: String) -> String { "input-request:\(requestID)" }

    public func message(at date: Date) -> ChatMessage {
        var message = ChatMessage(id: Self.messageID(for: request.id), role: .assistant, segments: [], createdAt: date)
        message.inputExchange = self
        return message
    }

    public var answers: [Answer] {
        guard response?.status == .answered, let response else { return [] }
        return request.questions.compactMap { question in
            guard let answer = response.answers.first(where: { $0.questionId == question.id }),
                  let value = answer.customAnswer ?? question.options.first(where: { $0.id == answer.selectedOptionId })?.label
            else { return nil }
            return Answer(id: question.id, title: question.question, value: value)
        }
    }
}

public struct ChatSessionSummary: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var agentId: String
    public var title: String
    public var messageCount: Int
    public var updatedAt: Date
    public var kind: String
    public var isWorker: Bool {
        kind == "worker" || kind == "long_chat_worker"
    }
    public var projectId: String?
    public var taskId: String?
    public var workspaceId: String?
    public var workspaceIds: [String]?
    public var sourceInstanceID: String?
    public var parentSessionId: String?

    public init(
        id: String,
        agentId: String,
        title: String,
        messageCount: Int = 0,
        updatedAt: Date = Date(),
        kind: String = "chat",
        projectId: String? = nil,
        taskId: String? = nil,
        workspaceId: String? = nil,
        workspaceIds: [String]? = nil,
        sourceInstanceID: String? = nil,
        parentSessionId: String? = nil
    ) {
        self.id = id
        self.agentId = agentId
        self.title = title
        self.messageCount = messageCount
        self.updatedAt = updatedAt
        self.kind = kind
        self.projectId = projectId
        self.taskId = taskId
        self.workspaceId = workspaceId
        self.workspaceIds = workspaceIds
        self.sourceInstanceID = sourceInstanceID
        self.parentSessionId = parentSessionId
    }

    public var linkedWorkspaceIds: [String] {
        var seen = Set<String>()
        return ([workspaceId].compactMap { $0 } + (workspaceIds ?? [])).filter { seen.insert($0).inserted }
    }

    /// Presents the conversation name without rewriting persisted or user-defined titles.
    public var displayTitle: String {
        if kind == "long_chat", title.isEmpty || title.caseInsensitiveCompare("Long chat") == .orderedSame {
            return "Conversation"
        }
        return title
    }

    public var storageID: String {
        guard let sourceInstanceID else { return id }
        return InstanceScopedID(instanceID: sourceInstanceID, localID: id).description
    }

    public func project(
        in projects: [APIProjectRecord],
        defaultSourceInstanceID: String? = nil
    ) -> APIProjectRecord? {
        guard let projectId else { return nil }
        let sessionInstanceID = sourceInstanceID ?? defaultSourceInstanceID
        return projects.first { project in
            project.id == projectId
                && (project.sourceInstanceID ?? defaultSourceInstanceID) == sessionInstanceID
        }
    }
}

public enum ChatSessionCatalog {
    public static func merge(_ batches: [[ChatSessionSummary]]) -> [ChatSessionSummary] {
        var sessionsByID: [InstanceScopedID: ChatSessionSummary] = [:]

        for session in batches.joined() where session.kind != "heartbeat" {
            let key = InstanceScopedID(
                instanceID: session.sourceInstanceID ?? "direct",
                localID: session.id
            )
            guard let existing = sessionsByID[key] else {
                sessionsByID[key] = session
                continue
            }
            if session.updatedAt > existing.updatedAt {
                sessionsByID[key] = session
            }
        }

        return sessionsByID.values.sorted { $0.updatedAt > $1.updatedAt }
    }

    public static func mergeAggregated(
        existing: [ChatSessionSummary],
        incoming: [ChatSessionSummary]
    ) -> [ChatSessionSummary] {
        let scopedIncomingIDs = Set(
            incoming.compactMap { session in
                session.sourceInstanceID == nil ? nil : session.id
            }
        )
        let retainedExisting = existing.filter { session in
            session.sourceInstanceID != nil || !scopedIncomingIDs.contains(session.id)
        }
        return merge([retainedExisting, incoming])
    }
}

public struct ChatSessionHistoryPage: Codable, Sendable, Equatable {
    public var nextBefore: String?
    public var hasMore: Bool

    public init(nextBefore: String?, hasMore: Bool) {
        self.nextBefore = nextBefore
        self.hasMore = hasMore
    }
}

public struct ChatSessionDetail: Decodable, Sendable {
    public var summary: ChatSessionSummary
    public var events: [ChatEventEnvelope]
    private var directMessages: [ChatMessage]
    var cachedInputRows: [ChatMessage]?
    public var historyPage: ChatSessionHistoryPage?
    public var stateEvents: [ChatEventEnvelope]?

    public var messages: [ChatMessage] {
        let latestProgressEventID = events.last(where: { $0.buildProgress != nil })?.id
        var latestTaskEvents: [String: ChatEventEnvelope] = [:]
        for event in events + (stateEvents ?? []) {
            if let task = event.longChatTask { latestTaskEvents[task.task.id] = event }
        }
        var emittedTasks = Set<String>()
        let eventMessages = events.compactMap { event -> ChatMessage? in
            if event.buildProgress != nil, event.id != latestProgressEventID {
                return nil
            }
            if let task = event.longChatTask {
                guard emittedTasks.insert(task.task.id).inserted else { return nil }
                return latestTaskEvents[task.task.id]?.message
            }
            return event.message
        }

        guard !directMessages.isEmpty else { return eventMessages }
        guard let progress = eventMessages.last(where: { $0.id == "build-progress-current" }) else {
            return directMessages
        }
        return (directMessages.filter { $0.id != progress.id } + [progress]).sorted { $0.createdAt < $1.createdAt }
    }

    public var transcriptMessages: [ChatMessage] {
        let messages = messages.filter { $0.inputRequestId == nil }
        let inputRows = inputTranscriptRows
        guard !inputRows.isEmpty else { return messages }
        return (messages + inputRows).sorted { $0.createdAt < $1.createdAt }
    }

    var inputTranscriptRows: [ChatMessage] {
        if let cachedInputRows { return cachedInputRows }
        let inputEvents = events + (stateEvents ?? [])
        var responses: [String: ChatPlanInputResponse] = [:]
        for event in inputEvents {
            if let response = event.inputResponse { responses[response.requestId] = response }
        }
        var requestIDs = Set<String>()
        return events.compactMap { event in
            guard let request = event.inputRequest, requestIDs.insert(request.id).inserted else { return nil }
            return ChatInputExchange(request: request, response: responses[request.id]).message(at: event.createdAt)
        }
    }

    public var latestRunStatus: ChatRunStatusEvent? {
        (stateEvents ?? events).reversed().compactMap(\.runStatus).first
    }

    public var pendingInputRequest: ChatPlanInputRequest? {
        let controlEvents = stateEvents ?? events
        let answeredRequestIDs = Set(controlEvents.compactMap(\.inputResponse?.requestId))
        return controlEvents.reversed().compactMap(\.inputRequest).first {
            !answeredRequestIDs.contains($0.id)
        }
    }

    public var planArtifactPresentations: [ChatPlanArtifactPresentation] {
        events.compactMap { event in
            event.planArtifact.map {
                ChatPlanArtifactPresentation(eventID: event.id, artifact: $0.artifact)
            }
        }
    }

    public init(
        summary: ChatSessionSummary, events: [ChatEventEnvelope] = [], messages: [ChatMessage] = [],
        historyPage: ChatSessionHistoryPage? = nil, stateEvents: [ChatEventEnvelope]? = nil
    ) {
        self.summary = summary
        self.events = events
        self.directMessages = messages
        self.historyPage = historyPage
        self.stateEvents = stateEvents
    }

    private enum CodingKeys: String, CodingKey {
        case summary, events, messages, historyPage, stateEvents, cachedInputRows
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        summary = try container.decode(ChatSessionSummary.self, forKey: .summary)
        events = try container.decodeIfPresent([ChatEventEnvelope].self, forKey: .events) ?? []
        directMessages = try container.decodeIfPresent([ChatMessage].self, forKey: .messages) ?? []
        cachedInputRows = try container.decodeIfPresent([ChatMessage].self, forKey: .cachedInputRows)
        historyPage = try container.decodeIfPresent(ChatSessionHistoryPage.self, forKey: .historyPage)
        stateEvents = try container.decodeIfPresent([ChatEventEnvelope].self, forKey: .stateEvents)
    }
}

public struct ChatModelOption: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var capabilities: [String]
    public var contextWindow: String?

    public init(
        id: String,
        title: String? = nil,
        capabilities: [String] = [],
        contextWindow: String? = nil
    ) {
        self.id = id
        if let title, !title.isEmpty {
            self.title = title
        } else {
            self.title = id
        }
        self.capabilities = capabilities
        self.contextWindow = contextWindow
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, capabilities, contextWindow
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        let decodedTitle = try container.decodeIfPresent(String.self, forKey: .title)
        if let decodedTitle, !decodedTitle.isEmpty {
            title = decodedTitle
        } else {
            title = id
        }
        capabilities = try container.decodeIfPresent([String].self, forKey: .capabilities) ?? []

        if let context = try? container.decodeIfPresent(String.self, forKey: .contextWindow) {
            contextWindow = context
        } else if let context = try? container.decodeIfPresent(Int.self, forKey: .contextWindow) {
            contextWindow = String(context)
        } else {
            contextWindow = nil
        }
    }

    public var supportsReasoningEffort: Bool {
        capabilities.contains { $0.caseInsensitiveCompare("reasoning") == .orderedSame }
    }

    public var contextWindowTokens: Int? {
        guard let contextWindow else { return nil }

        let normalized = contextWindow
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: ",", with: "")
        guard !normalized.isEmpty else { return nil }

        let multiplier: Double
        let numericText: Substring
        switch normalized.last {
        case "K":
            multiplier = 1_000
            numericText = normalized.dropLast()
        case "M":
            multiplier = 1_000_000
            numericText = normalized.dropLast()
        case "B":
            multiplier = 1_000_000_000
            numericText = normalized.dropLast()
        default:
            multiplier = 1
            numericText = Substring(normalized)
        }

        guard let value = Double(numericText), value.isFinite, value > 0 else { return nil }
        let tokens = value * multiplier
        guard tokens <= Double(Int.max) else { return nil }
        return Int(tokens)
    }
}

public enum ChatModelSelection {
    // Keep the persisted identifier compatible with existing chat selections.
    public static let automaticJEVId = "auto:jev"

    public static var automaticJEVOption: ChatModelOption {
        ChatModelOption(
            id: automaticJEVId,
            title: "Auto",
            capabilities: []
        )
    }

    public static func requestOverride(for selectedModelId: String) -> String? {
        let normalized = selectedModelId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty, normalized != automaticJEVId else {
            return nil
        }
        return normalized
    }
}

public enum ChatRunStatusPresentation {
    public static func label(
        status: ChatRunStatusEvent?,
        isStopping: Bool,
        isSending: Bool,
        isAutomaticModelSelection: Bool,
        availableModels: [ChatModelOption]
    ) -> String {
        if isStopping {
            return "Stopping"
        }

        let normalizedLabel = status?.label.trimmingCharacters(in: .whitespacesAndNewlines)
        let base: String
        if let normalizedLabel, !normalizedLabel.isEmpty {
            base = normalizedLabel
        } else {
            base = isSending ? "Processing" : "Thinking"
        }
        guard isAutomaticModelSelection,
              let modelID = status?.selectedModel?.trimmingCharacters(in: .whitespacesAndNewlines),
              !modelID.isEmpty else {
            return base
        }

        let title = availableModels.first(where: { $0.id == modelID })?.title ?? modelID
        return "\(base) · \(title)"
    }
}

public struct ChatContextUsage: Sendable, Equatable {
    public var usedTokens: Int
    public var limitTokens: Int
    public var semanticDecisionUsage: ChatSemanticDecisionUsage?
    public var compactionThresholdTokens: Int?

    public init(
        usedTokens: Int,
        limitTokens: Int,
        semanticDecisionUsage: ChatSemanticDecisionUsage? = nil,
        compactionThresholdTokens: Int? = nil
    ) {
        self.usedTokens = max(0, usedTokens)
        self.limitTokens = max(1, limitTokens)
        self.semanticDecisionUsage = semanticDecisionUsage
        self.compactionThresholdTokens = compactionThresholdTokens
    }

    public var fraction: Double {
        min(1, Double(usedTokens) / Double(limitTokens))
    }

    public var percentage: Int {
        Int((fraction * 100).rounded())
    }
}

public struct ChatSemanticDecisionUsage: Codable, Sendable, Equatable {
    public var requestCount: Int
    public var inputTokens: Int
    public var outputTokens: Int
    public var totalCostUSD: Double
    public var estimatedCostUSD: Double

    public init(
        requestCount: Int = 0,
        inputTokens: Int = 0,
        outputTokens: Int = 0,
        totalCostUSD: Double = 0,
        estimatedCostUSD: Double = 0
    ) {
        self.requestCount = max(0, requestCount)
        self.inputTokens = max(0, inputTokens)
        self.outputTokens = max(0, outputTokens)
        self.totalCostUSD = max(0, totalCostUSD)
        self.estimatedCostUSD = max(0, estimatedCostUSD)
    }

    public var includesEstimatedCost: Bool {
        estimatedCostUSD > 0
    }
}

public struct ChatTokenUsageResponse: Codable, Sendable, Equatable {
    public struct ContextUsage: Codable, Sendable, Equatable {
        public var inputTokens: Int
        public var inputBudgetTokens: Int
        public var compactionThresholdTokens: Int?
    }

    public var semanticDecisionUsage: ChatSemanticDecisionUsage?
    public var contextUsage: ContextUsage?

    public init(semanticDecisionUsage: ChatSemanticDecisionUsage? = nil, contextUsage: ContextUsage? = nil) {
        self.semanticDecisionUsage = semanticDecisionUsage
        self.contextUsage = contextUsage
    }
}

public enum ChatReasoningEffort: String, CaseIterable, Codable, Sendable, Equatable, Identifiable {
    case `default`
    case low
    case medium
    case high
    case xhigh
    case max

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .default: "Default"
        case .low: "Light"
        case .medium: "Medium"
        case .high: "High"
        case .xhigh: "Extra high"
        case .max: "Max"
        }
    }

    public var payloadValue: String? {
        self == .default ? nil : rawValue
    }
}

public struct ChatPlanArtifactRecord: Codable, Sendable, Equatable {
    public var projectId: String
    public var projectName: String
    public var agentId: String
    public var sessionId: String
    public var messageEventId: String
    public var planName: String
    public var createdAt: Date
    public var storageKind: String
    public var markdownPath: String
    public var webUrl: String
}

public struct ChatPlanArtifactEvent: Codable, Sendable, Equatable {
    public var artifact: ChatPlanArtifactRecord
}

public struct ChatPlanArtifactPresentation: Sendable, Equatable {
    public var eventID: String
    public var artifact: ChatPlanArtifactRecord

    public init(eventID: String, artifact: ChatPlanArtifactRecord) {
        self.eventID = eventID
        self.artifact = artifact
    }
}

public struct ChatSubSessionEvent: Codable, Sendable, Equatable {
    public var childSessionId: String
    public var title: String

    public init(childSessionId: String, title: String) {
        self.childSessionId = childSessionId
        self.title = title
    }
}

public struct ChatEventEnvelope: Decodable, Sendable {
    public var id: String
    public var type: String
    public var createdAt: Date
    public var message: ChatMessage?
    public var buildProgress: ChatBuildProgress?
    public var runStatus: ChatRunStatusEvent?
    public var inputRequest: ChatPlanInputRequest?
    public var inputResponse: ChatPlanInputResponse?
    public var planArtifact: ChatPlanArtifactEvent?
    public var subSession: ChatSubSessionEvent?
    public var longChatTask: LongChatTaskEvent?

    public private(set) var delegatedTaskFinishStatus: LongChatTaskStatus?

    private enum CodingKeys: String, CodingKey {
        case id, type, createdAt, message, buildProgress, runStatus, toolCall, toolResult
        case inputRequest, inputResponse, planArtifact, subSession, longChatTask, event
    }

    private struct EmbeddedEvent: Decodable {
        var createdAt: Date?
        var message: ChatMessage?
        var buildProgress: ChatBuildProgress?
        var runStatus: ChatRunStatusEvent?
        var toolCall: ChatToolCallPayload?
        var toolResult: ChatToolResultPayload?
        var inputRequest: ChatPlanInputRequest?
        var inputResponse: ChatPlanInputResponse?
        var planArtifact: ChatPlanArtifactEvent?
        var subSession: ChatSubSessionEvent?
        var longChatTask: LongChatTaskEvent?
    }

    public init(
        id: String,
        type: String,
        createdAt: Date = Date(),
        message: ChatMessage? = nil,
        buildProgress: ChatBuildProgress? = nil,
        runStatus: ChatRunStatusEvent? = nil,
        inputRequest: ChatPlanInputRequest? = nil,
        inputResponse: ChatPlanInputResponse? = nil,
        planArtifact: ChatPlanArtifactEvent? = nil,
        subSession: ChatSubSessionEvent? = nil,
        longChatTask: LongChatTaskEvent? = nil
    ) {
        self.id = id
        self.type = type
        self.createdAt = createdAt
        self.buildProgress = buildProgress
        self.runStatus = runStatus
        self.inputRequest = inputRequest
        self.inputResponse = inputResponse
        self.planArtifact = planArtifact
        self.subSession = subSession
        self.longChatTask = longChatTask
        self.message = message ?? buildProgress?.timelineMessage
            ?? runStatus?.diffTimelineMessage(eventID: id, createdAt: createdAt)
        if self.message == nil, let subSession {
            var card = ChatMessage(id: "worker-session-\(subSession.childSessionId)", role: .system,
                segments: [.init(kind: .text, text: subSession.title)], createdAt: createdAt)
            card.workerSession = subSession
            self.message = card
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        type = try container.decode(String.self, forKey: .type)

        // REST session history stores chat messages on the event itself:
        // { "type": "message", "message": { ... } }
        // Some streamed/debug payloads wrap the same value under `event.message`.
        // Support both so opening an existing session can hydrate the transcript.
        let embeddedEvent = try container.decodeIfPresent(EmbeddedEvent.self, forKey: .event)
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt)
            ?? embeddedEvent?.createdAt
            ?? Date()
        buildProgress = try container.decodeIfPresent(ChatBuildProgress.self, forKey: .buildProgress)
            ?? embeddedEvent?.buildProgress
        runStatus = try container.decodeIfPresent(ChatRunStatusEvent.self, forKey: .runStatus)
            ?? embeddedEvent?.runStatus
        inputRequest = try container.decodeIfPresent(ChatPlanInputRequest.self, forKey: .inputRequest)
            ?? embeddedEvent?.inputRequest
        inputResponse = try container.decodeIfPresent(ChatPlanInputResponse.self, forKey: .inputResponse)
            ?? embeddedEvent?.inputResponse
        planArtifact = try container.decodeIfPresent(ChatPlanArtifactEvent.self, forKey: .planArtifact)
            ?? embeddedEvent?.planArtifact
        subSession = try container.decodeIfPresent(ChatSubSessionEvent.self, forKey: .subSession)
            ?? embeddedEvent?.subSession
        longChatTask = try container.decodeIfPresent(LongChatTaskEvent.self, forKey: .longChatTask) ?? embeddedEvent?.longChatTask
        let toolCall = try container.decodeIfPresent(ChatToolCallPayload.self, forKey: .toolCall)
            ?? embeddedEvent?.toolCall
        let toolResult = try container.decodeIfPresent(ChatToolResultPayload.self, forKey: .toolResult)
            ?? embeddedEvent?.toolResult
        delegatedTaskFinishStatus = toolResult?.delegatedTaskFinishStatus
        message = try container.decodeIfPresent(ChatMessage.self, forKey: .message)
            ?? embeddedEvent?.message
            ?? buildProgress?.timelineMessage
            ?? toolCall?.timelineMessage(id: id, createdAt: createdAt)
            ?? toolResult?.timelineMessage(id: id, createdAt: createdAt)
            ?? runStatus?.diffTimelineMessage(eventID: id, createdAt: createdAt)
        if let longChatTask {
            var card = ChatMessage(id: "long-chat-task-\(longChatTask.task.id)", role: .system,
                                   segments: [.init(kind: .text, text: longChatTask.task.title)], createdAt: longChatTask.task.attempts.first?.createdAt ?? createdAt)
            card.longChatTask = longChatTask
            message = card
        }
        if message == nil, let subSession {
            var card = ChatMessage(id: "worker-session-\(subSession.childSessionId)", role: .system,
                segments: [.init(kind: .text, text: subSession.title)], createdAt: createdAt)
            card.workerSession = subSession
            message = card
        }

    }
}

public enum ChatStreamEventType: String, Codable, Sendable {
    case subSession = "sub_session"
    case longChatTask = "long_chat_task"
    case inputResponse = "input_response"
    case message
    case runStatus = "run_status"
    case inputRequest = "input_request"
    case buildProgress = "build_progress"
    case planArtifact = "plan_artifact"
    case toolCall = "tool_call"
    case toolResult = "tool_result"
}

public enum ChatRunStage: String, Codable, Sendable {
    case thinking
    case searching
    case responding
    case paused
    case done
    case interrupted

    public var isWorking: Bool {
        switch self {
        case .thinking, .searching, .responding:
            true
        case .paused, .done, .interrupted:
            false
        }
    }
}

public struct ChatSessionStatus: Decodable, Sendable {
    public let runStage: ChatRunStage?
    public let runStatusEventId: String?
    public let hasPendingInputRequest: Bool
}

public struct ChatRunStatusEvent: Codable, Sendable, Equatable {
    public struct Diagnostics: Codable, Sendable, Equatable {
        public let turnExitReason: String?
    }

    public var id: String?
    public var stage: ChatRunStage
    public var label: String
    public var details: String?
    public var expandedText: String?
    public var tokenUsage: ChatTokenUsage?
    public var selectedModel: String?
    public var createdAt: Date?
    public var diagnostics: Diagnostics?
    public var turnDiff: ChatTurnDiff?

    public init(
        stage: ChatRunStage,
        label: String,
        details: String? = nil,
        expandedText: String? = nil,
        tokenUsage: ChatTokenUsage? = nil,
        selectedModel: String? = nil,
        createdAt: Date? = nil,
        id: String? = nil,
        turnDiff: ChatTurnDiff? = nil
    ) {
        self.id = id
        self.turnDiff = turnDiff
        self.stage = stage
        self.label = label
        self.details = details
        self.expandedText = expandedText
        self.tokenUsage = tokenUsage
        self.selectedModel = selectedModel
        self.createdAt = createdAt
    }
}

public struct ChatTokenUsage: Codable, Sendable, Equatable {
    public var prompt: Int
    public var completion: Int
    public var cachedInput: Int
    public var cacheCreationInput: Int
    public var reasoning: Int

    public init(
        prompt: Int,
        completion: Int,
        cachedInput: Int = 0,
        cacheCreationInput: Int = 0,
        reasoning: Int = 0
    ) {
        self.prompt = prompt
        self.completion = completion
        self.cachedInput = cachedInput
        self.cacheCreationInput = cacheCreationInput
        self.reasoning = reasoning
    }

    public var total: Int {
        max(0, prompt) + max(0, completion)
    }

    private enum CodingKeys: String, CodingKey {
        case prompt
        case completion
        case cachedInput
        case cacheCreationInput
        case reasoning
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        prompt = try container.decode(Int.self, forKey: .prompt)
        completion = try container.decode(Int.self, forKey: .completion)
        cachedInput = try container.decodeIfPresent(Int.self, forKey: .cachedInput) ?? 0
        cacheCreationInput = try container.decodeIfPresent(Int.self, forKey: .cacheCreationInput) ?? 0
        reasoning = try container.decodeIfPresent(Int.self, forKey: .reasoning) ?? 0
    }
}

public struct ChatStreamEvent: Decodable, Sendable, Equatable {
    public var id: String
    public var type: ChatStreamEventType
    public var message: ChatMessage?
    public var runStatus: ChatRunStatusEvent?
    public var buildProgress: ChatBuildProgress?
    public var inputRequest: ChatPlanInputRequest?
    public var inputResponse: ChatPlanInputResponse?
    public var planArtifact: ChatPlanArtifactEvent?
    public var longChatTask: LongChatTaskEvent?
    public var subSession: ChatSubSessionEvent?

    public init(
        id: String,
        type: ChatStreamEventType,
        message: ChatMessage? = nil,
        runStatus: ChatRunStatusEvent? = nil,
        buildProgress: ChatBuildProgress? = nil,
        inputRequest: ChatPlanInputRequest? = nil,
        inputResponse: ChatPlanInputResponse? = nil,
        planArtifact: ChatPlanArtifactEvent? = nil,
        longChatTask: LongChatTaskEvent? = nil
    ) {
        self.id = id
        self.type = type
        self.message = message
        self.runStatus = runStatus
        self.buildProgress = buildProgress
        self.inputRequest = inputRequest
        self.inputResponse = inputResponse
        self.planArtifact = planArtifact
        self.longChatTask = longChatTask
    }

    private enum CodingKeys: String, CodingKey {
        case id, type, createdAt, message, runStatus, buildProgress, toolCall, toolResult
        case inputRequest, inputResponse, planArtifact, longChatTask, subSession
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        type = try container.decode(ChatStreamEventType.self, forKey: .type)
        runStatus = try container.decodeIfPresent(ChatRunStatusEvent.self, forKey: .runStatus)
        buildProgress = try container.decodeIfPresent(ChatBuildProgress.self, forKey: .buildProgress)
        inputRequest = try container.decodeIfPresent(ChatPlanInputRequest.self, forKey: .inputRequest)
        inputResponse = try container.decodeIfPresent(ChatPlanInputResponse.self, forKey: .inputResponse)
        planArtifact = try container.decodeIfPresent(ChatPlanArtifactEvent.self, forKey: .planArtifact)
        subSession = try container.decodeIfPresent(ChatSubSessionEvent.self, forKey: .subSession)
        longChatTask = try container.decodeIfPresent(LongChatTaskEvent.self, forKey: .longChatTask)

        let createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        let toolCall = try container.decodeIfPresent(ChatToolCallPayload.self, forKey: .toolCall)
        let toolResult = try container.decodeIfPresent(ChatToolResultPayload.self, forKey: .toolResult)
        message = try container.decodeIfPresent(ChatMessage.self, forKey: .message)
            ?? buildProgress?.timelineMessage
            ?? toolCall?.timelineMessage(id: id, createdAt: createdAt)
            ?? toolResult?.timelineMessage(id: id, createdAt: createdAt)
            ?? runStatus?.diffTimelineMessage(eventID: id, createdAt: createdAt)
        if let longChatTask {
            var card = ChatMessage(id: "long-chat-task-\(longChatTask.task.id)", role: .system,
                segments: [.init(kind: .text, text: longChatTask.task.title)], createdAt: longChatTask.task.attempts.first?.createdAt ?? createdAt)
            card.longChatTask = longChatTask
            message = card
        }
        if message == nil, let subSession {
            var card = ChatMessage(id: "worker-session-\(subSession.childSessionId)", role: .system,
                segments: [.init(kind: .text, text: subSession.title)], createdAt: createdAt)
            card.workerSession = subSession
            message = card
        }

    }
}

private struct ChatToolCallPayload: Decodable, Sendable {
    var tool: String
    var arguments: [String: ChatJSONValue]
    var reason: String?

    private enum CodingKeys: String, CodingKey {
        case tool, arguments, reason
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tool = try container.decode(String.self, forKey: .tool)
        arguments = try container.decodeIfPresent([String: ChatJSONValue].self, forKey: .arguments) ?? [:]
        reason = try container.decodeIfPresent(String.self, forKey: .reason)
    }

    func timelineMessage(id: String, createdAt: Date) -> ChatMessage {
        ChatMessage(
            id: id,
            role: .system,
            segments: [
                ChatMessageSegment(
                    kind: .toolCall,
                    text: reason,
                    title: tool,
                    status: "started",
                    metadata: arguments.isEmpty ? nil : arguments.mapValues(\.displayText)
                )
            ],
            createdAt: createdAt
        )
    }
}

private struct ChatToolResultPayload: Decodable, Sendable {
    var tool: String
    var ok: Bool
    var data: ChatJSONValue?
    var error: ChatToolErrorPayload?
    var durationMs: Int?

    var delegatedTaskFinishStatus: LongChatTaskStatus? {
        guard ok, tool == "agent_delegate.finish" || tool == "agents.delegate_finish",
              case .object(let fields) = data, case .bool(true) = fields["finished"],
              case .string(let status) = fields["status"] else { return nil }
        switch status {
        case "completed": return .completed
        case "failed", "blocked": return .failed
        default: return nil
        }
    }

    func timelineMessage(id: String, createdAt: Date) -> ChatMessage {
        var metadata: [String: String] = [:]
        if let code = error?.code {
            metadata["error"] = code
        }
        if let hint = error?.hint, !hint.isEmpty {
            metadata["hint"] = hint
        }

        return ChatMessage(
            id: id,
            role: .system,
            segments: [
                ChatMessageSegment(
                    kind: .toolResult,
                    text: data?.displayText ?? error?.message,
                    title: tool,
                    status: ok ? "done" : "failed",
                    startedAt: durationMs.map { createdAt.addingTimeInterval(-Double($0) / 1_000) },
                    finishedAt: createdAt,
                    metadata: metadata.isEmpty ? nil : metadata
                )
            ],
            createdAt: createdAt
        )
    }
}

private struct ChatToolErrorPayload: Decodable, Sendable {
    var code: String
    var message: String
    var retryable: Bool
    var hint: String?
}

private indirect enum ChatJSONValue: Decodable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([ChatJSONValue])
    case object([String: ChatJSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([ChatJSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: ChatJSONValue].self))
        }
    }

    var displayText: String {
        switch self {
        case .null:
            return "null"
        case .bool(let value):
            return value ? "true" : "false"
        case .number(let value):
            return value.rounded() == value ? String(format: "%.0f", value) : String(value)
        case .string(let value):
            return value
        case .array(let values):
            return "[\(values.map(\.displayText).joined(separator: ", "))]"
        case .object(let values):
            let fields = values.keys.sorted().map { "\($0): \(values[$0]?.displayText ?? "null")" }
            return "{\(fields.joined(separator: ", "))}"
        }
    }
}

// Mirrors the server's AgentSessionStreamUpdate wire format.
// The server puts the full event object under "event", which itself may contain a "message".
public struct ChatStreamUpdate: Sendable {
    public var kind: ChatStreamUpdateKind
    public var cursor: Int
    public var summary: ChatSessionSummary?
    public var streamEvent: ChatStreamEvent?
    public var message: ChatMessage?
    public var messageText: String?
    public var errorText: String?
    public var createdAt: Date

    public init(
        kind: ChatStreamUpdateKind,
        cursor: Int,
        summary: ChatSessionSummary? = nil,
        streamEvent: ChatStreamEvent? = nil,
        message: ChatMessage? = nil,
        messageText: String? = nil,
        errorText: String? = nil,
        createdAt: Date = Date()
    ) {
        self.kind = kind
        self.cursor = cursor
        self.summary = summary
        self.streamEvent = streamEvent
        self.message = message
        self.messageText = messageText
        self.errorText = errorText
        self.createdAt = createdAt
    }
}

extension ChatStreamUpdate: Decodable {
    private enum CodingKeys: String, CodingKey {
        case kind, cursor, summary, event, message, delta, createdAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decode(ChatStreamUpdateKind.self, forKey: .kind)
        cursor = try container.decodeIfPresent(Int.self, forKey: .cursor) ?? 0
        summary = try container.decodeIfPresent(ChatSessionSummary.self, forKey: .summary)
        createdAt = (try? container.decodeIfPresent(Date.self, forKey: .createdAt)) ?? Date()
        let text = try container.decodeIfPresent(String.self, forKey: .message)
            ?? container.decodeIfPresent(String.self, forKey: .delta)
        messageText = kind == .sessionDelta ? text : nil
        errorText = kind == .sessionError || kind == .sessionClosed ? text : nil
        streamEvent = try container.decodeIfPresent(ChatStreamEvent.self, forKey: .event)
        message = streamEvent?.message ?? streamEvent?.buildProgress?.timelineMessage
    }
}

/// The receipt belongs to one POST, including messages persisted by older Core versions.
public struct ChatSessionMessageReceipt: Decodable, Sendable {
    public var summary: ChatSessionSummary
    public var appendedEvents: [ChatEventEnvelope]
    public var acceptedForDelivery: Bool

    private enum CodingKeys: String, CodingKey { case summary, appendedEvents, acceptedForDelivery }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        summary = try container.decode(ChatSessionSummary.self, forKey: .summary)
        appendedEvents = try container.decodeIfPresent([ChatEventEnvelope].self, forKey: .appendedEvents) ?? []
        acceptedForDelivery = try container.decodeIfPresent(Bool.self, forKey: .acceptedForDelivery) ?? false
    }
}
