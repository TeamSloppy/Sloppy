#if os(iOS)
import Foundation
import Observation
import SloppyLocalAgent

struct LocalToolPermissions: Codable {
    var enabled = LocalCapability.defaults
    var disabledSkills = Set<String>()

    static func key(agent: UUID, account: UUID?) -> String {
        "local.tools.\(account?.uuidString ?? "device").\(agent)"
    }

    static func load(agent: UUID, account: UUID?) -> Self {
        guard let data = UserDefaults.standard.data(forKey: key(agent: agent, account: account)),
              let value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return value
    }

    func save(agent: UUID, account: UUID?) {
        UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key(agent: agent, account: account))
    }
}

@MainActor
@Observable
final class LocalApprovalQueue {
    private(set) var pending: LocalApproval?
    @ObservationIgnored private var continuation: CheckedContinuation<Bool, Never>?

    func request(_ approval: LocalApproval) async -> Bool {
        guard !Task.isCancelled, continuation == nil else { return false }
        let decision = await withTaskCancellationHandler {
            await withCheckedContinuation { wait in
                continuation = wait
                pending = approval
            }
        } onCancel: { [weak self] in
            Task { @MainActor in
                if self?.pending?.id == approval.id { self?.resolve(false) }
            }
        }
        return decision && !Task.isCancelled
    }

    func resolve(_ granted: Bool) {
        let waiting = continuation
        continuation = nil
        pending = nil
        waiting?.resume(returning: granted)
    }
}

extension LocalWorkspaceModel {
    func setCapability(_ group: LocalCapability, enabled: Bool) {
        guard let selectedID, !working else { return }
        if enabled { permissions.enabled.insert(group) }
        else { permissions.enabled.remove(group) }
        if group == .skills && !enabled { selectedSkill = nil }
        permissions.save(agent: selectedID, account: library?.accountID)
    }

    func setSkill(_ name: String, enabled: Bool) {
        guard let selectedID, !working else { return }
        if enabled { permissions.disabledSkills.remove(name) }
        else {
            permissions.disabledSkills.insert(name)
            if selectedSkill == name { selectedSkill = nil }
        }
        permissions.save(agent: selectedID, account: library?.accountID)
    }

    func toolEnvironment() -> LocalToolEnvironment {
        let approve: LocalToolEnvironment.Approval = { [weak self] request in
            guard let self, await self.working else { return false }
            return await self.approvals.request(request)
        }
        return .init(
            capabilities: permissions.enabled,
            selectedSkill: selectedSkill,
            disabledSkills: permissions.disabledSkills,
            approve: approve,
            perform: { [weak self] call in
                guard let self else { throw LocalToolError.unavailable }
                return try await self.performDeviceCall(call, approve: approve)
            },
            activity: { [weak self] value in await self?.recordActivity(value) }
        )
    }

    private func performDeviceCall(_ call: LocalDeviceCall, approve: @escaping LocalToolEnvironment.Approval) async throws -> LocalValue {
        guard working, let selectedID else { throw LocalToolError.unavailable }
        switch LocalToolInfo.all.first(where: { $0.name == call.name })?.group {
        case .browser, .web: return try await browser.run(call, approve: approve)
        case .mcp:
            return try await LocalMCP.run(call, agent: selectedID, account: library?.accountID, approve: approve)
        default: return try await LocalDeviceTools.run(call, approve: approve)
        }
    }

    private func recordActivity(_ value: LocalToolActivity) async {
        if let position = activities.firstIndex(where: { $0.id == value.id }) { activities[position] = value }
        else { activities.append(value) }
        guard value.phase == .completed else { return }
        if ["memory.save", "memory.update", "memory.delete", "skills.install", "skills.uninstall"].contains(value.name) {
            do {
                try await reload()
                requestSync()
            } catch { self.error = error.localizedDescription }
        }
    }
}
#endif
