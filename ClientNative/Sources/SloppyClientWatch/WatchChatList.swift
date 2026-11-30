import SwiftUI

struct WatchChatList: View {
    let connection: WatchChatConnection
    let preferences: WatchChatPreferences

    @Environment(\.scenePhase) private var scenePhase
    @State private var catalog: WatchChatCatalog?
    @State private var path: [WatchChat] = []
    @State private var agentPicker: WatchAgentPicker.Selection?
    @State private var isCreating = false
    @State private var isLoading = false
    @State private var loadRevision = 0
    @State private var issue: Issue?

    private struct Issue {
        let title: LocalizedStringKey
        let reason: String
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let catalog {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            masthead
                            if let issue, connection.isReachable {
                                statePanel(issue.title, detail: issue.reason, symbol: "exclamationmark.circle")
                            }
                            catalogContents(catalog)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 4)
                    }
                    .contentMargins(.horizontal, 12, for: .scrollContent)
                } else {
                    connectionScreen
                }
            }
            .navigationTitle("")
            .toolbar {
                if canCreate {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(action: startChat) {
                            Image(systemName: "square.and.pencil")
                                .foregroundStyle(WatchPalette.primary)
                        }
                        .accessibilityLabel("New chat")
                        .accessibilityIdentifier("watch.new-chat")
                    }
                }
            }
            .refreshable { await loadChats() }
            .task(id: scenePhase == .active && path.isEmpty && connection.isReachable) {
                guard scenePhase == .active, path.isEmpty, connection.isReachable else { return }
                await loadChats()
            }
            .navigationDestination(for: WatchChat.self) { chat in
                WatchChatView(chat: chat, connection: connection, preferences: preferences)
            }
            .sheet(item: $agentPicker) { picker in
                WatchAgentPicker(selection: picker) { agent in
                    Task { await createChat(agentID: agent.id, scope: picker.scope) }
                }
            }
        }
    }

    private var connectionScreen: some View {
        GeometryReader { viewport in
            ScrollView {
                VStack(spacing: 6) {
                    if connection.availability == .offline {
                        connectionSymbol("iphone.slash")
                        connectionMessage("iPhone offline", detail: "Open Sloppy on iPhone.")
                        retryButton
                    } else if let issue {
                        connectionSymbol("exclamationmark.circle")
                        connectionMessage(issue.title, detail: issue.reason)
                        retryButton
                    } else {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 36, height: 36)
                            .background(WatchPalette.surface, in: Circle())
                            .accessibilityHidden(true)
                        WatchWordmark()
                        Text("Connecting to iPhone")
                            .font(.caption)
                            .foregroundStyle(WatchPalette.muted)
                    }
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, minHeight: viewport.size.height)
            }
        }
    }

    private func connectionSymbol(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.headline)
            .foregroundStyle(WatchPalette.primary)
            .frame(width: 32, height: 32)
            .background(WatchPalette.surface, in: Circle())
            .accessibilityHidden(true)
    }

    private func connectionMessage(_ title: LocalizedStringKey, detail: String) -> some View {
        VStack(spacing: 3) {
            Text(title)
                .font(.headline)
                .foregroundStyle(WatchPalette.primary)
                .accessibilityAddTraits(.isHeader)
            Text(detail)
                .font(.caption)
                .foregroundStyle(WatchPalette.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var retryButton: some View {
        Button("Retry", systemImage: "arrow.clockwise") {
            if connection.isReachable {
                Task { await loadChats() }
            } else {
                connection.reconnect()
            }
        }
        .buttonStyle(WatchActionStyle(prominent: false))
        .disabled(isLoading)
        .accessibilityIdentifier("watch.connection.retry")
    }

    private var masthead: some View {
        VStack(alignment: .leading, spacing: 3) {
            WatchWordmark()
            if isCreating || connection.availability == .connecting || (catalog == nil && isLoading) {
                WatchProgressLine(title: isCreating ? "Creating chat…" : "Connecting…")
            } else if connection.isReachable && catalog != nil {
                WatchStatusLine(title: "iPhone connected", symbol: "iphone", tint: WatchPalette.primary)
            } else if catalog != nil {
                WatchStatusLine(title: "iPhone offline", symbol: "iphone.slash", tint: WatchPalette.primary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 2)
    }

    @ViewBuilder
    private func catalogContents(_ catalog: WatchChatCatalog) -> some View {
        let pinned = preferences.pinnedChats(in: catalog)
        let recent = catalog.chats.filter { !preferences.isPinned($0) }
        if pinned.isEmpty, recent.isEmpty, connection.isReachable, issue == nil {
            emptyState(canCreate: !catalog.agents.isEmpty)
        }
        if !pinned.isEmpty {
            chatSection("Pinned", chats: pinned, icon: "pin.fill")
        }
        if !recent.isEmpty {
            chatSection("Recent chats", chats: recent, icon: "bubble.left")
        }
    }

    private func chatSection(_ title: LocalizedStringKey, chats: [WatchChat], icon: String) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            WatchSectionHeading(title: title).padding(.bottom, 4)
            ForEach(chats, id: \.preferenceKey) { chat in
                Button {
                    path.append(chat)
                } label: {
                    WatchChatRow(chat: chat, icon: icon)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("watch.chat.\(chat.id)")
                if chat.preferenceKey != chats.last?.preferenceKey {
                    Rectangle().fill(WatchPalette.rule.opacity(0.6)).frame(height: 1)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    private func emptyState(canCreate: Bool) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(canCreate ? "No chats yet" : "No agents available")
                .font(.headline)
                .foregroundStyle(WatchPalette.primary)
            if canCreate {
                Button("New chat", systemImage: "square.and.pencil", action: startChat)
                    .buttonStyle(WatchActionStyle())
                    .disabled(!self.canCreate)
            } else {
                Text("Set up an agent in Sloppy on your iPhone.")
                    .font(.footnote)
                    .foregroundStyle(WatchPalette.muted)
            }
        }
    }

    private func statePanel(_ title: LocalizedStringKey, detail: String, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol)
                .font(.headline)
                .foregroundStyle(WatchPalette.primary)
            Text(detail)
                .font(.footnote)
                .foregroundStyle(WatchPalette.muted)
            retryButton
        }
    }

    private var canCreate: Bool {
        connection.isReachable && !isCreating && catalog?.agents.isEmpty == false
    }

    private func loadChats() async {
        loadRevision += 1
        let revision = loadRevision
        isLoading = true
        defer { if loadRevision == revision { isLoading = false } }
        do {
            guard case .catalog(let catalog) = try await connection.request(.catalog) else { throw WatchChatError() }
            guard loadRevision == revision else { return }
            self.catalog = catalog
            issue = nil
        } catch is CancellationError {
            return
        } catch {
            guard loadRevision == revision else { return }
            issue = Issue(title: "Can’t load chats", reason: error.localizedDescription)
        }
    }

    private func startChat() {
        guard canCreate, let catalog else { return }
        if catalog.agents.count == 1, let agent = catalog.agents.first {
            Task { await createChat(agentID: agent.id, scope: catalog.scope) }
        } else {
            agentPicker = .init(scope: catalog.scope, agents: catalog.agents)
        }
    }

    private func createChat(agentID: String, scope: String) async {
        guard !isCreating else { return }
        isCreating = true
        defer { isCreating = false }
        do {
            guard case .created(let chat) = try await connection.request(.create(scope: scope, agentID: agentID)) else {
                throw WatchChatError()
            }
            if let catalog, catalog.scope == chat.scope {
                self.catalog = .init(
                    scope: catalog.scope,
                    agents: catalog.agents,
                    chats: [chat] + catalog.chats.filter { $0.preferenceKey != chat.preferenceKey }
                )
            }
            issue = nil
            path.append(chat)
        } catch {
            issue = Issue(title: "Can’t create chat", reason: error.localizedDescription)
        }
    }
}

private struct WatchChatRow: View {
    let chat: WatchChat
    let icon: String
    @AppStorage private var draft: String

    init(chat: WatchChat, icon: String) {
        self.chat = chat
        self.icon = icon
        _draft = AppStorage(wrappedValue: "", chat.draftKey)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(WatchPalette.primary)
                .frame(width: 17)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(chat.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(WatchPalette.primary)
                    .lineLimit(2)
                Group {
                    if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(chat.updatedAt, format: .relative(presentation: .numeric, unitsStyle: .abbreviated))
                    } else {
                        Text("Draft")
                    }
                }
                    .font(.caption2)
                    .foregroundStyle(WatchPalette.muted)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 44)
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct WatchAgentPicker: View {
    struct Selection: Identifiable {
        let scope: String
        let agents: [WatchChatAgent]
        var id: String { scope }
    }

    let selection: Selection
    let select: (WatchChatAgent) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(selection.agents) { agent in
                Button {
                    dismiss()
                    select(agent)
                } label: {
                    Label(agent.name, systemImage: "person.crop.circle")
                }
            }
            .navigationTitle("Choose an agent")
        }
    }
}
