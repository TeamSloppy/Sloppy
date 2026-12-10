import SloppyClientCore
import SwiftUI

struct ChatTurnDiffView: View {
    let diff: ChatTurnDiff
    let isLastTurn: Bool

    var body: some View {
        ChatChangeSummaryView(
            sourceControl: diff.reviewSnapshot,
            reviewTitle: isLastTurn ? "Last Turn" : "Turn Changes",
            fileCount: diff.files.count
        )
    }
}

extension ChatTurnDiff {
    var reviewSnapshot: ProjectWorkingTreeSourceControlResponse {
        let verified = files.filter { $0.attribution == .verified && $0.patch != nil }
        let interleaved = files.filter { $0.attribution == .interleaved }
        let unavailable = files.filter {
            $0.attribution == .limited || ($0.attribution == .verified && $0.patch == nil)
        }
        var notices: [String] = []
        if !interleaved.isEmpty {
            notices.append("Changed outside this turn: \(interleaved.map(\.path).joined(separator: ", "))")
        }
        if !unavailable.isEmpty {
            notices.append("Diff unavailable: \(unavailable.map(\.path).joined(separator: ", "))")
        }
        let patches = verified.compactMap { file -> String? in
            guard let patch = file.patch else { return nil }
            let path = file.path.replacingOccurrences(of: "\n", with: "\\n")
                .replacingOccurrences(of: "\r", with: "\\r")
            // The review parser uses Git headers as file boundaries. Core provides one unified patch per file.
            return "diff --git a/\(path) b/\(path)\n\(patch)"
        }
        return ProjectWorkingTreeSourceControlResponse(
            providerId: "turn",
            isRepository: false,
            linesAdded: verified.reduce(0) { $0 + $1.additions },
            linesDeleted: verified.reduce(0) { $0 + $1.deletions },
            diff: patches.joined(separator: "\n"),
            diffTruncated: truncated,
            message: notices.isEmpty ? nil : notices.joined(separator: "\n")
        )
    }
}
