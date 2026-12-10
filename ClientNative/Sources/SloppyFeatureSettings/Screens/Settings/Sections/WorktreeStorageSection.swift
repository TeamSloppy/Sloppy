import Foundation
import SwiftUI
import SloppyClientCore
import SloppyClientUI

struct WorktreeStorageSection: View {
    let apiClient: SloppyAPIClient
    @State private var storage: WorktreeStorageStatus?
    @State private var limitText = ""
    @State private var isBusy = true
    @State private var confirmCleanup = false
    @State private var feedback: String?
    @State private var error: String?

    private var validLimit: Int? {
        guard let limit = Int(limitText.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1...9_223_372_036).contains(limit) else { return nil }
        return limit
    }

    var body: some View {
        SettingsSectionCard("Worktree storage") {
            VStack(alignment: .leading, spacing: 16) {
                if let storage {
                    LabeledContent("Disk usage") {
                        Text("\(ByteCountFormatter.string(fromByteCount: storage.usedBytes, countStyle: .file)) of \(storage.limitGB) GB")
                            .monospacedDigit()
                    }
                    LabeledContent("Storage limit (GB)") {
                        TextField("Storage limit (GB)", text: $limitText)
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 140)
                            #if os(iOS)
                            .keyboardType(.numberPad)
                            #endif
                            .disabled(isBusy)
                            .accessibilityIdentifier("settings.worktree-storage-limit")
                    }
                    Text("Sloppy checks this limit when it creates a checkout. Lowering the limit keeps existing worktrees.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Save limit") {
                        if let validLimit { Task { await save(validLimit) } }
                    }
                    .disabled(isBusy || validLimit == nil || validLimit == storage.limitGB)

                    Divider()

                    Text("Sloppy removes clean worktrees after their tasks are complete and Git confirms the merge.")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button("Clean up worktrees…") { confirmCleanup = true }
                        Button("Refresh usage") { Task { await load() } }
                    }
                    .disabled(isBusy)
                } else if !isBusy {
                    Button("Retry") { Task { await load() } }
                }

                if isBusy { ProgressView() }
                if let feedback { Text(feedback).font(.caption).foregroundStyle(.secondary) }
                if let error { Text(error).font(.caption).foregroundStyle(.red) }
            }
            .padding(16)
        }
        .task { await load() }
        .confirmationDialog("Clean up worktrees?", isPresented: $confirmCleanup, titleVisibility: .visible) {
            Button("Clean up worktrees", role: .destructive) { Task { await cleanup() } }
        } message: {
            Text("Clean worktrees of completed, merged tasks will be removed. Their Git branches are kept.")
        }
    }

    private func load() async {
        await perform {
            let current = try await apiClient.fetchWorktreeStorage()
            if storage == nil || validLimit == storage?.limitGB { limitText = String(current.limitGB) }
            storage = current
        }
    }

    private func save(_ limit: Int) async {
        await perform {
            storage = try await apiClient.setWorktreeStorageLimit(gigabytes: limit)
            limitText = String(limit)
            feedback = "Worktree limit saved."
        }
    }

    private func cleanup() async {
        await perform {
            let result = try await apiClient.cleanWorktreeStorage()
            storage = result.storage
            feedback = switch result.removedCount {
            case 0: "No worktrees were eligible for cleanup."
            case 1: "Removed 1 worktree."
            default: "Removed \(result.removedCount) worktrees."
            }
        }
    }

    private func perform(_ action: () async throws -> Void) async {
        isBusy = true
        error = nil
        feedback = nil
        defer { isBusy = false }
        do {
            try await action()
        } catch {
            self.error = (error as? APIError)?.statusCode == 404
                ? "Update Sloppy Core to manage worktree storage."
                : error.localizedDescription
        }
    }
}
