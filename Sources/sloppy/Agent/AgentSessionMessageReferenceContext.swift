import Foundation
import SloppyMessageContent

enum AgentSessionMessageReferenceContext {
    static func build(
        _ references: [MessageReference], agentID: String, projectID: String?,
        invocableSkillIDs: Set<String>
    ) -> String? {
        var seenTasks = Set<String>()
        var seenSkills = Set<String>()
        var lines: [String] = []
        for reference in references {
            switch reference.kind {
            case .task:
                guard reference.projectId == projectID, let taskID = reference.taskId,
                      seenTasks.insert(taskID).inserted else { continue }
                lines.append("The user referenced project task \(quoted(taskID)). Use project.task_get with this ID if you need its details.")
            case .skill:
                guard reference.agentId == agentID, let skillID = reference.skillId,
                      seenSkills.insert(skillID).inserted else { continue }
                if invocableSkillIDs.contains(skillID) {
                    lines.append("Use installed skill \(quoted(skillID)) for this request.")
                } else {
                    lines.append("The selected skill \(quoted(skillID)) is unavailable for this agent. Tell the user if it is needed.")
                }
            }
        }
        return lines.isEmpty ? nil : "Selected message references:\n" + lines.joined(separator: "\n")
    }

    private static func quoted(_ id: String) -> String {
        String(reflecting: id)
    }
}
