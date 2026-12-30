#if os(iOS)
import SwiftUI
import SloppyLocalAgent

struct LocalToolsView: View {
    let model: LocalWorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Choose what \(model.profile?.name ?? "this agent") can use on this device. Review actions before they make changes. Results from approved tools are sent to ChatGPT.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                ForEach(LocalCapability.allCases) { group in
                    let tools = LocalToolInfo.all.filter {
                        $0.group == group && (query.isEmpty || (group.title + " " + $0.name + " " + $0.summary)
                            .localizedCaseInsensitiveContains(query))
                    }
                    if !tools.isEmpty {
                        Section {
                            Toggle(group.title, isOn: Binding(
                                get: { model.permissions.enabled.contains(group) },
                                set: { model.setCapability(group, enabled: $0) }
                            ))
                            .accessibilityIdentifier("local-tools-" + group.rawValue)
                            if group == .mcp, let agent = model.selectedID {
                                NavigationLink("Manage servers") {
                                    LocalMCPSettings(agent: agent, account: model.library?.accountID)
                                }
                            }
                            DisclosureGroup("Tools (\(tools.count))") {
                                ForEach(tools) { tool in
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(tool.name).font(.callout.monospaced())
                                        Text(tool.summary).font(.footnote).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .searchable(text: $query, prompt: "Search tools")
            .navigationTitle("Tools")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

private struct LocalMCPSettings: View {
    let agent: UUID
    let account: UUID?
    @State private var servers: [LocalMCPServer] = []
    @State private var name = ""
    @State private var address = ""
    @State private var token = ""
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                ForEach(servers) { server in
                    VStack(alignment: .leading) {
                        Text(server.name)
                        Text(server.endpoint.absoluteString).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .onDelete { offsets in
                    var next = servers
                    next.remove(atOffsets: offsets)
                    save(next)
                }
            }
            Section {
                TextField("Name", text: $name)
                TextField("https://example.com/mcp", text: $address)
                    .textInputAutocapitalization(.never).keyboardType(.URL).autocorrectionDisabled()
                SecureField("Bearer token (optional)", text: $token)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Add server") {
                    do {
                        let server = try LocalMCPServer(name: name, endpoint: address, bearer: token)
                        save(servers + [server])
                    } catch { self.error = error.localizedDescription }
                }
                .disabled(name.isEmpty || address.isEmpty)
            } header: {
                Text("Streamable HTTP")
            } footer: {
                Text("Add only trusted servers. Server settings and tokens stay in Keychain on this device. Enable MCP servers in Tools to use them.")
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .navigationTitle("MCP servers")
        .task {
            do { servers = try LocalMCP.servers(agent: agent, account: account) }
            catch { self.error = error.localizedDescription }
        }
    }

    private func save(_ next: [LocalMCPServer]) {
        do {
            try LocalMCP.save(next, agent: agent, account: account)
            servers = next
            name = ""
            token = ""
            address = ""
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}
#endif
