import Foundation
import SloppyClientCore
import SloppyClientUI
import SwiftUI

@MainActor
struct SidebarSessionBranch: View {
    let viewModel: MainViewModel
    let session: ChatSessionSummary
    let tree: ChatSidebarSessionTree
    var approvalRequiredSessionIDs: Set<String> = []
    var showsProjectName = true
    var depth = 0
    @State private var expansion: Bool?
    @Environment(\.theme) private var theme

    private var expanded: Bool {
        expansion ?? (containsSelection(viewModel.selectedChatStorageID) || containsSelection(viewModel.selectedSideChatStorageID))
    }

    private func containsSelection(_ storageID: String?) -> Bool {
        (!session.isWorker && storageID == session.storageID) || tree.contains(storageID, under: session)
    }

    var body: some View {
        let children = tree.children(of: session)
        VStack(alignment: .leading, spacing: 2) {
            SidebarSessionItem(viewModel: viewModel, session: session,
                requiresApproval: approvalRequiredSessionIDs.contains(session.id) || approvalRequiredSessionIDs.contains(session.storageID),
                showsProjectName: showsProjectName,
                titleOverride: session.sidebarOriginalWorkerTaskID != nil && session.title.hasPrefix("task-") ? "Subchat · \(session.agentId)" : nil)
                .overlay(alignment: .leading) {
                    if session.isWorker || !children.isEmpty {
                        Button { expansion = !expanded } label: {
                            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9, weight: .semibold)).foregroundStyle(theme.colors.textMuted)
                                .frame(width: 24, height: MainSidebarView.rowMinimumHeight)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).padding(.leading, theme.spacing.s)
                        .accessibilityLabel(session.isWorker ? "\(expanded ? "Collapse" : "Expand") tasks of \(session.displayTitle)"
                            : "\(expanded ? "Collapse" : "Expand") subchats of \(session.displayTitle)")
                        .accessibilityIdentifier("sidebar.session.\(session.storageID).\(session.isWorker ? "tasks" : "children")")
                    }
                }
                .padding(.leading, CGFloat(depth) * 16)
                .overlay(alignment: .leading) {
                    HStack(spacing: 14) {
                        ForEach(0..<max(0, depth), id: \.self) { _ in
                            Rectangle().fill(theme.colors.textMuted.opacity(0.45)).frame(width: 2)
                        }
                    }
                    .padding(.leading, 8)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            if session.isWorker && expanded {
                SidebarWorkerTaskList(viewModel: viewModel, session: session)
                    .padding(.leading, CGFloat(depth) * 16 + 32)
            }
            if expanded {
                ForEach(children, id: \.storageID) { child in
                    AnyView(SidebarSessionBranch(viewModel: viewModel, session: child, tree: tree,
                        approvalRequiredSessionIDs: approvalRequiredSessionIDs, showsProjectName: showsProjectName, depth: depth + 1))
                }
            }
        }
        .accessibilityElement(children: .contain)
        .onChange(of: viewModel.selectedChatStorageID) { _, selected in
            if containsSelection(selected) { expansion = true }
        }
        .onChange(of: viewModel.selectedSideChatStorageID) { _, selected in
            if containsSelection(selected) { expansion = true }
        }
    }
}

@MainActor
private struct SidebarWorkerTaskList: View {
    let viewModel: MainViewModel
    let session: ChatSessionSummary
    @Environment(\.theme) private var theme
    @State private var rows: [SidebarWorkerTask]?
    @State private var loadFailed = false
    @State private var reload = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let rows {
                ForEach(rows) { row in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(row.id)
                            .monospaced()
                            .truncationMode(.middle)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(statusTitle(row.status)).layoutPriority(1)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("sidebar.worker-task.\(row.id)")
                    #if os(macOS)
                    .help([row.title, row.id, statusTitle(row.status)].compactMap { $0 }.joined(separator: "\n"))
                    #endif
                    .contextMenu { ShareLink(item: row.id) { Text("Share Task ID…") } }
                }
                if rows.isEmpty && !loadFailed { Text("No tasks recorded") }
            }
            if loadFailed {
                Button("Couldn’t load tasks · Retry") { reload += 1 }
                    .buttonStyle(.plain)
            } else if rows == nil {
                Text("Loading tasks…")
            }
        }
        .font(.system(size: theme.typography.caption))
        .foregroundStyle(theme.colors.textMuted)
        .padding(.trailing, theme.spacing.s)
        .padding(.vertical, 3)
        .task(id: reload) {
            loadFailed = false
            while !Task.isCancelled {
                do {
                    let fetched = try await viewModel.sidebarWorkerTasks(for: session)
                    try Task.checkCancellation()
                    rows = fetched
                    try await Task.sleep(for: .seconds(5))
                } catch {
                    if !Task.isCancelled { loadFailed = true }
                    return
                }
            }
        }
    }

    private func statusTitle(_ status: LongChatTaskStatus?) -> String {
        switch status {
        case .queued: "Queued"
        case .running: "Running"
        case .waitingInput: "Needs input"
        case .completed: "Done"
        case .failed: "Failed"
        case .cancelled: "Cancelled"
        case nil: "Unknown"
        }
    }
}
