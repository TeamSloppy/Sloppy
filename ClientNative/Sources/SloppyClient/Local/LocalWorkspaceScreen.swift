#if os(iOS)
import SwiftUI
import SloppyClientCore
import SloppyFeatureChat
import SloppyLocalAgent

struct LocalWorkspaceScreen: View {
    let onConnect: () -> Void
    let onBrowse: () -> Void
    @State private var model = LocalWorkspaceModel()
    @Environment(RootShellViewModel.self) private var root
    @Environment(\.scenePhase) private var phase
    @Environment(\.horizontalSizeClass) private var size

    var body: some View {
        Group {
            if model.library == nil {
                if let error = model.error {
                    ContentUnavailableView {
                        Label("Couldn’t open local data", systemImage: "externaldrive.badge.exclamationmark")
                    } description: { Text(error) } actions: {
                        Button("Try again") { Task { await model.start() } }
                        Button("Connect to a server", action: onConnect)
                    }
                } else {
                    ProgressView("Opening Sloppy…")
                }
            } else if size == .regular {
                NavigationSplitView {
                    sidebar
                } detail: {
                    NavigationStack { LocalConversationView(model: model) }
                }
                .navigationSplitViewStyle(.balanced)
            } else {
                NavigationStack {
                    sidebar
                        .navigationDestination(isPresented: $model.showsDetail) {
                            LocalConversationView(model: model)
                        }
                }
            }
        }
        .accessibilityHidden(model.browser.visible)
        .overlay {
            if model.browser.visible {
                LocalBrowserPanel(model: model, browser: model.browser)
            }
        }
        .tint(Color(uiColor: .systemBlue))
        .task {
            model.browser.workspace = root.browserWorkspace
            await model.start()
        }
        .task(id: phase) {
            if phase == .active { await model.syncWhileActive() }
            else { model.persistDraft() }
        }
        .onDisappear { model.close() }
        .sheet(item: Binding(get: { model.approvals.pending }, set: { _ in })) { request in
            LocalConfirmationSheet(queue: model.approvals, request: request, stop: model.stop)
        }
        .sheet(item: $model.sheet) { sheet in
            Group {
                switch sheet {
                case .settings:
                    LocalSettingsView(model: model, onConnect: onConnect, onBrowse: onBrowse)
                case .profile(let profile):
                    ProfileEditor(model: model, profile: profile)
                case .note(let note):
                    NoteEditor(model: model, note: note)
                case .memory(let id):
                    LocalMemoryView(model: model, agentID: id)
                case .sync:
                    LocalSyncView(model: model)
                case .tools:
                    LocalToolsView(model: model)
                case .skills:
                    LocalSkillsView(model: model)
                case .files:
                    LocalFilesView(model: model)
                }
            }
            .tint(Color(uiColor: .systemBlue))
        }
        .alert("Sloppy", isPresented: Binding(
            get: { model.error != nil && model.sheet == nil && model.library != nil },
            set: { if !$0 { model.error = nil } }
        )) {
            Button("OK") { model.error = nil }
        } message: { Text(model.error ?? "") }
    }

    private var sidebar: some View {
        List {
            Section("Agent") {
                ForEach(model.catalog.profiles) { profile in
                    Button {
                        Task {
                            await model.select(profile.id)
                            if size != .regular { model.showsDetail = true }
                        }
                    } label: {
                        HStack {
                            Label(profile.name, systemImage: profile.symbol).foregroundStyle(.primary)
                            Spacer()
                            if profile.id == model.selectedID {
                                Image(systemName: "checkmark").accessibilityLabel("Selected")
                            }
                        }
                    }
                    .disabled(model.working)
                    .contextMenu {
                        Button("Edit agent", systemImage: "pencil") { model.sheet = .profile(profile) }
                    }
                }
                Button("New agent", systemImage: "plus") {
                    model.sheet = .profile(LocalProfile(name: ""))
                }
                .disabled(model.working)
                .accessibilityIdentifier("local-new-agent")
            }
            if let profile = model.profile {
                Section(profile.name) {
                    Button("New chat", systemImage: "square.and.pencil") {
                        Task {
                            await model.select(profile.id)
                            model.showsDetail = true
                        }
                    }
                    .disabled(model.working)
                    .accessibilityIdentifier("local-new-chat")
                    Button("Memory", systemImage: "brain.head.profile") { model.sheet = .memory(profile.id) }
                        .disabled(model.working)
                        .badge(model.catalog.notes.filter { $0.agentID == profile.id }.count)
                        .accessibilityIdentifier("local-memory")
                    Button("Edit agent", systemImage: "person.crop.circle") { model.sheet = .profile(profile) }
                        .disabled(model.working)
                }
                Section("Capabilities") {
                    Button("Browser", systemImage: "globe") { model.browser.visible = true }
                        .accessibilityIdentifier("local-browser")
                    Button("Tools", systemImage: "wrench.and.screwdriver") { model.sheet = .tools }
                        .accessibilityIdentifier("local-tools")
                        .disabled(model.working)
                    Button("Skills", systemImage: "books.vertical") { model.sheet = .skills }
                        .accessibilityIdentifier("local-skills")
                        .disabled(model.working)
                    Button("Agent files", systemImage: "folder") { model.sheet = .files }
                        .accessibilityIdentifier("local-files")
                        .disabled(model.working)
                }
                if !model.conversations.isEmpty {
                    Section("Chats on this device") {
                        ForEach(model.conversations) { chat in
                            Button {
                                Task {
                                    await model.select(chat.agentID, conversation: chat)
                                    model.showsDetail = true
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(chat.title).lineLimit(2).foregroundStyle(.primary)
                                    Text(chat.updatedAt, style: .relative).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .disabled(model.working)
                            .swipeActions {
                                Button("Delete", role: .destructive) { Task { await model.delete(chat) } }
                            }
                        }
                    }
                }
            }
            Section {
                Button { model.sheet = .sync } label: {
                    Label("Sloppy sync", systemImage: "arrow.triangle.2.circlepath")
                }
                .accessibilityIdentifier("local-sync")
                .disabled(model.working)
                if model.sync != nil {
                    LocalSyncIndicator(model: model)
                }
            } footer: {
                Text("Sync profiles, memory and personal skills across devices. Chats and files stay here.")
            }
        }
        .navigationTitle("On this device")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Settings", systemImage: "gearshape") { model.sheet = .settings }
                    .disabled(model.working)
                    .accessibilityIdentifier("local-settings")
            }
        }
    }
}

private struct LocalConversationView: View {
    @Bindable var model: LocalWorkspaceModel
    @FocusState private var focused: Bool
    @State private var followBottom = true

    var body: some View {
        Group {
            if let profile = model.profile {
                transcript(profile)
                    .safeAreaInset(edge: .bottom, spacing: 0) { composer }
                    .navigationTitle(profile.name)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .primaryAction) {
                            Button("Browser", systemImage: "globe") {
                                focused = false
                                model.browser.visible = true
                            }
                            .accessibilityIdentifier("chat-local-browser")
                        }
                        ToolbarItem(placement: .primaryAction) {
                            Menu {
                                Button("Tools", systemImage: "wrench.and.screwdriver") { model.sheet = .tools }
                                Button("Skills", systemImage: "books.vertical") { model.sheet = .skills }
                                Button("Agent files", systemImage: "folder") { model.sheet = .files }
                                Button("Memory", systemImage: "brain.head.profile") { model.sheet = .memory(profile.id) }
                                Button("Edit agent", systemImage: "pencil") { model.sheet = .profile(profile) }
                                    .disabled(model.working)
                                Button("Settings", systemImage: "gearshape") { model.sheet = .settings }
                            } label: {
                                Label("Agent options", systemImage: "ellipsis")
                            }
                            .disabled(model.working)
                        }
                    }
            } else {
                ContentUnavailableView("Choose an agent", systemImage: "person.crop.circle")
            }
        }
    }

    private func transcript(_ profile: LocalProfile) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if model.messages.isEmpty, !model.working {
                        VStack(spacing: 14) {
                            Image(systemName: profile.symbol).font(.largeTitle).foregroundStyle(.secondary)
                            Text("Chat with \(profile.name)").font(.title2.weight(.semibold))
                            Text("Ask me to open a website and fill a form, research a topic or help plan your day. Review actions before they run.")
                                .foregroundStyle(.secondary)
                            if model.planStatus?.connected != true {
                                Button("Connect ChatGPT") { model.sheet = .settings }
                                    .buttonStyle(.borderedProminent)
                                    .accessibilityIdentifier("local-connect-chatgpt")
                            }
                        }
                        .frame(maxWidth: 420)
                        .multilineTextAlignment(.center)
                        .padding(.top, 56)
                        .frame(maxWidth: .infinity)
                    }
                    ForEach(model.messages) { message in
                        bubble(message.id, user: message.isUser, text: message.text, date: message.date)
                            .contextMenu {
                                Button("Remember…", systemImage: "brain.head.profile") {
                                    model.sheet = .note(LocalNote(agentID: profile.id, text: message.text))
                                }
                                .disabled(model.working)
                                Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.text }
                            }
                    }
                    if let text = model.outgoing { bubble("outgoing", user: true, text: text) }
                    LocalActionLog(model: model)
                    if let page = model.browser.page {
                        Button(page.pageTitle ?? page.currentURL?.host ?? "View page", systemImage: "globe") {
                            model.browser.visible = true
                        }
                        .lineLimit(1)
                    }
                    if model.working {
                        if model.response.isEmpty { ProgressView(model.activities.last?.phase == .started ? "Working…" : "Waiting for ChatGPT…") }
                        else { bubble("stream", user: false, text: model.response) }
                    } else if model.messages.last?.isUser == true || model.turnError != nil {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(model.turnError ?? "Response interrupted.").foregroundStyle(.secondary)
                            if model.messages.last?.isUser == true {
                                Button("Try again", systemImage: "arrow.clockwise") { model.submit(retry: true) }
                                    .disabled(!model.canSend)
                            }
                        }
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .frame(maxWidth: 780)
                .padding()
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentSize.height - geometry.visibleRect.maxY < 120
            } action: { _, nearBottom in followBottom = nearBottom }
            .onChange(of: model.messages, initial: true) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
            .onChange(of: model.response) { _, _ in
                if followBottom { proxy.scrollTo("end", anchor: .bottom) }
            }
        }
    }

    private func bubble(_ id: String, user: Bool, text: String, date: Date = .now) -> some View {
        ChatBubbleView(message: ChatMessage(
            id: id, role: user ? .user : .assistant,
            segments: [.init(kind: .text, text: text)], createdAt: date
        ), isActivelyWorking: id == "stream")
    }

    private var composer: some View {
        VStack(spacing: 10) {
            if model.planStatus?.connected == true {
                if let skill = model.selectedSkill {
                    Button("Using \(skill) · Remove", systemImage: "xmark.circle") { model.selectedSkill = nil }
                        .font(.subheadline)
                        .disabled(model.working)
                }
                HStack {
                    Menu {
                        ForEach(model.planStatus?.models ?? []) { item in
                            Button { model.chooseModel(item.id) } label: {
                                if item.id == model.modelID { Label(item.title, systemImage: "checkmark") }
                                else { Text(item.title) }
                            }
                        }
                    } label: {
                        Label(model.planStatus?.models.first { $0.id == model.modelID }?.title ?? "Model",
                              systemImage: "chevron.up.chevron.down")
                    }
                    .disabled(model.working)
                    Spacer()
                    Link("Manage usage", destination: LocalPlanConnection.usageURL)
                }
                .font(.subheadline)
                HStack(alignment: .bottom, spacing: 10) {
                    Menu {
                        Button("Choose skill", systemImage: "books.vertical") { model.sheet = .skills }
                        Button("Agent files", systemImage: "folder") { model.sheet = .files }
                        Button("Browser", systemImage: "globe") { model.browser.visible = true }
                    } label: {
                        Label("Add context", systemImage: "plus.circle").frame(width: 32, height: 44)
                    }
                    .disabled(model.working)
                    TextField("Message", text: Binding(get: { model.draft }, set: model.editDraft), axis: .vertical)
                        .lineLimit(1...7)
                        .focused($focused)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 11)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22))
                        .accessibilityIdentifier("local-message")
                    if model.working {
                        Button("Stop", systemImage: "stop.circle.fill", action: model.stop)
                            .frame(width: 44, height: 44)
                            .accessibilityIdentifier("local-stop")
                    } else {
                        Button("Send", systemImage: "arrow.up.circle.fill") { model.submit() }
                            .frame(width: 44, height: 44)
                            .disabled(!model.canSend || model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .accessibilityIdentifier("local-send")
                    }
                }
                .labelStyle(.iconOnly)
                .imageScale(.large)
                .font(.body)
                Text("Using ChatGPT plan").font(.caption).foregroundStyle(.secondary)
            } else if !model.messages.isEmpty {
                Button("Connect ChatGPT") { model.sheet = .settings }.buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: 780)
        .padding(.horizontal)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }
}
#endif
