import SloppyClientCore
import SloppyClientUI
import SwiftUI

@MainActor
struct ChatWorkerSessionCard: View {
    let child: ChatSubSessionEvent
    let viewModel: ChatScreenViewModel
    @Environment(\.theme) private var theme

    var body: some View {
        let worker = viewModel.parallelAgents.agents.first { $0.summary.id == child.childSessionId }
        Button {
            viewModel.openLongChatWorker(child.childSessionId)
        } label: {
            HStack(alignment: .top, spacing: theme.spacing.m) {
                AgentBotAvatar(
                    agentID: viewModel.selectedAgent?.id ?? "worker", size: 40,
                    emotion: worker?.isWorking == true ? .working : .idle)
                VStack(alignment: .leading, spacing: 6) {
                    Text(viewModel.selectedAgent?.displayName ?? "Worker").font(.caption).foregroundStyle(.secondary)
                    Text(child.title).font(.headline)
                    Text(worker?.status ?? "Status unavailable").font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }.padding(theme.spacing.m)
        }
        .buttonStyle(.plain)
        .background(theme.colors.surfaceRaised, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(theme.colors.borderBold.opacity(0.6), lineWidth: 1))
        .accessibilityIdentifier("chat.worker.\(child.childSessionId)")
    }
}

@MainActor
struct ChatWorkerActivityCard: View {
    let viewModel: ChatScreenViewModel
    @State private var showsWorkers = false

    var body: some View {
        let workers = viewModel.parallelAgents.agents
        let active = workers.filter { $0.isWorking || $0.state == .waitingInput || $0.state == .paused }
        let remaining = workers.filter { worker in !active.contains { $0.id == worker.id } }
        Button {
            showsWorkers = true
        } label: {
            Label(active.isEmpty ? "Workers · \(workers.count)" : "Workers · \(active.count) active",
                  systemImage: "person.2")
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .backportGlassEffect(.regular.interactive(), in: .capsule)
        .accessibilityIdentifier("chat.worker-activity")
        .sheet(isPresented: $showsWorkers) {
            NavigationStack {
                List {
                    if !active.isEmpty {
                        Section("Active") { rows(active) }
                    }
                    if !remaining.isEmpty {
                        Section("History") { rows(remaining) }
                    }
                }
                .navigationTitle("Workers")
#if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
#endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showsWorkers = false }
                    }
                }
            }
        }
    }

    private func rows(_ workers: [ChatParallelAgent]) -> some View {
        ForEach(workers) { worker in
            Button {
                showsWorkers = false
                viewModel.openLongChatWorker(worker.summary.id)
            } label: {
                HStack(spacing: 10) {
                    AgentBotAvatar(agentID: worker.summary.agentId, size: 24,
                                   emotion: worker.isWorking ? .working : .idle)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(worker.summary.displayTitle.isEmpty ? "Worker" : worker.summary.displayTitle)
                            .font(.subheadline)
                            .lineLimit(2)
                        Text(worker.status)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if worker.isWorking {
                        ProgressView().controlSize(.small).accessibilityHidden(true)
                    } else {
                        Text(worker.summary.updatedAt, style: .relative)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .foregroundStyle(.primary)
                .frame(minHeight: 36)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("chat.worker.\(worker.summary.id)")
        }
    }
}

#if os(macOS)
/// Workers remain discoverable without taking permanent space from the composer.
@MainActor
public struct ChatWorkerActivityPanel: View {
    let workers: [ChatParallelAgent]
    let onOpenWorker: @MainActor (String) -> Void
    @State private var isExpanded = false
    @Environment(\.theme) private var theme

    public init(workers: [ChatParallelAgent], onOpenWorker: @escaping @MainActor (String) -> Void) {
        self.workers = workers
        self.onOpenWorker = onOpenWorker
    }

    public var body: some View {
        let active = workers.filter { $0.isWorking || $0.state == .waitingInput }.count
        VStack(alignment: .leading, spacing: 0) {
            Button { isExpanded.toggle() } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Workers · \(workers.count)").font(.callout.weight(.medium))
                            .foregroundStyle(theme.colors.textSecondary)
                        Text(active == 0 ? "No active workers" : "\(active) active")
                            .font(.caption).foregroundStyle(theme.colors.textMuted)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption).foregroundStyle(theme.colors.textMuted)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("chat.worker-activity.toggle")
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(workers) { worker in
                        Button { onOpenWorker(worker.summary.id) } label: {
                            HStack(alignment: .top, spacing: 8) {
                                AgentBotAvatar(agentID: worker.summary.agentId, size: 22)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(worker.summary.title).lineLimit(2)
                                        .foregroundStyle(theme.colors.textPrimary)
                                    Text(worker.status).font(.caption)
                                        .foregroundStyle(theme.colors.textMuted)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").font(.caption2)
                                    .foregroundStyle(theme.colors.textMuted)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("chat.worker.\(worker.summary.id)")
                    }
                }
                .padding(.top, 8)
            }
        }
        .tint(theme.colors.textMuted)
        .padding(14)
        .background(theme.colors.background, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12).strokeBorder(theme.colors.border, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.worker-activity")
    }
}
#endif
