import AdaEngine
import Observation
import SloppyClientCore
import SloppyClientUI

enum AppState: Equatable {
    case splash
    case connectionSetup
    case chat(URL)
    case settings
}

@Observable
@MainActor
final class RootShellViewModel {
    var settings: ClientSettings
    var appState: AppState = .splash
    var connectionMonitor: ConnectionMonitor
    var activeBanner: NotificationBannerItem?

    private var bannerDismissTask: Task<Void, Never>?
    private var notificationManager: NotificationSocketManager?
    private var notificationListenerTask: Task<Void, Never>?
    private var notificationBaseURL: URL?
    #if os(macOS)
    private let desktopOverlay = SloppyDesktopOverlay()
    #endif

    init() {
        #if DEBUG
        if let address = ProcessInfo.processInfo.environment["SLOPPY_CLIENT_PREVIEW_URL"],
           let url = URL(string: address), let host = url.host,
           ["127.0.0.1", "localhost"].contains(host),
           let defaults = UserDefaults(suiteName: "SloppyClient.Preview.\(UUID().uuidString)") {
            let previewSettings = ClientSettings(defaults: defaults)
            previewSettings.serverHost = host
            previewSettings.serverPort = url.port ?? 25102
            previewSettings.colorScheme = ProcessInfo.processInfo.environment["SLOPPY_CLIENT_PREVIEW_THEME"]
                .flatMap(ClientColorScheme.init(rawValue:)) ?? .dark
            settings = previewSettings
            connectionMonitor = ConnectionMonitor(baseURL: url)
            appState = .chat(url)
            connectionMonitor.start(baseURL: url)
            return
        }
        #endif
        let savedSettings = ClientSettings()
        settings = savedSettings
        connectionMonitor = ConnectionMonitor(baseURL: savedSettings.baseURL)
    }

    func startDeepLinkListener() {
        Task { @MainActor in
            let notifications = NotificationCenter.default.sloppyNotifications(named: .adaEngineOpenURL)
            for await notification in notifications {
                guard let url = notification.rawValue.object as? URL,
                      let deepLink = DeepLink.parse(url),
                      let serverURL = deepLink.serverURL else { continue }
                settings.useServer(deepLink.savedServer)
                startConnected(url: serverURL)
            }
        }
    }

    func startDesktopWindowIntegration() {
        #if os(macOS)
        desktopOverlay.start(settings: settings)
        #endif
    }

    func applyDesktopWindowCloseBehavior() {
        #if os(macOS)
        desktopOverlay.applyCloseBehavior(settings.windowCloseBehavior)
        #endif
    }

    func startConnected(url: URL) {
        connectionMonitor.start(baseURL: url)
        appState = .chat(url)
        startNotificationListener(baseURL: url)
    }

    private func startNotificationListener(baseURL: URL) {
        guard notificationBaseURL != baseURL || notificationManager == nil else { return }

        notificationListenerTask?.cancel()
        if let notificationManager {
            Task { await notificationManager.disconnect() }
        }

        let manager = NotificationSocketManager(baseURL: baseURL)
        notificationManager = manager
        notificationBaseURL = baseURL
        notificationListenerTask = Task { @MainActor in
            let stream = await manager.connect()
            for await notification in stream {
                guard !Task.isCancelled else { return }
                showBanner(for: notification)
            }
        }
    }

    private func showBanner(for notification: AppNotification) {
        let c = AppColors.dark
        let color: Color = switch notification.type {
        case .agentError, .systemError: c.statusBlocked
        case .pendingApproval, .toolApproval: c.statusWarning
        case .confirmation: c.statusDone
        }

        #if os(macOS)
        if notification.type == .toolApproval {
            desktopOverlay.updateToolApproval(notification)
        }
        #endif

        bannerDismissTask?.cancel()
        activeBanner = NotificationBannerItem(
            id: notification.id,
            title: notification.title,
            message: notification.message,
            accentColor: color
        )

        bannerDismissTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if !Task.isCancelled {
                activeBanner = nil
            }
        }
    }
}
