import SloppyClientCore
import SloppyClientUI
import SwiftUI

@MainActor
struct PullRequestsScreen: View {
    let apiClient: SloppyAPIClient
    let onBeginReview: @MainActor () -> Void
    let onLinkChat: @MainActor (CodeReviewDetail, ChatSessionSummary) async throws -> Void
    let onSendReview: @MainActor (CodeReviewDetail, CodeReviewSubmission) async throws -> Void
    private let filterStore: CodeReviewFilterStore

    @State private var response = CodeReviewInboxResponse(items: [], providers: [])
    @State private var filters: CodeReviewInboxFilters
    @State private var searchText = ""
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var recoveryMessage: String?
    @State private var selectedReviewID: CodeReviewReference?
    @State private var credentialProvider: CodeReviewProviderDescriptor?
    @Environment(\.theme) private var theme

#if !os(macOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
#endif

    init(
        apiClient: SloppyAPIClient,
        onBeginReview: @escaping @MainActor () -> Void = {},
        onLinkChat: @escaping @MainActor (CodeReviewDetail, ChatSessionSummary) async throws -> Void,
        onSendReview: @escaping @MainActor (CodeReviewDetail, CodeReviewSubmission) async throws -> Void,
        filterStore: CodeReviewFilterStore = CodeReviewFilterStore()
    ) {
        self.apiClient = apiClient
        self.onBeginReview = onBeginReview
        self.onLinkChat = onLinkChat
        self.onSendReview = onSendReview
        self.filterStore = filterStore
        _filters = State(initialValue: filterStore.load(endpoint: apiClient.endpoint))
    }

    var body: some View {
        reviewLayout
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .mobileScreenBackground()
            .desktopScreenStyle()
            .navigationTitle("Pull Requests")
#if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
#endif
            .task(id: requestKey) { await load() }
#if !os(iOS)
            .refreshable { await load() }
#endif
            .onChange(of: filters) { _, filters in
                filterStore.save(filters, endpoint: apiClient.endpoint)
            }
            .sheet(item: $credentialProvider) { provider in
                CodeReviewCredentialSheet(apiClient: apiClient, provider: provider)
            }
    }

    @ViewBuilder
    private var reviewLayout: some View {
#if os(macOS)
        GeometryReader { geometry in
            if geometry.size.width >= 940 {
                HStack(spacing: 0) {
                    inboxPane
                        .frame(width: min(360, geometry.size.width * 0.34))
                    Divider()
                    detailPane(showsBackButton: false)
                        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                }
            } else if selectedItem != nil {
                detailPane(showsBackButton: true)
            } else {
                inboxPane
            }
        }
#else
        if horizontalSizeClass == .compact {
            inboxPane
        } else {
            HStack(spacing: 0) {
                inboxPane
                    .frame(minWidth: 310, idealWidth: 370, maxWidth: 440)
                Divider()
                detailPane(showsBackButton: false)
            }
        }
#endif
    }

    private var inboxPane: some View {
        VStack(spacing: 0) {
            filterControls
            Divider()
            refreshableContent
        }
        .accessibilityIdentifier("code-review-inbox")
        .mobileRefreshable(id: requestKey) { await load() }
#if os(iOS)
        .searchable(
            text: $searchText,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Search pull requests"
        )
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                inboxActions
            }
        }
#endif
    }

    @ViewBuilder
    private var refreshableContent: some View {
#if os(iOS)
        if filteredItems.isEmpty {
            ScrollView {
                content
                    .frame(maxWidth: .infinity, minHeight: 360)
                    .padding(.vertical, 24)
            }
        } else {
            content
        }
#else
        content
#endif
    }

    @ViewBuilder
    private func detailPane(showsBackButton: Bool) -> some View {
        if let selectedItem {
            reviewDetail(selectedItem, showsBackButton: showsBackButton)
        } else {
            ContentUnavailableView(
                "Select a Pull Request",
                systemImage: "arrow.triangle.branch",
                description: Text("Review comments and code changes will appear here.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func reviewDetail(_ item: CodeReviewItem, showsBackButton: Bool = false) -> some View {
        let provider = response.providers.first { $0.id == item.providerId }
        return PullRequestDetailView(
            apiClient: apiClient,
            item: item,
            supportsCommentReplies: provider?.supportsCommentReplies == true,
            showsBackButton: showsBackButton,
            onBack: { selectedReviewID = nil },
            onBeginReview: onBeginReview,
            onLinkChat: onLinkChat,
            onSendReview: onSendReview
        )
        .id(item.reviewReference)
    }

    private var selectedItem: CodeReviewItem? {
        response.items.first { CodeReviewReference(item: $0) == selectedReviewID }
    }

    private var filteredItems: [CodeReviewItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return response.items }
        return response.items.filter { item in
            [item.title, item.repository, item.author, item.providerName]
                .compactMap { $0 }
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    private var requestKey: String {
        [filters.state.rawValue, filters.role.rawValue, filters.providerID ?? "all"].joined(separator: ":")
    }

    private var filterControls: some View {
        VStack(alignment: .leading, spacing: 10) {
#if os(macOS)
            Text("Pull Requests")
                .font(.title2.weight(.semibold))
                .padding(.bottom, 6)
#endif
            HStack(spacing: 10) {
#if os(macOS)
                CapsuleSegmentedControl("Role", selection: $filters.role, values: CodeReviewInboxRoleFilter.allCases,
                                        identifier: { "code-review-role-\($0.rawValue)" }) {
                    Text($0.title)
                }
#else
                Picker("Role", selection: $filters.role) {
                    ForEach(CodeReviewInboxRoleFilter.allCases) { role in
                        Text(role.title).tag(role)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
#endif

                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                }
            }

#if !os(iOS)
            HStack(spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Search pull requests", text: $searchText)
                        .textFieldStyle(.plain)
                    if !searchText.isEmpty {
                        Button { searchText = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(Color.secondary.opacity(0.11), in: RoundedRectangle(cornerRadius: 7))

                inboxActions
            }
#endif
        }
        .padding(12)
    }

    @ViewBuilder
    private var inboxActions: some View {
        let credentialProviders = response.providers.filter(\.supportsHostCredential)

        Menu {
            Picker("State", selection: $filters.state) {
                ForEach(CodeReviewState.allCases) { state in
                    Text(state.title).tag(state)
                }
            }
            if response.providers.count > 1 {
                Divider()
                Picker("Provider", selection: $filters.providerID) {
                    Text("All providers").tag(String?.none)
                    ForEach(response.providers) { provider in
                        Text(provider.displayName).tag(Optional(provider.id))
                    }
                }
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease.circle")
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Filter pull requests")

        if credentialProviders.count == 1, let provider = credentialProviders.first {
            Button {
                credentialProvider = provider
            } label: {
                Image(systemName: "key")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Configure \(provider.displayName) token")
        } else if !credentialProviders.isEmpty {
            Menu {
                ForEach(credentialProviders) { provider in
                    Button(provider.displayName) { credentialProvider = provider }
                }
            } label: {
                Image(systemName: "key")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Configure provider tokens")
        }

#if !os(iOS)
        Button {
            Task { await load() }
        } label: {
            Image(systemName: "arrow.clockwise")
        }
        .buttonStyle(.borderless)
        .disabled(isLoading)
        .accessibilityLabel("Refresh pull requests")
#endif
    }

    @ViewBuilder
    private var content: some View {
        if isLoading && response.items.isEmpty {
            LoadingSkeleton("Loading pull requests…")
        } else if let errorMessage, response.items.isEmpty {
            ContentUnavailableView {
                Label("Couldn’t Load Pull Requests", systemImage: "exclamationmark.triangle")
            } description: {
                VStack(spacing: 8) {
                    Text(errorMessage)
                        .textSelection(.enabled)
                    if let recoveryMessage {
                        Text(recoveryMessage)
                            .foregroundStyle(.secondary)
                    }
                    Text("Server: \(apiClient.baseURL.absoluteString)")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .textSelection(.enabled)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: 560)
            } actions: {
                Button("Try Again") { Task { await load() } }
                    .disabled(isLoading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !isLoading, response.providers.isEmpty {
            ContentUnavailableView(
                "No Pull Request Providers",
                systemImage: "puzzlepiece.extension",
                description: Text("Connect GitHub or install a code-review plugin.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !isLoading, filteredItems.isEmpty {
            ContentUnavailableView(
                "No Pull Requests",
                systemImage: "arrow.triangle.branch",
                description: Text(
                    searchText.isEmpty
                        ? "Nothing matches the selected state, role, and provider."
                        : "Nothing matches your search."
                )
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
#if os(macOS)
            desktopInbox
#else
            List(selection: $selectedReviewID) {
                if !response.failures.isEmpty {
                    Section("Provider issues") {
                        ForEach(response.failures.sorted(by: { $0.key < $1.key }), id: \.key) { entry in
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                                    .frame(width: 18)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(providerName(for: entry.key))
                                        .font(.headline)
                                    Text(entry.value)
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                }
                            }
                            .padding(.vertical, 3)
                        }
                    }
                }

                Section {
                    ForEach(filteredItems, id: \.reviewReference) { item in
                        if horizontalSizeClass == .compact {
                            NavigationLink {
                                reviewDetail(item).mobileScreenBackground()
                            } label: {
                                PullRequestRow(item: item)
                            }
                            .accessibilityIdentifier("code-review-open-\(item.id)")
                        } else {
                            PullRequestRow(item: item).tag(item.reviewReference)
                        }
                    }
                } header: {
                    Text("\(filteredItems.count) pull requests")
                }
            }
            .listStyle(.sidebar)
#endif
        }
    }

#if os(macOS)
    private var desktopInbox: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(response.failures.sorted(by: { $0.key < $1.key }), id: \.key) { entry in
                    Label("\(providerName(for: entry.key)): \(entry.value)", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(theme.colors.statusWarning)
                        .padding(10)
                }
                Text("\(filteredItems.count) pull requests")
                    .font(.caption)
                    .foregroundStyle(theme.colors.textMuted)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                ForEach(filteredItems, id: \.reviewReference) { item in
                    Button { selectedReviewID = item.reviewReference } label: {
                        PullRequestRow(item: item)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(selectedReviewID == item.reviewReference ? theme.colors.surfaceRaised : .clear,
                                        in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("code-review-open-\(item.id)")
                    .accessibilityAddTraits(selectedReviewID == item.reviewReference ? [.isSelected] : [])
                }
            }
            .padding(8)
        }
        .background(theme.colors.background)
        .focusable()
        .focusEffectDisabled()
        .onMoveCommand { direction in
            guard !filteredItems.isEmpty, direction == .up || direction == .down else { return }
            let current = filteredItems.firstIndex { $0.reviewReference == selectedReviewID }
            let next = direction == .down ? min((current ?? -1) + 1, filteredItems.count - 1) : max((current ?? 1) - 1, 0)
            selectedReviewID = filteredItems[next].reviewReference
        }
    }
#endif

    private func providerName(for id: String) -> String {
        response.providers.first(where: { $0.id == id })?.displayName ?? id
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            response = try await apiClient.fetchCodeReviews(
                state: filters.state,
                roles: filters.role.roles,
                providerIDs: filters.providerID.map { [$0] } ?? []
            )
            errorMessage = nil
            recoveryMessage = nil
            if let selectedProviderID = filters.providerID,
               !response.providers.contains(where: { $0.id == selectedProviderID }) {
                filters.providerID = nil
            }
            if let selectedReviewID,
               !response.items.contains(where: { CodeReviewReference(item: $0) == selectedReviewID }) {
                self.selectedReviewID = nil
            }
        } catch {
            errorMessage = error.localizedDescription
            recoveryMessage = recoverySuggestion(for: error)
        }
    }

    private func recoverySuggestion(for error: Error) -> String {
        guard let apiError = error as? APIError else {
            return "Check that Sloppy Core is running and reachable, then try again."
        }
        switch apiError {
        case .httpError(statusCode: 404, _):
            return "The connected Sloppy Core does not expose the Pull Requests API. Update or restart Core so it matches this client."
        case .httpError(statusCode: 401, _), .httpError(statusCode: 403, _):
            return "The server rejected this session. Reconnect the client and verify the code-review account permissions."
        case .decodingFailed:
            return "The client and Core use incompatible response formats. Update or restart both components."
        case .invalidResponse, .httpError:
            return "Check the Core status and server logs, then try again."
        }
    }
}

@MainActor
private struct CodeReviewCredentialSheet: View {
    let apiClient: SloppyAPIClient
    let provider: CodeReviewProviderDescriptor

    @Environment(\.dismiss) private var dismiss
    @FocusState private var isTokenFocused: Bool
    @State private var token = ""
    @State private var status: CodeReviewCredentialStatus?
    @State private var isWorking = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("\(provider.displayName) access")
                    .font(.title3.weight(.semibold))
                Text("Sloppy Core stores your token in its credential store.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            SecureField("Access token", text: $token)
                .appTextField()
                .focused($isTokenFocused)

            if status?.isConfigured == true {
                Label("A token is saved", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
            }

            Spacer(minLength: 0)

            HStack {
                if status?.isConfigured == true {
                    Button("Remove", role: .destructive) { Task { await remove() } }
                        .disabled(isWorking)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .disabled(isWorking)
                Button("Save") { Task { await save() } }
                    .appPrimaryButton()
                    .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isWorking)
            }
        }
        .padding(24)
        .frame(width: 460, height: 300)
        .mobileScreenBackground()
        .task {
            await load()
            isTokenFocused = true
        }
    }

    private func load() async {
        do {
            status = try await apiClient.fetchCodeReviewCredentialStatus(providerID: provider.id)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func save() async {
        isWorking = true
        defer { isWorking = false }
        do {
            status = try await apiClient.saveCodeReviewCredential(providerID: provider.id, token: token)
            token = ""
            errorMessage = nil
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func remove() async {
        isWorking = true
        defer { isWorking = false }
        do {
            status = try await apiClient.deleteCodeReviewCredential(providerID: provider.id)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

@MainActor
private struct PullRequestRow: View {
    let item: CodeReviewItem

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: item.isDraft ? "circle.dashed" : stateImage)
                .foregroundStyle(stateColor)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(item.title)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Spacer(minLength: 6)
                    if let updatedAt = item.updatedAt {
                        Text(updatedAt, format: .relative(presentation: .named))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }

                HStack(spacing: 5) {
                    Text(repositoryLabel)
                    Text("·")
                    Text(item.providerName)
                    if let author = item.author {
                        Text("·")
                        Text(author)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)

                if item.isDraft || item.reviewDecision?.isEmpty == false || !item.labels.isEmpty {
                    HStack(spacing: 5) {
                        if item.isDraft {
                            badge("Draft", color: .secondary)
                        }
                        if let decision = item.reviewDecision, !decision.isEmpty {
                            badge(decision.replacingOccurrences(of: "_", with: " ").capitalized, color: .blue)
                        }
                        ForEach(item.labels.prefix(2), id: \.self) { label in
                            badge(label, color: .secondary)
                        }
                    }
                }
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }

    private var stateImage: String {
        switch item.state {
        case .open, .all: "arrow.triangle.branch"
        case .closed: "xmark.circle"
        case .merged: "arrow.triangle.merge"
        }
    }

    private var repositoryLabel: String {
        guard let number = item.number else { return item.repository }
        return "\(item.repository) #\(number)"
    }

    private var stateColor: Color {
        switch item.state {
        case .open, .all: .green
        case .closed: .red
        case .merged: .blue
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.12), in: Capsule())
    }
}
