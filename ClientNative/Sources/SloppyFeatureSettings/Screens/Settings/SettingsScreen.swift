import Foundation
import SwiftUI
import SloppyClientCore
import SloppyClientUI

enum SettingsScreenSectionGroup: String, CaseIterable, Hashable {
    case client
    case config
    case advanced

    var title: String {
        switch self {
        case .client: "Client"
        case .config: "Config"
        case .advanced: "Advanced"
        }
    }
}

enum SettingsScreenSection: String, CaseIterable, Hashable, Identifiable {
    case account
    case client
    case backend
    case usage
    case migrations
    case remote
    case mesh
    case providers
    case semanticDecisions
    case proactivity
    case searchTools
    case channels
    case plugins
    case nodeHost
    case visor
    case acp
    case proxy
    case gitSync
    case worktrees
    case rawConfig
    case modelRouting
    case sessions
    case approvals
    case mcp
    case browser
    case voiceMode
    case tui
    case ui
    case compactor
    case connectClient
    case updates

    var id: String { rawValue }

    var requiresConfig: Bool {
        switch self {
        case .providers, .semanticDecisions, .searchTools, .channels, .plugins, .nodeHost,
             .visor, .acp, .proxy, .gitSync, .rawConfig, .modelRouting, .mcp, .browser,
             .tui, .ui, .compactor, .connectClient:
            true
        default:
            false
        }
    }

    var title: String {
        switch self {
        case .account: "Account"
        case .client: "General"
        case .usage: "Usage"
        case .migrations: "Data Migration"
        case .backend: "Sloppy Backend"
        case .remote: "Remote"
        case .mesh: "Mesh"
        case .providers: "Providers"
        case .semanticDecisions: "Semantic Decisions"
        case .proactivity: "Proactivity"
        case .searchTools: "Search Tools"
        case .channels: "Channels"
        case .plugins: "Agent Plugins"
        case .nodeHost: "Node Host"
        case .visor: "Visor"
        case .acp: "ACP"
        case .proxy: "Proxy"
        case .gitSync: "Git Sync"
        case .worktrees: "Worktrees"
        case .rawConfig: "Config"
        case .modelRouting: "Model routing"
        case .sessions: "Sessions"
        case .approvals: "Approvals"
        case .mcp: "MCP"
        case .browser: "Browser"
        case .voiceMode: "Voice Mode"
        case .tui: "TUI"
        case .ui: "UI"
        case .compactor: "Compactor"
        case .connectClient: "Connect Client"
        case .updates: "Updates"
        }
    }

    var subtitle: String {
        switch self {
        case .account: "Profile, password, recovery codes, application tokens, and sign out."
        case .client: "Connection, default browser, appearance, accent, and desktop behavior."
        case .usage: "Model tokens and usage by chat, tool, MCP server, and skill."
        case .migrations: "Import skills, MCP, conversations, projects, memory and instructions."
        case .backend: "Install or update the local Sloppy backend from GitHub Releases."
        case .remote: "Connect your devices with a private Sloppy Remote space."
        case .mesh: "Connect your machines and choose where to work."
        case .providers: "Model providers, API URLs, auth, and defaults."
        case .semanticDecisions: "Jev and Laya providers for automatic executor selection."
        case .proactivity: "Background checks of tasks and pull requests, with attention history."
        case .searchTools: "Web search provider routing and credentials."
        case .channels: "Telegram and Discord gateway settings."
        case .plugins: "Install and manage packaged skills, MCP servers, software, and Sloppy plugins."
        case .nodeHost: "Remote and local node host configuration."
        case .visor: "Scheduler, runtime maintenance, and merge settings."
        case .acp: "ACP targets and agent communication settings."
        case .proxy: "SOCKS/HTTP proxy credentials and routing."
        case .gitSync: "Repository, schedule, and conflict behavior."
        case .worktrees: "Disk usage, storage limit, and cleanup."
        case .rawConfig: "Inspect your server configuration as JSON."
        case .modelRouting: "Aliases for fast, heavy, and specialized models."
        case .sessions: "Choose defaults for new conversations."
        case .approvals: "People with access through your connected channels."
        case .mcp: "Servers, tools, resources, and prompts available to agents."
        case .browser: "Browser connections, profiles, and automation."
        case .voiceMode: "Speech, audio, and transcription preferences."
        case .tui: "Your preferred editor for the terminal interface."
        case .ui: "Dashboard access, terminal, and tool execution preferences."
        case .compactor: "Context limits, reduction thresholds, and retries."
        case .connectClient: "Pair another client with your Sloppy server."
        case .updates: "Sloppy versions and updates."
        }
    }

    var searchTerms: [String] {
        switch self {
        case .account:
            ["account", "profile", "name", "login", "password", "recovery", "token", "sign out"]
        case .client:
            ["general", "connection", "appearance", "accent", "desktop", "window"]
        case .usage:
            ["usage", "tokens", "statistics", "tools", "mcp", "skills", "consumption"]
        case .migrations:
            ["migration", "import", "codex", "claude", "openclaw", "hermes", "memory"]
        case .backend:
            ["backend", "install", "installation", "release", "update", "github", "local"]
        case .remote:
            ["remote", "pair", "qr", "phone", "host", "invite"]
        case .mesh:
            ["mesh", "invite", "node", "sharing", "target"]
        case .providers:
            ["models", "api key", "api url", "openai", "anthropic", "gemini", "ollama", "openrouter"]
        case .semanticDecisions:
            ["jev", "laya", "typesafe", "vercel", "decision", "executor", "shadow"]
        case .proactivity:
            ["heartbeat", "proactive", "attention", "pull requests", "tasks", "notifications"]
        case .searchTools:
            ["search", "brave", "perplexity", "web", "provider"]
        case .channels:
            ["telegram", "discord", "bot token", "guild", "channels"]
        case .plugins:
            ["agent plugins", "plugins", "store", "registry", "zip", "skills", "mcp", "extension"]
        case .nodeHost:
            ["node host", "nodes", "gateway", "host", "token"]
        case .visor:
            ["visor", "scheduler", "branch timeout", "merge"]
        case .acp:
            ["acp", "targets", "agent communication", "command"]
        case .proxy:
            ["proxy", "socks5", "http", "https", "host", "port"]
        case .gitSync:
            ["git", "sync", "repository", "branch", "schedule"]
        case .worktrees:
            ["git", "worktree", "disk", "storage", "quota", "limit", "cleanup"]
        case .rawConfig:
            ["raw", "json", "config", "advanced"]
        case .modelRouting:
            ["routing", "routes", "aliases", "default model"]
        case .sessions:
            ["sessions", "retention", "history", "cleanup", "approval", "approve", "default", "new chats"]
        case .approvals:
            ["approvals", "permissions", "pending", "requests"]
        case .mcp:
            ["mcp", "servers", "resources", "prompts", "tools"]
        case .browser:
            ["browser", "chromium", "cdp", "headless", "profile"]
        case .voiceMode:
            ["voice", "speech", "audio", "tts", "transcription"]
        case .tui:
            ["tui", "terminal", "cli", "editor"]
        case .ui:
            ["ui", "dashboard", "auth", "token", "terminal"]
        case .compactor:
            ["compactor", "context", "compact", "tokens", "reduction"]
        case .connectClient:
            ["client", "qr", "mobile", "connect"]
        case .updates:
            ["updates", "version", "release", "upgrade"]
        }
    }

    var group: SettingsScreenSectionGroup {
        switch self {
        case .account, .client, .backend, .remote, .mesh, .migrations, .usage:
            .client
        case .providers, .semanticDecisions, .proactivity, .searchTools, .channels, .plugins, .nodeHost, .visor, .acp, .proxy, .gitSync, .worktrees, .rawConfig:
            .config
        case .modelRouting, .sessions, .approvals, .mcp, .browser, .voiceMode, .tui, .ui, .compactor, .connectClient, .updates:
            .advanced
        }
    }
}

public struct SettingsScreen: View {
    @State private var config: SloppyConfig? = nil
    @State private var isLoadingConfig = false
    @State private var statusText: String = "Loading config..."
    @State private var searchQuery: String = ""
    @State private var selectedSection: SettingsScreenSection?
    @State private var preferredCompactColumn: NavigationSplitViewColumn = .sidebar

    private let settings: ClientSettings
    private let initialSection: SettingsScreenSection
    private let onDismiss: (() -> Void)?
    private let onChangeServer: (@MainActor () -> Void)?
    private let onUseLocal: (@MainActor () -> Void)?
    private let onLogout: (@MainActor () -> Void)?
    private let onOpenUsageSession: (@MainActor (ChatSessionSummary) -> Void)?

    @Environment(\.userInterfaceIdiom) private var idiom
    @Environment(\.theme) private var theme
    @Environment(\.openURL) private var openURL

    private let api: SloppyAPIClient

    public init(
        settings: ClientSettings? = nil,
        initialDestination: ClientSettingsDestination = .general,
        onDismiss: (() -> Void)? = nil,
        onChangeServer: (@MainActor () -> Void)? = nil,
        onUseLocal: (@MainActor () -> Void)? = nil,
        onLogout: (@MainActor () -> Void)? = nil,
        onOpenUsageSession: (@MainActor (ChatSessionSummary) -> Void)? = nil,
        apiClient: SloppyAPIClient? = nil
    ) {
        self.settings = settings ?? ClientSettings()
        self.onDismiss = onDismiss
        self.onChangeServer = onChangeServer
        self.onUseLocal = onUseLocal
        self.onLogout = onLogout
        self.onOpenUsageSession = onOpenUsageSession
        self.api = apiClient ?? SloppyAPIClient(endpoint: self.settings.activeInstanceEndpoint)
        let initialSection: SettingsScreenSection
        switch initialDestination {
        case .account:
            initialSection = .account
        case .general:
            initialSection = .client
        case .migrations:
            initialSection = .migrations
        case .providers:
            initialSection = .providers
        case .usage:
            initialSection = .usage
        }
        self.initialSection = initialSection
        self._selectedSection = State(initialValue: nil)
    }

    public var body: some View {
        settingsShell
        .desktopScreenStyle()
        .onAppear {
            if idiom != .phone, selectedSection == nil {
                selectedSection = initialSection
                return
            }
            if displayedSection.requiresConfig {
                loadConfig()
            }
        }
        .onChange(of: selectedSection) { _, section in
            if section?.requiresConfig == true, config == nil {
                loadConfig()
            }
        }
    }

    private var settingsShell: some View {
#if os(macOS)
        DesktopSettingsLayout(onDismiss: onDismiss) {
            DesktopSettingsSidebar(selection: $selectedSection, query: $searchQuery, sections: filteredSections)
        } detail: {
            settingsDetailPane
        }
#else
        return NavigationSplitView(preferredCompactColumn: $preferredCompactColumn, sidebar: {
            settingsSidebar
                #if !os(macOS)
                .searchable(text: $searchQuery, placement: .sidebar, prompt: "Search settings...")
                #endif
                .navigationSplitViewColumnWidth(min: 220, ideal: 240, max: 280)
        }, detail: {
            settingsDetailPane
        })
        .background(theme.colors.background)
#endif
    }

    private var settingsSidebar: some View {
        VStack(spacing: 0) {
            #if os(macOS)
            SettingsSearchField(text: $searchQuery)
                .padding(.horizontal, 16)
                .padding(.top, 20)
                .padding(.bottom, 12)
            #endif
            settingsSidebarList
        }
    }

    private var settingsSidebarList: some View {
        List(selection: $selectedSection) {
            if let onDismiss, idiom != .phone {
                Section {
                    Button(action: onDismiss) {
                        Label("Back to app", systemImage: "arrow.left")
                    }
                    .buttonStyle(.plain)
                }
            }

            if filteredSections.isEmpty {
                Text("No matching settings")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .listRowSeparator(.hidden)
            }

            ForEach(SettingsScreenSectionGroup.allCases, id: \.self) { group in
                let groupSections = groupedFilteredSections[group] ?? []
                if !groupSections.isEmpty {
                    Section(group.title) {
                        ForEach(groupSections, id: \.self) { section in
                            Label(section.title, systemImage: section.iconName)
                                .tag(section)
                                .accessibilityIdentifier("settings.section.\(section.rawValue)")
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
#if os(macOS)
        .scrollContentBackground(.hidden)
        .background(theme.colors.surfaceGlass)
#endif
        .mobileScreenBackground()
        .navigationTitle("Settings")
        .toolbar {
            #if os(iOS)
            if let onDismiss, idiom == .phone {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: onDismiss) {
                        Image(systemName: "chevron.left")
                    }
                    .accessibilityLabel("Back to app")
                }
            }
            #endif
        }
    }

    private var settingsDetailPane: some View {
        settingsDetailBody
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
#if os(iOS)
        .buttonStyle(.borderless)
        .controlSize(.large)
        .tint(theme.colors.accent)
#else
        .buttonStyle(.bordered)
        .controlSize(.regular)
#endif
        .mobileScreenBackground()
        .navigationTitle(displayedSection.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    @ViewBuilder
    private var settingsDetailBody: some View {
#if os(iOS)
        if displayedSection == .usage || displayedSection == .mesh {
            detailContent(for: displayedSection)
        } else if displayedSection.requiresConfig && config == nil {
            loadingOrErrorView
        } else {
            settingsDetailScrollView
        }
#else
        settingsDetailScrollView
#endif
    }

    private var settingsDetailScrollView: some View {
        let sp = theme.spacing

        return ScrollView {
            VStack(alignment: .leading, spacing: sp.xl) {
#if os(iOS)
                Text(displayedSection.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
#else
                headerSection
#endif
                detailContent(for: displayedSection)
            }
#if os(macOS)
            .frame(maxWidth: 680, alignment: .leading)
#else
            .frame(maxWidth: 760, alignment: .leading)
#endif
            .padding(idiom == .phone ? sp.m : sp.xl)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .mobileRefreshContainer(isEnabled: [.providers, .approvals].contains(displayedSection))
    }

    private var headerSection: some View {
        let c = theme.colors
        let sp = theme.spacing
        let ty = theme.typography

        return VStack(alignment: .leading, spacing: sp.s) {
            Text(displayedSection.title)
#if os(macOS)
                .font(.system(size: 26, weight: .semibold))
#else
                .font(.system(size: ty.title, weight: .semibold))
#endif
                .foregroundColor(c.textPrimary)
            Text(displayedSection.subtitle)
#if os(macOS)
                .font(.system(size: 13))
#else
                .font(.system(size: ty.body))
#endif
                .foregroundColor(c.textSecondary)
            if displayedSection != .backend, displayedSection != .account,
               displayedSection != .client, displayedSection != .remote,
               displayedSection != .mesh, displayedSection != .usage, !statusText.isEmpty {
                Text(statusText)
                    .font(.system(size: ty.caption))
                    .foregroundColor(c.textMuted)
            }
        }
    }

    @ViewBuilder
    private func detailContent(for section: SettingsScreenSection) -> some View {
        switch section {
        case .account:
            AccountSettingsSection(apiClient: api, onLogout: onLogout ?? {})
        case .usage:
            ChatUsageScreen(apiClient: api, instanceTitle: api.baseURL.host ?? "Connected instance",
                isEmbeddedInSettings: true) { session in
                    if let onOpenUsageSession {
                        onOpenUsageSession(session)
                    } else if let url = DeepLink.session(agentId: session.agentId, sessionId: session.id).url {
                        openURL(url)
                    }
                }
        case .client:
            ClientSettingsSection(
                settings: settings,
                onChangeServer: onChangeServer ?? {},
                onUseLocal: onUseLocal
            )
        case .migrations:
            #if os(macOS)
            MigrationSettingsSection(settings: settings)
            #else
            UnsupportedSettingsSectionView(section: section)
            #endif
        case .backend:
            #if os(macOS)
            BackendSettingsSection()
            #else
            UnsupportedSettingsSectionView(section: section)
            #endif
        case .remote:
            RemoteSettingsSection(settings: settings)
        case .mesh:
            MeshSettingsSection(settings: settings, apiClient: api)
        case .providers:
            configBackedSection { config in
                ProvidersSection(config: config, apiClient: api, onSave: saveConfig)
            }
        case .semanticDecisions:
            configBackedSection { config in
                SemanticDecisionsSection(config: config, onSave: saveConfig)
            }
        case .proactivity:
            ProactivitySection(apiClient: api)
        case .searchTools:
            configBackedSection { config in
                SearchToolsSection(config: config, onSave: saveConfig)
            }
        case .channels:
            configBackedSection { config in
                ChannelsSection(config: config, onSave: saveConfig)
            }
        case .plugins:
            configBackedSection { config in
                PluginsSection(config: config, apiClient: api, onSave: saveConfig)
            }
        case .nodeHost:
            configBackedSection { config in
                NodeHostSection(config: config, onSave: saveConfig)
            }
        case .visor:
            configBackedSection { config in
                VisorSection(config: config, onSave: saveConfig)
            }
        case .acp:
            configBackedSection { config in
                ACPSection(config: config, onSave: saveConfig)
            }
        case .proxy:
            configBackedSection { config in
                ProxySection(config: config, onSave: saveConfig)
            }
        case .gitSync:
            configBackedSection { config in
                GitSyncSection(config: config, onSave: saveConfig)
            }
        case .worktrees:
            WorktreeStorageSection(apiClient: api)
                .id(settings.activeInstanceEndpoint.cacheNamespace)
        case .rawConfig:
            configBackedSection { config in
                RawConfigSection(config: config)
            }
        case .modelRouting:
            configBackedSection { config in
                ModelRoutingSection(config: config, onSave: saveConfig)
            }
        case .approvals:
            ApprovalsSection(apiClient: api)
        case .mcp:
            configBackedSection { config in
                MCPSection(config: config, onSave: saveConfig)
            }
        case .browser:
            configBackedSection { config in
                BrowserSection(config: config, onSave: saveConfig)
            }
        case .tui:
            configBackedSection { config in
                TUISection(config: config, onSave: saveConfig)
            }
        case .ui:
            configBackedSection { config in
                UISection(config: config, onSave: saveConfig)
            }
        case .compactor:
            configBackedSection { config in
                CompactorSection(config: config, onSave: saveConfig)
            }
        case .connectClient:
            configBackedSection { config in
                ConnectClientSection(config: config, settings: settings)
            }
        case .updates:
            BackendUpdatesSection(endpoint: settings.activeInstanceEndpoint)
                .id(settings.activeInstanceEndpoint.cacheNamespace)
        case .sessions:
            ChatApprovalDefaultsSection(apiClient: api) { mode in
                if var config {
                    config.defaultChatApprovalMode = mode
                    self.config = config
                }
            }.id(api.baseURL.absoluteString)
        case .voiceMode:
            UnsupportedSettingsSectionView(section: section)
        }
    }

    private var displayedSection: SettingsScreenSection {
        selectedSection ?? initialSection
    }

    @ViewBuilder
    private func configBackedSection<Content: View>(_ builder: (SloppyConfig) -> Content) -> some View {
        if let config {
            builder(config)
        } else {
            loadingOrErrorView
        }
    }

    private var groupedFilteredSections: [SettingsScreenSectionGroup: [SettingsScreenSection]] {
        Dictionary(
            grouping: filteredSections,
            by: \.group
        )
    }

    private var filteredSections: [SettingsScreenSection] {
        #if os(macOS)
        let sections = SettingsScreenSection.allCases
        #else
        let sections = SettingsScreenSection.allCases.filter { $0 != .migrations }
        #endif
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return sections
        }

        let lowered = query.lowercased()
        return sections.filter { section in
            section.title.lowercased().contains(lowered)
            || section.subtitle.lowercased().contains(lowered)
            || section.searchTerms.contains(where: { $0.lowercased().contains(lowered) })
        }
    }

    private var loadingOrErrorView: some View {
#if os(iOS)
        Group {
            if isLoadingConfig {
                ProgressView("Loading settings…")
            } else {
                ContentUnavailableView {
                    Label("Settings unavailable", systemImage: "wifi.exclamationmark")
                } description: {
                    Text("Check your connection to the server and try again.")
                } actions: {
                    Button("Try Again", action: loadConfig)
                        .font(.body)
                        .appPrimaryButton()
                        .accessibilityIdentifier("settings.retry")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
#else
        let c = theme.colors
        let sp = theme.spacing
        let ty = theme.typography

        return SettingsSectionSurface {
            if isLoadingConfig {
                LoadingSkeleton("Loading settings…", style: .detail)
            } else {
                VStack(alignment: .leading, spacing: sp.m) {
                    Text(statusText)
                        .font(.system(size: ty.body))
                        .foregroundColor(c.textMuted)
                    Button("Retry") { loadConfig() }
                        .font(.system(size: ty.caption))
                        .foregroundColor(c.accent)
                }
            }
        }
#endif
    }

    private func loadConfig() {
        guard !isLoadingConfig else { return }
        isLoadingConfig = true
        statusText = "Loading..."
        Task { @MainActor in
            defer { isLoadingConfig = false }
            do {
                let loaded = try await api.fetchConfig()
                self.config = loaded
                self.statusText = ""
            } catch {
                self.statusText = "Failed to load config"
            }
        }
    }

    private func saveConfig(_ updated: SloppyConfig) {
        statusText = "Saving..."
        Task { @MainActor in
            do {
                let saved = try await api.updateConfig(updated)
                self.config = saved
                self.statusText = "Saved"
            } catch {
                self.statusText = "Failed to save"
            }
        }
    }
}

private extension SettingsScreenSection {
    var iconName: String {
        switch self {
        case .account: "person.crop.circle"
        case .client: "gearshape"
        case .usage: "chart.bar"
        case .migrations: "tray.and.arrow.down"
        case .backend: "shippingbox.and.arrow.backward"
        case .remote: "iphone.gen3.radiowaves.left.and.right"
        case .mesh: "point.3.connected.trianglepath.dotted"
        case .providers: "sparkles"
        case .semanticDecisions: "arrow.triangle.branch"
        case .proactivity: "bell.badge"
        case .searchTools: "magnifyingglass"
        case .channels: "message"
        case .plugins: "puzzlepiece.extension"
        case .nodeHost: "network"
        case .visor: "eye"
        case .acp: "cpu"
        case .proxy: "lock.shield"
        case .gitSync: "arrow.triangle.2.circlepath"
        case .worktrees: "internaldrive"
        case .rawConfig: "doc.text"
        case .modelRouting: "point.topleft.down.curvedto.point.bottomright.up"
        case .sessions: "clock.arrow.circlepath"
        case .approvals: "checkmark.shield"
        case .mcp: "point.3.filled.connected.trianglepath.dotted"
        case .browser: "globe"
        case .voiceMode: "mic"
        case .tui: "terminal"
        case .ui: "paintpalette"
        case .compactor: "rectangle.compress.vertical"
        case .connectClient: "qrcode"
        case .updates: "square.and.arrow.down"
        }
    }
}

struct UnsupportedSettingsSectionView: View {
    let section: SettingsScreenSection

    var body: some View {
        SettingsSectionSurface {
            ContentUnavailableView(
                "Available in the dashboard",
                systemImage: section.iconName,
                description: Text("Manage these preferences in your Sloppy dashboard. This section is not available in the native client yet.")
            )
            .frame(maxWidth: .infinity, minHeight: 220)
        }
    }
}

#Preview {
    SettingsScreen()
}
