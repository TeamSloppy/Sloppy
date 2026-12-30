#if os(iOS)
import SwiftUI
import SloppyLocalAgent

struct LocalBrowserPanel: View {
    let model: LocalWorkspaceModel
    @Bindable var browser: LocalBrowserSession
    @FocusState private var editing: Bool
    @State private var showTabs = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let page = browser.page {
                    if page.isLoading {
                        ProgressView(value: page.estimatedProgress).progressViewStyle(.linear)
                    }
                    if let message = page.lastError ?? page.timeBlock?.message {
                        Text(message).font(.footnote).foregroundStyle(.secondary).padding(10)
                    }
                    WorkspaceWebView(viewModel: page)
                        .id(browser.currentID)
                        .onAppear { page.beginPresentation() }
                        .onDisappear { page.endPresentation() }
                } else {
                    start
                }
            }
            .navigationTitle(browser.page?.currentURL?.host ?? "Browser")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Chat", systemImage: "bubble.left") { browser.visible = false }
                        .accessibilityIdentifier("local-browser-chat")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Tabs", systemImage: "square.on.square") { showTabs = true }
                        .disabled(model.working)
                        .accessibilityIdentifier("local-browser-tabs")
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { controls }
            .sheet(isPresented: $showTabs) { tabs }
        }
        .background(Color(.systemBackground))
        .accessibilityIdentifier("local-browser")
    }

    private var start: some View {
        ContentUnavailableView {
            Label("Browse with \(model.profile?.name ?? "Sloppy")", systemImage: "globe")
        } description: {
            Text("Enter a website or select a tab. Return to the chat to ask your agent to read the page or fill out a form.")
        } actions: {
            Button("Choose tab") { showTabs = true }
        }
    }

    private var tabs: some View {
        NavigationStack {
            List {
                Button("New tab", systemImage: "plus") {
                    browser.manualAddress = ""
                    showTabs = false
                    editing = true
                }
                Section("Sloppy tabs") {
                    ForEach(browser.workspace?.tabs ?? []) { tab in
                        if let url = tab.url, url.scheme == "https" {
                            Button {
                                browser.select(tab.id)
                                showTabs = false
                                if browser.page?.nativeWebView?.url == nil {
                                    browser.page?.ensureBrowserRuntime().open(url.absoluteString)
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(tab.title).foregroundStyle(Color.primary).lineLimit(2)
                                    Text(url.host ?? "").foregroundStyle(Color.secondary).font(.caption)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Choose a tab")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showTabs = false } } }
        }
    }

    private var controls: some View {
        VStack(spacing: 8) {
            if model.working {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(model.activities.last?.name ?? "Working…").font(.callout).lineLimit(1)
                    Spacer()
                    Button("Stop", action: model.stop)
                }
            } else if let last = model.activities.last, last.phase == .failed {
                Text(last.message).font(.footnote).foregroundStyle(.secondary)
            } else if !model.messages.isEmpty {
                Button("View reply in chat", systemImage: "bubble.left") { browser.visible = false }
                    .font(.subheadline)
            }
            if let error = browser.error { Text(error).font(.footnote).foregroundStyle(.secondary) }
            HStack(spacing: 12) {
                Button("Back", systemImage: "chevron.backward") { browser.page?.goBack() }
                    .disabled(browser.page?.canGoBack != true)
                Button("Forward", systemImage: "chevron.forward") { browser.page?.goForward() }
                    .disabled(browser.page?.canGoForward != true)
                TextField("Search or enter an address", text: $browser.manualAddress)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.webSearch)
                    .autocorrectionDisabled()
                    .focused($editing)
                    .submitLabel(.go)
                    .onSubmit { browser.openManually() }
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .background(Color(.secondarySystemBackground), in: Capsule())
                    .accessibilityIdentifier("local-browser-address")
                Button("Go", systemImage: "arrow.up.circle.fill") { editing = false; browser.openManually() }
                    .font(.title2).disabled(browser.manualAddress.isEmpty)
                    .accessibilityIdentifier("local-browser-go")
            }
            .labelStyle(.iconOnly)
            .disabled(model.working)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
    }
}

struct LocalConfirmationSheet: View {
    let queue: LocalApprovalQueue
    let request: LocalApproval
    let stop: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(request.title).font(.title3.bold())
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                Text(verbatim: request.detail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            HStack {
                Button("Deny") { queue.resolve(false) }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("local-deny-tool")
                Spacer()
                Button(request.action, role: request.destructive ? .destructive : nil) { queue.resolve(true) }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("local-approve-tool")
            }
            Button("Stop agent", action: stop)
                .font(.subheadline).frame(maxWidth: .infinity)
        }
        .padding(22)
        .tint(Color(uiColor: .systemBlue))
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled()
    }
}

struct LocalActionLog: View {
    let model: LocalWorkspaceModel
    var body: some View {
        if let latest = model.activities.last {
            DisclosureGroup {
                ForEach(model.activities) { action in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: action.phase == .failed ? "exclamationmark.circle" :
                                action.phase == .started ? "ellipsis.circle" : "checkmark.circle")
                        VStack(alignment: .leading) {
                            Text(action.name)
                            if !action.message.isEmpty { Text(action.message).foregroundStyle(.secondary) }
                        }
                        Spacer()
                    }
                }
            } label: {
                Label(latest.phase == .started ? latest.name : "Actions (\(model.activities.count))",
                      systemImage: "wrench.and.screwdriver")
            }
            .font(.subheadline)
            .accessibilityIdentifier("local-agent-actions")
        }
    }
}
#endif
