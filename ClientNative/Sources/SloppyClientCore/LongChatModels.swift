import Foundation

public enum LongChatTaskStatus: String, Codable, Sendable, Equatable {
    case queued, running, completed, failed, cancelled
    case waitingInput = "waiting_input"

    public var isTerminal: Bool { self == .completed || self == .failed || self == .cancelled }
}

public struct LongChatTaskRequest: Codable, Sendable, Equatable {
    public var key: String
    public var title: String
    public var objective: String
    public var resourceKeys: [String]
    public var dependsOn: [String]
    public var projectId: String?
    public var readOnly: Bool?
    /// Explicitly continue a worker owned by this conversation.
    public var reuseSessionId: String?

    public init(
        key: String, title: String, objective: String, resourceKeys: [String] = [], dependsOn: [String] = [],
        projectId: String? = nil, readOnly: Bool? = nil, reuseSessionId: String? = nil
    ) {
        self.readOnly = readOnly
        self.reuseSessionId = reuseSessionId
        self.key = key
        self.title = title
        self.objective = objective
        self.resourceKeys = resourceKeys
        self.dependsOn = dependsOn
        self.projectId = projectId
    }
}

public struct LongChatDelegationRequest: Codable, Sendable {
    public var requestKey: String
    public var title: String
    public var acceptanceCriteria: String
    public var tasks: [LongChatTaskRequest]
    public init(requestKey: String, title: String, acceptanceCriteria: String, tasks: [LongChatTaskRequest]) {
        self.requestKey = requestKey
        self.title = title
        self.acceptanceCriteria = acceptanceCriteria
        self.tasks = tasks
    }
}

public struct LongChatAttempt: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var number: Int
    public var workerId: String?
    public var sessionId: String?
    /// First journal event belonging to this iteration; older results cannot complete it.
    public var eventOffset: Int?
    public var status: LongChatTaskStatus
    public var summary: String?
    public var evidence: [String]
    public var artifacts: [String]
    public var selectedModel: String?
    public var automaticRetryAllowed: Bool?
    public var executionStopped: Bool?
    public var blockedByTaskId: String?
    public var createdAt: Date
    public var updatedAt: Date

    public init(number: Int) {
        id = UUID().uuidString
        self.number = number
        status = .queued
        evidence = []
        artifacts = []
        createdAt = Date()
        updatedAt = createdAt
    }
}

public struct LongChatTask: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var key: String
    public var title: String
    public var objective: String
    public var projectId: String?
    public var resourceKeys: [String]
    public var dependsOn: [String]
    public var attempts: [LongChatAttempt]
    public var readOnly: Bool?
    /// Explicitly continue a worker owned by this conversation.
    public var reuseSessionId: String?
    public var status: LongChatTaskStatus { attempts.last?.status ?? .queued }
    public init(
        id: String, key: String, title: String, objective: String, projectId: String?, resourceKeys: [String],
        dependsOn: [String], attempts: [LongChatAttempt], readOnly: Bool? = nil, reuseSessionId: String? = nil
    ) {
        self.readOnly = readOnly
        self.reuseSessionId = reuseSessionId
        self.id = id
        self.key = key
        self.title = title
        self.objective = objective
        self.projectId = projectId
        self.resourceKeys = resourceKeys
        self.dependsOn = dependsOn
        self.attempts = attempts
    }
}

/// One task as seen from a particular worker session. A retry in another
/// session does not overwrite the status of the attempt executed here.
public struct SidebarWorkerTask: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String?
    public let status: LongChatTaskStatus?

    public init(id: String, title: String? = nil, status: LongChatTaskStatus? = nil) {
        self.id = id
        self.title = title
        self.status = status
    }
}

extension LongChatTask {
    public static func sidebarRows(for sessionID: String, events: [LongChatTaskEvent]) -> [SidebarWorkerTask] {
        var latest: [String: LongChatTask] = [:]
        for event in events {
            let task = event.task
            if let previous = latest[task.id],
               (previous.attempts.last?.updatedAt ?? .distantPast) > (task.attempts.last?.updatedAt ?? .distantPast) {
                continue
            }
            latest[task.id] = task
        }
        return latest.values.compactMap { task -> (row: SidebarWorkerTask, date: Date)? in
            let attempt: LongChatAttempt?
            if task.reuseSessionId == sessionID, task.attempts.last?.sessionId == nil {
                attempt = task.attempts.last
            } else {
                attempt = task.attempts.last { $0.sessionId == sessionID }
            }
            guard let attempt else { return nil }
            return (.init(id: task.id, title: task.title, status: attempt.status), attempt.updatedAt)
        }.sorted { lhs, rhs in
            lhs.date == rhs.date ? lhs.row.id < rhs.row.id : lhs.date > rhs.date
        }.map(\.row)
    }
}

extension ChatSessionSummary {
    /// Compatibility with Core's generated ordinary-worker title format.
    /// A renamed worker or a Long Chat worker with a similar title is not a match.
    public var sidebarOriginalWorkerTaskID: String? {
        guard kind == "worker" else { return nil }
        if let taskId, !taskId.isEmpty { return taskId }
        guard title.hasPrefix("task-") else { return nil }
        let suffix = title.dropFirst("task-".count)
        let id = String(suffix.prefix(36))
        let attempt = suffix.dropFirst(36)
        guard UUID(uuidString: id) != nil,
              attempt.isEmpty || (attempt.hasPrefix("-attempt-") && Int(attempt.dropFirst("-attempt-".count)) != nil)
        else { return nil }
        return id
    }
}

public struct LongChatAssignment: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var sourceMessageId: String
    public var requestKey: String
    public var title: String
    public var acceptanceCriteria: String
    public var tasks: [LongChatTask]
    public var createdAt: Date
    public var isTerminal: Bool { tasks.allSatisfy { $0.status.isTerminal } }
    public init(
        id: String, sourceMessageId: String, requestKey: String, title: String, acceptanceCriteria: String,
        tasks: [LongChatTask], createdAt: Date
    ) {
        self.id = id
        self.sourceMessageId = sourceMessageId
        self.requestKey = requestKey
        self.title = title
        self.acceptanceCriteria = acceptanceCriteria
        self.tasks = tasks
        self.createdAt = createdAt
    }
}

public struct LongChatConversation: Codable, Sendable, Equatable {
    public var agentId: String
    public var userId: String
    public var sessionId: String
    public var assignments: [LongChatAssignment]
    public var projectId: String?
    public init(agentId: String, userId: String, sessionId: String, assignments: [LongChatAssignment], projectId: String? = nil) {
        self.agentId = agentId
        self.userId = userId
        self.sessionId = sessionId
        self.assignments = assignments
        self.projectId = projectId
    }
}

public struct LongChatOpenRequest: Codable, Sendable {
    public var userId: String
    public var projectId: String?
    public init(userId: String, projectId: String? = nil) {
        self.userId = userId
        self.projectId = projectId
    }
}

public struct LongChatTaskMessageRequest: Codable, Sendable {
    public var userId: String
    public var content: String
    public var clientMessageId: String?
    public init(userId: String, content: String, clientMessageId: String? = nil) {
        self.userId = userId
        self.content = content
        self.clientMessageId = clientMessageId
    }
}

public struct LongChatTaskEvent: Codable, Sendable, Equatable {
    public var assignmentId: String
    public var task: LongChatTask
    public var reason: String
    public var inputRequest: ChatPlanInputRequest?
    public init(assignmentId: String, task: LongChatTask, reason: String, inputRequest: ChatPlanInputRequest? = nil) {
        self.assignmentId = assignmentId
        self.task = task
        self.reason = reason
        self.inputRequest = inputRequest
    }
}
