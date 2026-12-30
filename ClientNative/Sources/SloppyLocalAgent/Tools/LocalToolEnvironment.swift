import Foundation

public enum LocalToolError: LocalizedError, Sendable, Equatable {
    case unavailable, denied, invalid, missing, changed, outsideWorkspace, tooLarge, notText
    case duplicateSkill, skillFormat, interactionRequired, invalidURL, operationFailed, sensitive, invalidResponse

    public var errorDescription: String? {
        switch self {
        case .unavailable: "This action is unavailable or disabled on this device."
        case .denied: "Permission was declined. Do not retry without a new user request."
        case .invalid: "Check the arguments and use an ID returned by the corresponding list or read tool."
        case .missing: "The requested item was not found in this agent’s workspace."
        case .changed: "The page or item changed. Read it again before acting."
        case .outsideWorkspace: "Only this agent’s files are accessible. Use a relative path without hidden folders or links."
        case .tooLarge: "This item is too large for the operation."
        case .notText: "This tool accepts UTF-8 text files only."
        case .duplicateSkill: "A skill with this name already exists. Choose a different name."
        case .skillFormat: "Use a SKILL.md up to 18 KB with a lowercase name, description and nonempty instructions."
        case .interactionRequired: "Manual interaction is needed. Ask the user to complete the step in the browser."
        case .invalidURL: "Use an HTTPS address without embedded credentials."
        case .operationFailed: "The device could not complete this action."
        case .sensitive: "The user must fill this protected field manually. Do not request private codes or credentials."
        case .invalidResponse: "The server returned an invalid response."
        }
    }

    var code: String {
        switch self {
        case .invalid, .invalidURL, .skillFormat: "invalid_arguments"
        case .missing: "not_found"
        case .denied, .outsideWorkspace, .sensitive: "permission_denied"
        case .unavailable: "unavailable"
        case .changed: "stale_reference"
        case .interactionRequired: "manual_step"
        default: "operation_failed"
        }
    }
}

public struct LocalApproval: Identifiable, Sendable {
    public let id = UUID()
    public let title: String
    public let detail: String
    public let action: String
    public let destructive: Bool

    public init(_ title: String, _ detail: String, action: String = "Allow once", destructive: Bool = false) {
        self.title = title
        self.detail = detail
        self.action = action
        self.destructive = destructive
    }
}

public struct LocalDeviceCall: Sendable {
    public let name: String
    public let arguments: [String: LocalValue]

    public init(name: String, arguments: [String: LocalValue]) {
        self.name = name
        self.arguments = arguments
    }

    public func string(_ key: String) throws -> String {
        guard let value = arguments[key]?.asString, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw LocalToolError.invalid }
        return value
    }

    public func id(_ key: String = "id") throws -> UUID {
        guard let uuid = UUID(uuidString: try string(key)) else { throw LocalToolError.invalid }
        return uuid
    }

    public func integer(_ key: String, default fallback: Int) throws -> Int {
        guard let value = arguments[key] else { return fallback }
        guard let number = value.asNumber, let exact = Int(exactly: number) else { throw LocalToolError.invalid }
        return exact
    }

    public func date(_ key: String) throws -> Date {
        let value = try string(key)
        guard let date = ISO8601DateFormatter().date(from: value) else { throw LocalToolError.invalid }
        return date
    }

    public func url(_ key: String = "url") throws -> URL {
        guard let url = URL(string: try string(key)), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else {
            throw LocalToolError.invalidURL
        }
        return url
    }
}

public struct LocalToolActivity: Sendable, Identifiable {
    public enum Phase: Sendable { case started, completed, failed }
    public let id: UUID
    public let name: String
    public let phase: Phase
    public let message: String
}

public struct LocalToolEnvironment: Sendable {
    public typealias Approval = @Sendable (LocalApproval) async -> Bool
    public typealias Action = @Sendable (LocalDeviceCall) async throws -> LocalValue
    let capabilities: Set<LocalCapability>
    let selectedSkill: String?
    let disabledSkills: Set<String>
    let approve: Approval
    let perform: Action?
    let activity: @Sendable (LocalToolActivity) async -> Void

    public init(
        capabilities: Set<LocalCapability> = LocalCapability.defaults,
        selectedSkill: String? = nil, disabledSkills: Set<String> = [],
        approve: @escaping Approval = { _ in false }, perform: Action? = nil,
        activity: @escaping @Sendable (LocalToolActivity) async -> Void = { _ in }
    ) {
        self.capabilities = perform == nil ? capabilities.intersection(LocalCapability.portable) : capabilities
        self.selectedSkill = selectedSkill
        self.disabledSkills = disabledSkills
        self.approve = approve
        self.perform = perform
        self.activity = activity
    }

    func confirm(_ approval: LocalApproval) async throws {
        try Task.checkCancellation()
        guard await approve(approval) else { throw LocalToolError.denied }
        try Task.checkCancellation()
    }
}
