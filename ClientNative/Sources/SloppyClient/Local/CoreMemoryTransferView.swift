#if os(iOS)
import SwiftUI
import SloppyClientCore
import SloppyLocalAgent

struct CoreMemoryTransferView: View {
    let model: LocalWorkspaceModel
    let endpoint: SloppyInstanceEndpoint
    @State private var agents: [APIAgentRecord]?
    @State private var failure: String?
    @State private var retry = UUID()

    var body: some View {
        List {
            Section {
                if let agents {
                    ForEach(agents) { agent in
                        NavigationLink(agent.displayName) {
                            MemoryPreviewScreen(model: model, endpoint: endpoint, agent: agent)
                        }
                    }
                    if agents.isEmpty { Text("No personal agents found.").foregroundStyle(.secondary) }
                } else if let failure {
                    Text(failure).foregroundStyle(.secondary)
                    Button("Try again") { retry = UUID() }
                } else {
                    ProgressView("Loading agents…")
                }
            } header: {
                Text(endpoint.coordinatorBaseURL.host ?? "Connected server")
            } footer: {
                Text("Choose an agent to review its saved memory. The original stays on the server. No chats, tools or provider settings will be copied.")
            }
        }
        .navigationTitle("Copy from Sloppy Core")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: retry) {
            failure = nil
            do {
                agents = try await SloppyAPIClient(endpoint: endpoint).fetchAgents().filter { $0.isSystem != true }
            } catch {
                failure = "Couldn’t open this server. Connect to it in Settings and try again."
            }
        }
    }
}

private struct MemoryPreviewScreen: View {
    let model: LocalWorkspaceModel
    let endpoint: SloppyInstanceEndpoint
    let agent: APIAgentRecord
    @State private var preview: CoreMemoryPreview?
    @State private var selected = Set<String>()
    @State private var failure: String?
    @State private var result: String?
    @State private var saving = false

    var body: some View {
        List {
            if let result {
                Label(result, systemImage: "checkmark.circle")
            } else if let preview {
                Section {
                    Text("Review each item before copying. Remove private details at the source or leave them unchecked. Documents become memory notes. Existing local edits are preserved.")
                    if model.sync != nil {
                        Text("Selected items will also sync to your Sloppy account.").font(.callout)
                    }
                }
                Section("Documents and persistent memory") {
                    ForEach(preview.items) { item in
                        Toggle(isOn: Binding(get: { selected.contains(item.id) }, set: {
                            if $0 { selected.insert(item.id) } else { selected.remove(item.id) }
                        })) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(item.title).font(.subheadline.weight(.semibold))
                                Text(verbatim: item.text).font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if preview.items.isEmpty { Text("No persistent agent memory found.") }
                }
                Button("Copy agent and \(selected.count) items") {
                    Task { await copy(preview) }
                }
                .disabled(saving || model.working)
            } else if failure == nil {
                ProgressView("Loading memory…")
            }
            if let failure {
                Text(failure).foregroundStyle(.red)
                if preview == nil {
                    Button("Try again") { Task { await load() } }
                }
            }
        }
        .navigationTitle(agent.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        failure = nil
        do {
            preview = try await SloppyAPIClient(endpoint: endpoint).memoryPreview(for: agent)
        } catch { failure = "Couldn’t load the full preview. No data has been copied." }
    }

    private func copy(_ preview: CoreMemoryPreview) async {
        guard let library = model.library, !saving else { return }
        saving = true
        defer { saving = false }
        let items = preview.items.filter { selected.contains($0.id) }.map {
            SelectedMemory(sourceID: $0.id, text: $0.text, kind: LocalNote.Kind(rawValue: $0.kind) ?? .fact)
        }
        do {
            let saved = try await library.importAgent(
                source: endpoint.cacheNamespace, remoteID: preview.agentID, name: preview.name, items: items
            )
            try await model.reload()
            await model.select(saved.profile.id)
            model.requestSync()
            failure = nil
            result = "\(saved.profile.name) is available on this device. New memories: \(saved.added)."
        } catch { failure = error.localizedDescription }
    }
}
#endif
