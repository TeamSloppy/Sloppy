import SwiftUI
import SloppyClientCore
import SloppyClientUI
import SloppyFeatureChat
import SloppyFeatureSettings
import SloppyFeatureAgents

@MainActor
struct RootShellView: View {
    @State var viewModel: RootShellViewModel
    #if os(macOS)
    @State private var migrationOffer = false
    @State private var offeredMigrationSources: [MigrationSource] = []
    @State private var backendInstallation = BackendInstallationModel()
    @Environment(\.openWindow) private var openWindow
    #endif

    #if os(macOS)
    private var migrationReady: Bool {
        if case .chat = viewModel.appState { return true }
        return false
    }
    #endif

    init() {
        self._viewModel = State(initialValue: RootShellViewModel())
    }

    init(viewModel: RootShellViewModel) {
        self._viewModel = State(initialValue: viewModel)
    }

    var body: some View {
        Group {
            if !viewModel.launchPreferences.hasCompletedWelcome {
                WelcomeScreen(onChoose: viewModel.completeWelcome)
            } else {
            #if os(macOS)
            if backendInstallation.blocksApp && !viewModel.showsStandaloneBrowser && viewModel.appState == .splash {
                BackendInstallationView(model: backendInstallation)
            } else {
                RootShellContent(viewModel: viewModel)
            }
            #elseif os(iOS)
            if viewModel.launchPreferences.mode == .local {
                LocalWorkspaceScreen(
                    onConnect: { viewModel.completeWelcome(mode: .instance) },
                    onBrowse: viewModel.useAsBrowser
                )
            } else {
                RootShellContent(viewModel: viewModel)
            }
            #else
            RootShellContent(viewModel: viewModel)
            #endif
            }
        }
            .environment(viewModel)
            .desktopScreenStyle()
            .mobileScreenBackground()
        #if os(visionOS)
            .theme(.sloppyDark)
            .preferredColorScheme(.dark)
        #else
            .theme(viewModel.settings.colorScheme.appTheme)
#if os(iOS)
            .modifier(MobileBrowserChromeSchemeModifier(fallback: viewModel.settings.colorScheme.systemColorScheme,
                allowsPageScheme: viewModel.presentedSettings == nil && viewModel.presentedProactivity == nil
                    && viewModel.consoleConnectionCode == nil && !viewModel.showsCloudConnectionSetup))
#else
            .preferredColorScheme(viewModel.settings.colorScheme.systemColorScheme)
#endif
        #endif
            .injectSafeAreaInsets()
            .background {
                #if os(macOS)
                TransparentWindowConfigurationView { window in
                    viewModel.configureDesktopWindow(window)
                }
                #endif
            }
            .sheet(item: $viewModel.consoleConnectionCode) { code in
                ConsoleConnectionSetupView(settings: viewModel.settings, autoConnect: false, connectionCode: code, onConnected: { url in
                    viewModel.consoleConnectionCode = nil
                    viewModel.startCloudConnected(url: url)
                }, onSelfHosted: { viewModel.consoleConnectionCode = nil })
            }
            .sheet(isPresented: $viewModel.showsCloudConnectionSetup) {
                ConsoleConnectionSetupView(settings: viewModel.settings, autoConnect: false, isWorkspaceSheet: true,
                    onConnected: { url in
                        viewModel.showsCloudConnectionSetup = false
                        viewModel.startCloudConnected(url: url)
                    }, onSelfHosted: { viewModel.showsCloudConnectionSetup = false })
#if os(macOS)
                    .frame(width: 520, height: 660)
#endif
            }
            .onOpenURL { url in
                viewModel.handleDeepLink(url)
            }
            .modifier(BrowserHandoffModifier(root: viewModel))
            .task {
                await viewModel.observeAuthenticationRequirements()
            }
            #if os(macOS)
            .task(id: migrationReady) {
                guard migrationReady else { return }
                offeredMigrationSources = ClientMigrationController.newSources()
                migrationOffer = !offeredMigrationSources.isEmpty
                if migrationOffer { ClientMigrationController.markOffered(offeredMigrationSources) }
            }
            .alert("Bring your work to Sloppy", isPresented: $migrationOffer) {
                Button("Import data") {
                    ClientMigrationController.markOffered(offeredMigrationSources)
                    viewModel.presentSettings(.migrations)
                }
                Button("Later", role: .cancel) { ClientMigrationController.markOffered(offeredMigrationSources) }
            } message: {
                Text(offeredMigrationSources.contains(where: { !$0.readable }) ? "Import your previous assistant data by choosing its folder to allow access on this Mac." : "Found " + offeredMigrationSources.map { $0.kind.rawValue.capitalized }.joined(separator: ", ") + ". Import skills, MCP, conversations and memory from this Mac.")
            }
            .task(id: viewModel.launchPreferences.hasCompletedWelcome && !viewModel.showsStandaloneBrowser) {
                guard viewModel.launchPreferences.hasCompletedWelcome, !viewModel.showsStandaloneBrowser else { return }
                await ManagedRemoteHostManager.shared.startIfNeeded(
                    localCoreURL: viewModel.settings.baseURL
                )
            }
            #endif
            #if os(macOS)
            .task(id: viewModel.launchPreferences.hasCompletedWelcome && !viewModel.showsStandaloneBrowser) {
                viewModel.configureMainWindowOpener {
                    openWindow(id: "main")
                }
                guard viewModel.launchPreferences.hasCompletedWelcome, !viewModel.showsStandaloneBrowser else { return }
                backendInstallation.checkIfNeeded()
            }
            #endif
    }
}

@MainActor
private struct RootShellContent: View {
    @State var viewModel: RootShellViewModel
    @Environment(\.safeAreaInsets) private var safeAreaInsets
    @Environment(\.theme) private var theme
    #if os(macOS)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #endif

    var body: some View {
        @Bindable var rootViewModel = viewModel

        return ZStack(alignment: .topLeading) {
            #if os(macOS)
            theme.colors.background
                .ignoresSafeArea()
            #else
            theme.colors.background
                .ignoresSafeArea()
            #endif

#if os(iOS)
            MobileRootShellView(root: rootViewModel, safeAreaInsets: safeAreaInsets) {
                mobileConnectionContent
            }
#else
            if rootViewModel.showsStandaloneBrowser {
                StandaloneBrowserShell(root: rootViewModel)
            } else {
            switch rootViewModel.appState {
            case .splash:
                SplashScreen(settings: rootViewModel.settings) { result in
                    switch result {
                    case .connected(let url):
                        rootViewModel.connect(to: url)
                    case .managed:
                        rootViewModel.connectManagedRemote()
                    case .needsSetup:
                        rootViewModel.showConnectionSetup()
                        #if !os(macOS)
                        rootViewModel.autoConnectCloud = true
                        #endif
                    }
                }

            case .connectionSetup:
                if rootViewModel.connectionSetupRequested {
                ConnectionSetupView(
                    settings: rootViewModel.settings,
                    onConnected: { url in
                        rootViewModel.connect(to: url)
                    },
                    onScannedCode: rootViewModel.handleDeepLink,
                    onCloudConnected: rootViewModel.startCloudConnected,
                    autoConnectCloud: rootViewModel.autoConnectCloud,
                    onBrowse: rootViewModel.useAsBrowser
                )
                } else {
                    AgentConnectionStatusView(root: rootViewModel, onConfigure: rootViewModel.showConnectionSetup)
                }

            case .authentication(let url, let challenge, let message):
                AuthenticationScreen(
                    baseURL: url,
                    challenge: challenge,
                    initialMessage: message,
                    onAuthenticated: { authenticatedURL in
                        rootViewModel.startConnected(url: authenticatedURL)
                    },
                    onScannedCode: rootViewModel.handleDeepLink,
                    onChooseServer: {
                        rootViewModel.showConnectionSetup()
                    }
                )

            case .pairing:
                MainLoadingView()

            case .chat:
                MainView(
                    endpoint: rootViewModel.settings.activeInstanceEndpoint,
                    settings: rootViewModel.settings,
                    connectionMonitor: rootViewModel.connectionMonitor,
                    rootSafeAreaInsets: safeAreaInsets,
                    onOpenSettings: { destination in
                        rootViewModel.presentSettings(destination)
                    },
                    onOpenWorkspace: {
                        rootViewModel.showsCloudConnectionSetup = true
                    },
                    menuBarQuickActionRequest: rootViewModel.menuBarQuickActionRequest,
                    onConsumeMenuBarQuickAction: rootViewModel.consumeMenuBarAction,
                    deepLinkRequest: rootViewModel.appDeepLinkRequest,
                    onConsumeDeepLink: rootViewModel.consumeDeepLink,
                    approvalRequiredSessionIDs: rootViewModel.pendingApprovalSessionIDs,
                    browserWorkspace: rootViewModel.browserWorkspace,
                    onBrowserTextAnnotationTarget: rootViewModel.makeBrowserTextAnnotationReceiver
                )
                .safeAreaInset(edge: .top, spacing: 0) {
                    BackendUpdateReminder(endpoint: rootViewModel.settings.activeInstanceEndpoint)
                        .id(rootViewModel.settings.activeInstanceEndpoint.cacheNamespace)
                }
                .id(rootViewModel.settings.instanceDirectoryKey + ":" + rootViewModel.settings.activeInstanceEndpoint.cacheNamespace)
#if os(macOS)
                .task(id: rootViewModel.settings.activeInstanceEndpoint) {
                    let endpoint = rootViewModel.settings.activeInstanceEndpoint
                    let monitor = rootViewModel.connectionMonitor
                    if monitor.endpoint != endpoint {
                        monitor.start(endpoint: endpoint)
                    }
                }
#endif
            }
            }
#endif

            #if os(macOS)
            WindowDragHandleStrip(height: max(0, safeAreaInsets.top))
                .frame(height: max(0, safeAreaInsets.top))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .allowsHitTesting(false)
            #endif
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        #if os(macOS)
        .overlay(alignment: .top) { desktopNotificationOverlay }
        #else
        .overlay(alignment: .topLeading) {
            if let banner = rootViewModel.activeBanner {
                NotificationBanner(item: banner)
                    .onTapGesture { rootViewModel.openActiveNotification() }
                    .frame(width: 320)
                    .padding(theme.spacing.m)
            }
        }
        #endif
        .onAppear {
            rootViewModel.startDesktopWindowIntegration()
        }
        .onChange(of: rootViewModel.settings.windowCloseBehavior) { _, _ in
            rootViewModel.applyDesktopWindowCloseBehavior()
        }
        #if os(iOS)
        .fullScreenCover(item: $rootViewModel.presentedSettings) { destination in
            settingsPresentation(for: destination, viewModel: rootViewModel)
        }
        #else
        .sheet(item: $rootViewModel.presentedSettings) { destination in
            settingsPresentation(for: destination, viewModel: rootViewModel)
        }
        #endif
        .sheet(item: $rootViewModel.presentedProactivity) { presentation in
            NavigationStack {
                AgentProactivityScreen(agentID: presentation.agentID, apiClient: SloppyAPIClient(baseURL: rootViewModel.settings.baseURL), initialFindingID: presentation.findingID)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { rootViewModel.presentedProactivity = nil }
                        }
                    }
            }
            .frame(minWidth: 320, minHeight: 500)
        }
    }

    #if os(macOS)
    private var desktopNotificationOverlay: some View {
        let open: (() -> Void)? = viewModel.activeBannerURL == nil ? nil : { viewModel.openActiveNotification() }
        return ZStack {
            if let banner = viewModel.activeBanner {
                NotificationBanner(item: banner, onOpen: open, onDismiss: { viewModel.dismissActiveNotification() })
                    .frame(maxWidth: 420)
                    .padding(theme.spacing.m)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: viewModel.activeBanner != nil)
    }
    #endif

#if os(iOS)
    @ViewBuilder
    private var mobileConnectionContent: some View {
        switch viewModel.appState {
        case .splash, .pairing:
            AgentConnectionStatusView(root: viewModel, onConfigure: viewModel.showConnectionSetup)
        case .connectionSetup:
            if viewModel.connectionSetupRequested {
            ConnectionSetupView(settings: viewModel.settings, onConnected: viewModel.connect,
                onScannedCode: viewModel.handleDeepLink, onCloudConnected: viewModel.startCloudConnected,
                autoConnectCloud: viewModel.autoConnectCloud, onBrowse: viewModel.useAsBrowser,
                onUseLocal: { viewModel.completeWelcome(mode: .local) })
            } else {
                AgentConnectionStatusView(root: viewModel, onConfigure: viewModel.showConnectionSetup)
            }
        case .authentication(let url, let challenge, let message):
            AuthenticationScreen(baseURL: url, challenge: challenge, initialMessage: message,
                onAuthenticated: viewModel.startConnected, onScannedCode: viewModel.handleDeepLink,
                onChooseServer: viewModel.showConnectionSetup)
        case .chat:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
#endif

    private func settingsPresentation(
        for destination: ClientSettingsDestination,
        viewModel: RootShellViewModel
    ) -> some View {
        SettingsScreen(
            settings: viewModel.settings,
            initialDestination: destination,
            onDismiss: {
                viewModel.dismissSettings()
            },
            onChangeServer: {
                viewModel.dismissSettings()
                viewModel.changeServer()
            },
            onUseLocal: { viewModel.completeWelcome(mode: .local) },
            onLogout: {
                viewModel.dismissSettings()
                viewModel.logout()
            },
            onOpenUsageSession: { session in viewModel.openUsageSession(session) }
        )
    }
}

extension ClientColorScheme {
    fileprivate var appTheme: AppTheme {
        switch self {
        case .light:
            return .sloppyLight
        case .dark:
            return .sloppyDark
        }
    }

    fileprivate var systemColorScheme: ColorScheme {
        switch self {
        case .light:
            return .light
        case .dark:
            return .dark
        }
    }
}

#Preview {
    @Previewable @State var viewModel = RootShellViewModel()
    return RootShellView(viewModel: viewModel)
//        .frame(width: 1024, height: 860)
}
