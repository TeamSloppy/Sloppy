#if os(iOS)
import SloppyClientCore
import SloppyClientUI
import SloppyFeatureAgents
import SloppyFeatureChat
import SloppyFeatureProjects
import SwiftUI

@MainActor
struct PlatformMainSidebar: View {
    let viewModel: MainViewModel
    let isOverlay: Bool
    let canvasWorkspaceViewModel: CanvasWorkspaceViewModel
    var mobileComposer: @MainActor () -> AnyView = { AnyView(EmptyView()) }
    let navigationDestination: @MainActor (MainSidebarSelection) -> AnyView

    @Environment(\.userInterfaceIdiom) private var idiom
    @Environment(\.theme) private var theme
    @State private var searchText = ""
    @FocusState private var isSearchFocused: Bool
    @State private var isAgentsPresented = false
    @State private var textSearchPresentation: IOSInboxSearchPresentation?
    @State private var presentedProject: IOSProjectPresentation?
    @State private var inboxNavigationPath = NavigationPath()

    var body: some View {
        VStack(spacing: 0) {
            mainTabs
            if idiom == .phone, showsPhoneTabBar {
                IOSCompactPhoneTabBar(
                    selection: viewModel.selectedAppSection,
                    unreadCount: viewModel.attentionInbox.unreadCount,
                    select: selectPhoneTab
                )
            }
        }
        .background(theme.colors.background.ignoresSafeArea())
        .onChange(of: viewModel.sessionDeepLinkNavigationSerial) { _, _ in
            inboxNavigationPath = NavigationPath()
            inboxNavigationPath.append(MainSidebarSelection.chats)
        }
        .refreshable { await viewModel.refreshContent() }
        .fullScreenCover(item: $presentedProject) { presentation in
            IOSProjectModal(project: presentation.project, viewModel: viewModel)
        }
        .sheet(item: $textSearchPresentation) { presentation in
            SessionTextSearchView(endpoints: viewModel.textSearchEndpoints, apiClient: viewModel.apiClient,
                onOpenSession: openSearchSession, query: presentation.query, selected: presentation.selected)
        }
        .sheet(isPresented: $isAgentsPresented) {
            AgentsScreen(apiClient: viewModel.apiClient)
        }
    }

    private var mainTabs: some View {
        @Bindable var viewModel = viewModel
        return TabView(selection: $viewModel.selectedAppSection) {
            Tab("Inbox", systemImage: "tray", value: MainAppSection.chats) {
                NavigationStack(path: $inboxNavigationPath) {
                    inboxContent
                        .navigationDestination(for: MainSidebarSelection.self) { selection in
                            navigationDestination(selection)
                                .mobileScreenBackground()
                                .mobileWorkBrowseNavigationBar()
                                .toolbar(idiom == .phone ? .hidden : .automatic, for: .tabBar)
                        }
                        .mobileScreenBackground()
                        .mobileWorkBrowseNavigationBar()
                        .navigationTitle(viewModel.selectedInstanceTitle)
                        .navigationBarTitleDisplayMode(.large)
                        .toolbarTitleMenu {
                            instanceSelectionMenuContent
                        }
                        .searchable(
                            text: $searchText,
                            placement: .navigationBarDrawer(displayMode: .always),
                            prompt: "Search all messages and projects"
                        )
                        .searchFocused($isSearchFocused)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                settingsButton
                            }

                            ToolbarItem(placement: .topBarTrailing) {
                                newChatToolbarButton
                            }
                        }
                }
                .modifier(IOSComposerContainer(composer: mobileComposer, viewModel: composerViewModel,
                    allowsAutomaticFocus: isChatDestination, usesCompactPhoneTabBar: true))
                .environment(\.isChatComposerInset, true)
            }

            Tab("Attention", systemImage: "bell.badge", value: MainAppSection.attention) {
                NavigationStack {
                    AttentionScreen(inbox: viewModel.attentionInbox)
                        .mobileWorkBrowseNavigationBar()
                        .toolbar(idiom == .phone ? .hidden : .automatic, for: .tabBar)
                }
            }
            .badge(viewModel.attentionInbox.unreadCount)

            Tab("Pull Requests", systemImage: "arrow.triangle.branch", value: MainAppSection.pullRequests) {
                NavigationStack {
                    PullRequestsScreen(
                        apiClient: viewModel.apiClient,
                        onBeginReview: viewModel.beginPullRequestReview,
                    onLinkChat: { detail, session in try await viewModel.linkPullRequestChat(detail, session: session) },
                        onSendReview: { detail, submission in try await viewModel.sendPullRequestReview(detail, submission: submission) }
                    )
                    .mobileWorkBrowseNavigationBar()
                    .toolbar(idiom == .phone ? .hidden : .automatic, for: .tabBar)
                }
            }

            Tab("Today", systemImage: "calendar", value: MainAppSection.today) {
                NavigationStack {
                    TodayPlannerScreen(apiClient: viewModel.apiClient)
                        .mobileScreenBackground()
                        .mobileWorkBrowseNavigationBar()
                }
                .toolbar(idiom == .phone ? .hidden : .automatic, for: .tabBar)
            }

            Tab("Workspace", systemImage: "square.grid.2x2", value: MainAppSection.workspace) {
                if idiom == .phone {
                    NavigationStack {
                        CanvasWorkspaceSurface(viewModel: canvasWorkspaceViewModel)
                            .mobileWorkBrowseNavigationBar()
                    }
                    .mobileScreenBackground()
                    .modifier(IOSComposerContainer(composer: mobileComposer, viewModel: composerViewModel,
                        usesCompactPhoneTabBar: true))
                } else {
                    Color.clear.mobileScreenBackground()
                }
            }
        }
        .toolbar(idiom == .phone ? .hidden : .automatic, for: .tabBar)
        .background(theme.colors.background.ignoresSafeArea())
    }

    private var showsPhoneTabBar: Bool {
        switch viewModel.selectedAppSection {
        case .chats:
            !isChatDestination && !composerViewModel.isMobileComposerExpanded && !isSearchFocused
        case .workspace:
            !composerViewModel.isMobileComposerExpanded
        default:
            true
        }
    }

    private func selectPhoneTab(_ section: MainAppSection) {
        if section == .chats, viewModel.selectedAppSection == section {
            inboxNavigationPath = NavigationPath()
        } else {
            viewModel.selectAppSection(section)
        }
    }

    private var composerViewModel: ChatScreenViewModel {
        guard let tabID = viewModel.selectedTabID, let state = viewModel.tabStates[tabID] else {
            return viewModel.chatViewModel
        }
        if let chat = state.chatState { return chat.viewModel }
        if let project = state.projectKanbanState, project.selectedSection == .chats {
            return project.chatViewModel
        }
        return viewModel.chatViewModel
    }

    private var isChatDestination: Bool {
        guard !inboxNavigationPath.isEmpty, let tabID = viewModel.selectedTabID,
              let tabState = viewModel.tabStates[tabID] else { return false }
        return tabState.chatState != nil || tabState.projectKanbanState?.selectedSection == .chats
    }

    @ViewBuilder
    private var inboxContent: some View {
        if normalizedSearchQuery.isEmpty {
            IOSInboxHome(
                viewModel: viewModel,
                onOpenAgents: { isAgentsPresented = true },
                onOpenProject: { presentedProject = IOSProjectPresentation(project: $0) }
            )
        } else {
            IOSInboxSearchResults(
                query: normalizedSearchQuery,
                sessions: viewModel.sidebarSessionCatalog,
                projects: viewModel.projects,
                endpoints: viewModel.textSearchEndpoints,
                apiClient: viewModel.apiClient,
                onOpenSession: { session in
                    viewModel.openSessionChatTab(session)
                    showInboxChat()
                },
                onOpenMessage: { presentTextSearch(selected: $0) },
                onSearchText: { presentTextSearch() },
                onOpenProject: {
                    searchText = ""
                    presentedProject = IOSProjectPresentation(project: $0)
                }
            )
        }
    }

    private var normalizedSearchQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func presentTextSearch(selected: LocatedTextSearchHit? = nil) {
        textSearchPresentation = .init(query: normalizedSearchQuery, selected: selected)
    }

    private func openSearchSession(_ item: LocatedTextSearchHit) {
        guard item.hit.agentId != nil else { return }
        viewModel.openTextSearchSession(item)
        showInboxChat()
    }

    private func showInboxChat() {
        searchText = ""
        inboxNavigationPath = NavigationPath()
        inboxNavigationPath.append(MainSidebarSelection.chats)
    }

    private var settingsButton: some View {
        Button {
            viewModel.onOpenSettings(.general)
        } label: {
            Image(systemName: "gearshape")
        }
        .accessibilityLabel("Open settings")
        .accessibilityIdentifier("inbox.settings")
    }

    @ViewBuilder
    private var instanceSelectionMenuContent: some View {
        Button {
            viewModel.selectInstance(.all)
        } label: {
            if viewModel.settings.instanceSelection == .all {
                Label("All", systemImage: "checkmark")
            } else {
                Label("All", systemImage: "square.stack.3d.up")
            }
        }

        Divider()

        ForEach(viewModel.settings.discoveredInstances) { instance in
            Button {
                viewModel.selectInstance(.instance(instance.id))
            } label: {
                let isSelected = viewModel.settings.instanceSelection == .instance(instance.id)
                Label(
                    instance.displayName,
                    systemImage: isSelected ? "checkmark" : instance.isLocal ? "desktopcomputer" : "network"
                )
            }
        }
    }

    private var newChatToolbarButton: some View {
        Button(action: openNewChatComposer) {
            Image(systemName: "square.and.pencil")
        }
        .accessibilityLabel("New chat")
        .accessibilityIdentifier("inbox.new-chat")
    }

    private func openNewChatComposer() {
        viewModel.selectNewChat()
        inboxNavigationPath.append(MainSidebarSelection.chats)
        guard !viewModel.isNewChatInstancePickerPresented else {
            return
        }
        Task { @MainActor in
            await Task.yield()
            viewModel.requestSelectedComposerFocus()
        }
    }
}

private struct IOSCompactPhoneTabBar: View {
    private struct Item {
        let section: MainAppSection
        let title: LocalizedStringKey
        let icon: String
        let selectedIcon: String
    }

    let selection: MainAppSection
    let unreadCount: Int
    let select: (MainAppSection) -> Void

    @Environment(\.theme) private var theme
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @GestureState private var dragX: CGFloat?
    @GestureState private var pressX: CGFloat?
    @State private var showsHeldGlass = false

    private let items = [
        Item(section: .chats, title: "Inbox", icon: "tray", selectedIcon: "tray.fill"),
        Item(section: .today, title: "Today", icon: "calendar", selectedIcon: "calendar"),
        Item(section: .attention, title: "Attention", icon: "bell", selectedIcon: "bell.fill"),
        Item(section: .pullRequests, title: "Pull Requests", icon: "arrow.triangle.branch", selectedIcon: "arrow.triangle.branch"),
        Item(section: .workspace, title: "Workspace", icon: "square.grid.2x2", selectedIcon: "square.grid.2x2.fill"),
    ]
    private let step: CGFloat = 48
    private let hitHeight: CGFloat = 44

    var body: some View {
        let ordered = layoutDirection == .rightToLeft ? Array(items.reversed()) : items
        let selectedIndex = ordered.firstIndex { $0.section == selection }
        let heldX = showsHeldGlass ? pressX : nil
        let highlightX = dragX ?? heldX
        let previewIndex = highlightX.map { index(at: $0, count: ordered.count) } ?? selectedIndex

        HStack(spacing: 0) {
            ForEach(items, id: \.section) { item in
                tab(item, highlighted: previewIndex.map { ordered[$0].section == item.section } ?? false)
            }
        }
        .background(alignment: .center) {
            if let x = highlightX ?? selectedIndex.map({ center(of: $0) }) {
                Group {
                    if heldX != nil, !reduceTransparency {
                        Color.clear
                            .frame(width: 42, height: 36)
                            .glassEffect(.regular, in: .capsule)
                    } else {
                        Capsule().fill(theme.colors.textPrimary.opacity(0.10 as Double))
                    }
                }
                    .frame(width: 42, height: 36)
                    .offset(x: clamped(x, count: ordered.count) - CGFloat(ordered.count) * step / 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(
            DragGesture(minimumDistance: 8)
                .updating($dragX) { value, state, transaction in
                    guard abs(value.translation.width) > abs(value.translation.height) else { return }
                    transaction.animation = nil
                    state = value.location.x
                }
                .onEnded { value in
                    guard abs(value.translation.width) > abs(value.translation.height) else { return }
                    let destination = ordered[index(at: value.location.x, count: ordered.count)].section
                    if destination != selection { select(destination) }
                }
        )
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .updating($pressX) { value, state, _ in state = value.startLocation.x }
        )
        // A completed hold is feedback only, not a button activation on release.
        .highPriorityGesture(LongPressGesture(minimumDuration: 0.45, maximumDistance: 8).onEnded { _ in })
        .task(id: pressX != nil) {
            showsHeldGlass = false
            guard pressX != nil else { return }
            do {
                try await Task.sleep(for: .milliseconds(450))
                // A swipe that already started should keep its usual appearance.
                guard dragX == nil, pressX != nil else { return }
                showsHeldGlass = true
            } catch is CancellationError {
                // The finger was lifted or the tab bar disappeared.
            } catch {
                return
            }
        }
        .animation(reduceMotion || dragX != nil ? nil : .snappy(duration: 0.22), value: selection)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("App tabs")
    }

    private func center(of index: Int) -> CGFloat { (CGFloat(index) + 0.5) * step }

    private func clamped(_ x: CGFloat, count: Int) -> CGFloat {
        min(max(x, center(of: 0)), center(of: count - 1))
    }

    private func index(at x: CGFloat, count: Int) -> Int {
        Int(clamped(x, count: count) / step)
    }

    private func tab(_ item: Item, highlighted: Bool) -> some View {
        let badgeCount = item.section == .attention ? unreadCount : 0
        return Button {
            select(item.section)
        } label: {
            Image(systemName: highlighted ? item.selectedIcon : item.icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(highlighted ? theme.colors.textPrimary : theme.colors.textSecondary)
                .overlay(alignment: .topTrailing) {
                    if badgeCount > 0 {
                        Text(badgeCount > 99 ? "99+" : badgeCount.formatted())
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .background(.red, in: Capsule())
                            .offset(x: 12, y: -7)
                            .accessibilityHidden(true)
                    }
                }
                .frame(width: step, height: hitHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.title)
        .accessibilityValue(badgeCount > 0 ? Text("\(badgeCount) unread") : Text(""))
        .accessibilityAddTraits(selection == item.section ? .isSelected : [])
        .accessibilityIdentifier("app-tab.\(item.section.rawValue)")
    }
}

@MainActor
struct IOSComposerContainer: ViewModifier {
    let composer: @MainActor () -> AnyView
    let viewModel: ChatScreenViewModel
    var allowsAutomaticFocus = false
    var usesCompactPhoneTabBar = false
    @Environment(\.userInterfaceIdiom) private var idiom
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var showsApprovalToast = false

    func body(content: Content) -> some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottom) {
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentMargins(.bottom, (viewModel.composerPanelHeight ?? (idiom == .phone ? ChatComposerView.phonePanelHeight : ChatComposerView.panelHeight)) + (idiom == .phone ? theme.spacing.s : 24), for: .scrollContent)
                    .overlay {
                        if viewModel.isMobileComposerExpanded {
                            Color.black.opacity(0.35)
                                .ignoresSafeArea(edges: .top)
                                .contentShape(Rectangle())
                                .onTapGesture { viewModel.dismissComposerFocus() }
                                .accessibilityLabel("Dismiss composer")
                                .accessibilityIdentifier("chat.composer.dimming")
                        }
                    }
                if idiom == .phone {
                    composer()
                        .background(alignment: .bottom) {
                            if !viewModel.isMobileComposerExpanded {
                                composerEdgeBackdrop(bottomInset: allowsAutomaticFocus ? geometry.safeAreaInsets.bottom : 0)
                            }
                        }
                        .environment(\.allowsAutomaticComposerFocus, allowsAutomaticFocus)
                        .environment(\.mobileComposerAvailableHeight, max(196, geometry.size.height - theme.spacing.s))
                } else {
                    ChatComposerOverlay(viewModel: viewModel, contentWidth: ChatComposerView.desktopPanelWidth,
                        composerBottomInset: 24, tabs: [], tabActions: nil)
                        .environment(\.allowsAutomaticComposerFocus, allowsAutomaticFocus)
                        .accessibilityIdentifier("chat.composer.desktop-container")
                }
            }
        }
        .overlay(alignment: .top) {
            if showsApprovalToast, viewModel.approvalModeErrorMessage != nil, !viewModel.isWorkerSession {
                HStack(spacing: 8) {
                    Label("Approval mode unavailable", systemImage: "exclamationmark.triangle")
                        .font(.footnote.weight(.medium))
                        .lineLimit(2)
                    Button("Retry") { viewModel.reloadApprovalMode() }
                        .font(.footnote.weight(.semibold))
                        .frame(minHeight: 44)
                    Button("Dismiss", systemImage: "xmark") { showsApprovalToast = false }
                        .labelStyle(.iconOnly)
                        .frame(width: 44, height: 44)
                }
                .padding(.horizontal, 12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("chat.composer.approval-toast")
            }
        }
        .onChange(of: viewModel.approvalModeErrorMessage, initial: true) { _, error in
            showsApprovalToast = error != nil
        }
        .onChange(of: ObjectIdentifier(viewModel)) { _, _ in
            showsApprovalToast = viewModel.approvalModeErrorMessage != nil
        }
        .background(theme.colors.background.ignoresSafeArea())
        .toolbar((idiom == .phone && usesCompactPhoneTabBar) || viewModel.isMobileComposerExpanded ? .hidden : .automatic, for: .tabBar)
    }

    private func composerEdgeBackdrop(bottomInset: CGFloat) -> some View {
        let panelHeight = viewModel.composerPanelHeight ?? ChatComposerView.phonePanelHeight
        let coveredHeight = panelHeight + theme.spacing.s + bottomInset
        let fadeHeight: CGFloat = 24
        let height = coveredHeight + fadeHeight
        // The capsule provides the glass. Outside it, blend into the canvas
        // instead of stacking a second material that brightens the whole row.
        return LinearGradient(
            stops: [
                .init(color: theme.colors.background.opacity(0 as Double), location: 0),
                .init(color: theme.colors.background.opacity(Double(reduceTransparency ? 1 : 0.08)), location: fadeHeight / height),
                .init(color: theme.colors.background, location: (fadeHeight + panelHeight) / height),
                .init(color: theme.colors.background, location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: height)
        .offset(y: bottomInset)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

@MainActor
private struct IOSInboxHome: View {
    let viewModel: MainViewModel
    let onOpenAgents: @MainActor () -> Void
    let onOpenProject: @MainActor (APIProjectRecord) -> Void
    @State private var selectedStatus: IOSInboxTaskStatus?

    @Environment(\.theme) private var theme

    private var workingCount: Int {
        viewModel.projects.reduce(0) { $0 + (ProjectTaskInboxStatus.working.count(in: $1) ?? 0) }
    }

    private var attentionCount: Int {
        viewModel.projects.reduce(0) { $0 + (ProjectTaskInboxStatus.attention.count(in: $1) ?? 0) }
    }

    private var reviewCount: Int {
        viewModel.projects.reduce(0) { $0 + (ProjectTaskInboxStatus.review.count(in: $1) ?? 0) }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: theme.spacing.xl) {
                inboxGrid
                projectsSection
                chatsSection
            }
            .padding(.horizontal, theme.spacing.m)
            .padding(.bottom, theme.spacing.m)
        }
        .background(theme.colors.background)
        .navigationDestination(item: $selectedStatus) { status in
            IOSInboxTaskList(status: status, viewModel: viewModel)
        }
    }

    private var inboxGrid: some View {
        LazyVGrid(
            columns: [
                GridItem(.flexible(), spacing: theme.spacing.s),
                GridItem(.flexible(), spacing: theme.spacing.s),
            ],
            spacing: theme.spacing.s
        ) {
            Button(action: onOpenAgents) {
                IOSInboxMetricCard(
                    title: "All Agents",
                    count: viewModel.chatViewModel.agents.count,
                    systemImage: "paperplane.fill",
                    tint: theme.colors.accent
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("inbox.all-agents")

            Button { selectedStatus = .working } label: {
                IOSInboxMetricCard(
                    title: "Working",
                    count: workingCount,
                    systemImage: "circle.hexagongrid.fill",
                    tint: theme.colors.accent
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("inbox.working")

            Button { selectedStatus = .attention } label: {
                IOSInboxMetricCard(
                    title: "Needs Attention",
                    count: attentionCount,
                    systemImage: "bell.badge",
                    tint: theme.colors.accent
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("inbox.attention")

            Button { selectedStatus = .review } label: {
                IOSInboxMetricCard(
                    title: "In Review",
                    count: reviewCount,
                    systemImage: "checkmark.circle",
                    tint: theme.colors.accent
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("inbox.review")
        }
    }

    private var projectsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Projects")
                .font(.title3)
                .foregroundStyle(theme.colors.textMuted)
                .padding(.bottom, theme.spacing.s)

            if viewModel.projects.isEmpty {
                Text("No projects yet")
                    .foregroundStyle(theme.colors.textMuted)
                    .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
            } else {
                ForEach(viewModel.projects, id: \.storageID) { project in
                    Button { onOpenProject(project) } label: {
                        IOSInboxProjectRow(
                            title: project.name,
                            subtitle: viewModel.instanceTitle(for: project.sourceInstanceID),
                            systemImage: project.semanticIconName,
                            showsDisclosure: true
                        )
                    }
                    .buttonStyle(.plain)

                    Divider()
                        .padding(.leading, 48)
                }
            }

            Button(action: viewModel.presentProjectCreator) {
                IOSInboxProjectRow(
                    title: "Add Project",
                    systemImage: "plus",
                    showsDisclosure: false
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("inbox.add-project-row")
        }
    }

    private var chatsSection: some View {
        SidebarRecentsList(
            viewModel: viewModel,
            sectionTitle: "Chats"
        )
            .padding(.horizontal, -theme.spacing.xs)
    }
}

private struct IOSInboxMetricCard: View {
    let title: String
    let count: Int
    let systemImage: String
    let tint: Color

    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.m) {
            Image(systemName: systemImage)
                .font(.title2)
                .foregroundStyle(tint)

            Spacer(minLength: 0)

            HStack(spacing: 4) {
                Text(title)
                    .foregroundStyle(theme.colors.textPrimary)
                Text(count.formatted())
                    .foregroundStyle(theme.colors.textMuted)
            }
            .font(.headline)
            .lineLimit(2)
            .minimumScaleFactor(0.8)
        }
        .padding(theme.spacing.m)
        .frame(maxWidth: .infinity, minHeight: 126, alignment: .leading)
        .background(theme.colors.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(theme.colors.border, lineWidth: theme.borders.thin)
        }
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

private struct IOSInboxProjectRow: View {
    let title: String
    var subtitle: String? = nil
    let systemImage: String
    let showsDisclosure: Bool

    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: theme.spacing.m) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(theme.colors.textMuted)
                .frame(width: 30)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.title3)
                    .foregroundStyle(theme.colors.textPrimary)
                    .lineLimit(1)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(theme.colors.textMuted)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: theme.spacing.s)

            if showsDisclosure {
                Image(systemName: "chevron.right")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(theme.colors.textMuted)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 64)
        .contentShape(Rectangle())
    }
}

private struct IOSProjectPresentation: Identifiable {
    let project: APIProjectRecord
    var id: String { project.storageID }
}

@MainActor
private struct IOSProjectModal: View {
    let project: APIProjectRecord
    let viewModel: MainViewModel
    @State private var state: ProjectKanbanTabState
    @Environment(\.dismiss) private var dismiss

    init(project: APIProjectRecord, viewModel: MainViewModel) {
        self.project = project
        self.viewModel = viewModel
        _state = State(initialValue: viewModel.projectModeState(for: project))
    }

    var body: some View {
        ProjectModeView(
            project: project,
            state: state,
            rootSafeAreaInsets: EdgeInsets(),
            onSelectSection: { viewModel.selectProjectModeSection($0, project: project) },
            onOpenTask: { _ in },
            onOpenTaskChat: { task in
                viewModel.openTaskChatTab(project: project, task: task, fallbackAgentId: nil)
                viewModel.selectAppSection(.chats)
                viewModel.sessionDeepLinkNavigationSerial += 1
                dismiss()
            }
        )
        .environment(\.isChatComposerInset, true)
        .task { viewModel.activateProjectModeSection(state.selectedSection, project: project, state: state) }
    }
}

private typealias IOSInboxTaskStatus = ProjectTaskInboxStatus

@MainActor
private struct IOSInboxTaskList: View {
    let status: IOSInboxTaskStatus
    let viewModel: MainViewModel
    @State private var inbox: ProjectTaskInbox
    @Environment(\.theme) private var theme

    init(status: IOSInboxTaskStatus, viewModel: MainViewModel) {
        self.status = status
        self.viewModel = viewModel
        _inbox = State(initialValue: ProjectTaskInbox(status: status, fetchProject: { project in
            try await viewModel.fetchInboxProject(project)
        }))
    }

    var body: some View {
        List {
            if !inbox.errors.isEmpty {
                Section("Could not load some projects") {
                    ForEach(inbox.errors, id: \.self) { error in
                        Text(error).foregroundStyle(theme.colors.textSecondary)
                            .accessibilityIdentifier("inbox.tasks.error")
                    }
                }
            }
            ForEach(inbox.projects, id: \.storageID) { project in
                Section {
                    ForEach((project.tasks ?? []).filter(status.matches), id: \.id) { task in
                        NavigationLink {
                            IOSInboxTaskDetail(project: project, taskID: task.id, viewModel: viewModel)
                        } label: {
                            ProjectTaskInboxRow(
                                task: task,
                                actorName: actorName(for: task, in: project),
                                attention: attention(for: task, in: project)
                            )
                        }
                        .listRowBackground(theme.colors.background)
                        .accessibilityIdentifier("inbox.open-task.\(task.id)")
                    }
                } header: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(project.name).font(.headline).textCase(nil)
                        if let instance = viewModel.instanceTitle(for: project.sourceInstanceID) {
                            Text(instance).font(.caption)
                        }
                    }
                    .foregroundStyle(theme.colors.textSecondary)
                }
            }
        }
        .listStyle(.plain)
        .tint(theme.colors.textPrimary)
        .overlay {
            if inbox.projects.isEmpty && (!inbox.hasLoaded || inbox.isLoading) {
                ProgressView("Loading tasks…")
                    .accessibilityIdentifier("inbox.tasks.loading")
            } else if inbox.projects.isEmpty && inbox.errors.isEmpty {
                ContentUnavailableView("No tasks", systemImage: "checklist", description: Text("There are no tasks in this status."))
            }
        }
        .task { await inbox.refresh(projects: viewModel.projects) }
        .refreshable {
            await viewModel.loadProjects(force: true)
            await inbox.refresh(projects: viewModel.projects)
        }
        .mobileScreenBackground()
        .navigationTitle(status.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func attention(for task: APIProjectTask, in project: APIProjectRecord) -> ProactiveFinding? {
        let endpoint = project.sourceInstanceID.flatMap(viewModel.endpoint(for:)) ?? viewModel.endpoint
        guard endpoint == viewModel.endpoint else { return nil }
        return viewModel.attentionInbox.findings.first {
            $0.source.projectId == project.id && $0.source.taskId == task.id && $0.isActiveAttention(at: Date())
        }
    }

    private func actorName(for task: APIProjectTask, in project: APIProjectRecord) -> String? {
        let endpoint = project.sourceInstanceID.flatMap(viewModel.endpoint(for:)) ?? viewModel.endpoint
        guard endpoint == viewModel.endpoint else { return nil }
        let id = task.claimedActorId ?? task.claimedAgentId ?? task.actorId
        return viewModel.chatViewModel.agents.first { $0.id == id }?.displayName
    }
}

@MainActor
private struct IOSInboxTaskDetail: View {
    let project: APIProjectRecord
    let taskID: String
    let viewModel: MainViewModel
    @State private var detail: TaskDetailViewModel
    @Environment(\.dismiss) private var dismiss

    init(project: APIProjectRecord, taskID: String, viewModel: MainViewModel) {
        self.project = project
        self.taskID = taskID
        self.viewModel = viewModel
        let endpoint = project.sourceInstanceID.flatMap(viewModel.endpoint(for:)) ?? viewModel.endpoint
        _detail = State(initialValue: TaskDetailViewModel(apiClient: SloppyAPIClient(endpoint: endpoint)))
    }

    var body: some View {
        TaskDetailView(
            viewModel: detail,
            projectId: project.id,
            taskId: taskID,
            onClose: { dismiss() },
            onTaskChanged: { await viewModel.loadProjects(force: true) }
        )
        .mobileScreenBackground()
        .navigationTitle(project.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview("iOS Sidebar") {
    PlatformMainSidebar(
        viewModel: .preview(),
        isOverlay: false,
        canvasWorkspaceViewModel: CanvasWorkspaceViewModel(),
        navigationDestination: { _ in AnyView(EmptyView()) }
    )
}
#endif
