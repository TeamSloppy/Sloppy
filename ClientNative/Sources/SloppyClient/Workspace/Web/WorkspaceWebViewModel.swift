import Foundation
import Observation
import WebKit
#if os(iOS)
import UIKit
#endif

@MainActor
protocol WorkspaceWebViewControlling: AnyObject {
    func open(_ address: String)
    func reload()
    func goBack()
    func goForward()
}

@Observable
@MainActor
final class WorkspaceWebViewModel {
    var sitePermissions = BrowserSitePermissions.shared {
        didSet {
#if os(macOS) || os(iOS)
            browserRuntime?.sitePermissions = sitePermissions
#endif
        }
    }
    let history: WorkspaceBrowserHistory
    let textSelection = WorkspaceBrowserSelection()
#if os(macOS)
    let annotations = WorkspaceBrowserAnnotations()
    var webExtensionController: WKWebExtensionController?
    var onBrowserStateChange: (@MainActor () -> Void)?
#endif
    var nativeWebView: WKWebView?
    var retainedController: (any WorkspaceWebViewControlling)?
    var onDownload: (@MainActor (WKDownload) -> Void)?
    var onOpenLinkInNewTab: (@MainActor (URL) -> Void)?
    var onPageChange: (@MainActor () -> Void)?
    var navigationBlock: (@MainActor (URL) -> String?)?
    var timeBlock: BrowserTimeBlock?
    var blockedNavigationURL: URL?
    var currentURL: URL? { didSet { onPageChange?() } }
    var addressText: String = ""
    var pageTitle: String? { didSet { onPageChange?() } }
    var isReloadingWithoutCache = false
    var isLoading = false
    var estimatedProgress = 0.0
    var hasOnlySecureContent = false
    var canGoBack = false
    var canGoForward = false
    var lastError: String?
    let navigationErrorBanner = BrowserNavigationErrorPresentation()
    weak var controller: WorkspaceWebViewControlling?
    var browserRuntime: WorkspaceBrowserToolRuntime?
    var contentBlocker: BrowserContentBlocker?
    private(set) var automationUses = 0
    private(set) var presentations = 0
    var onPresentationChange: (@MainActor () -> Void)?

    func beginAutomation() { automationUses += 1 }
    func endAutomation() { automationUses = max(0, automationUses - 1) }
    func beginPresentation() { presentations += 1; onPresentationChange?() }
    func endPresentation() { presentations = max(0, presentations - 1); onPresentationChange?() }
#if os(iOS)
    var prefersDarkBrowserChrome: Bool?
    var browserBackgroundColor: UIColor?
#endif

    init(history: WorkspaceBrowserHistory = .shared) {
        self.history = history
    }

#if os(macOS)
    func certificateInfo(for requestedURL: URL?) -> BrowserCertificateInfo? {
        let security = connectionSecurity(for: requestedURL)
        guard security == .secure || security == .mixedContent,
              let trust = nativeWebView?.serverTrust else { return nil }
        return BrowserCertificateInfo(trust: trust)
    }
#endif

#if os(macOS) || os(iOS)
    func ensureBrowserRuntime() -> WorkspaceBrowserToolRuntime {
        if let browserRuntime { browserRuntime.noteAccess(); return browserRuntime }
#if os(macOS)
        let runtime = WorkspaceBrowserToolRuntime(extensionController: webExtensionController, textSelection: textSelection,
                                                  contentBlocker: contentBlocker, sitePermissions: sitePermissions)
#else
        let runtime = WorkspaceBrowserToolRuntime(textSelection: textSelection, contentBlocker: contentBlocker, sitePermissions: sitePermissions)
#endif
        runtime.onDownload = onDownload
        runtime.onOpenLinkInNewTab = onOpenLinkInNewTab
        runtime.navigationBlock = { [weak self] url in self?.navigationBlock?(url) }
        runtime.onStateChange = { [weak self] webView, error in
            guard let self else { return }
            if currentURL != webView.url {
                currentURL = webView.url
                addressText = webView.url?.absoluteString ?? addressText
            }
            if pageTitle != webView.title { pageTitle = webView.title }
            isLoading = webView.isLoading
            estimatedProgress = webView.estimatedProgress
            hasOnlySecureContent = webView.hasOnlySecureContent
            canGoBack = webView.canGoBack
            canGoForward = webView.canGoForward
            lastError = error
#if os(iOS)
            browserBackgroundColor = webView.underPageBackgroundColor.resolvedColor(with: webView.traitCollection)
            prefersDarkBrowserChrome = MobileBrowserPageAppearance.isDark(webView.underPageBackgroundColor, traits: webView.traitCollection)
#endif
#if os(macOS)
            onBrowserStateChange?()
#endif
            if error == nil, !webView.isLoading {
                history.updateTitle(url: webView.url, title: webView.title)
            }
        }
        runtime.onNavigationFailure = { [weak self] diagnostic in
            if let diagnostic { self?.navigationErrorBanner.present(diagnostic) }
            else { self?.navigationErrorBanner.clear() }
        }
        runtime.onNavigationFinished = { [weak self] webView in
            self?.history.record(url: webView.url, title: webView.title)
        }
        runtime.onNavigationStarted = { [weak self] in
#if os(macOS)
            self?.annotations.cancel()
#endif
            self?.textSelection.dismiss()
        }
        browserRuntime = runtime
        controller = runtime
        nativeWebView = runtime.webView
        return runtime
    }
#endif

    func connectionSecurity(for requestedURL: URL?) -> BrowserConnectionSecurity {
        guard let requestedURL else { return .empty }
        if lastError != nil { return .failed }
        guard !isLoading, requestedURL == currentURL else { return .connecting }
        guard requestedURL.scheme?.lowercased() == "https" else { return .notSecure }
        return hasOnlySecureContent ? .secure : .mixedContent
    }

    func openAddress() {
        controller?.open(addressText)
    }

    #if os(macOS)
    func submitOmnibox(engine: BrowserSearchEngine = .workspacePreference()) {
        guard !addressText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard let url = WorkspaceBrowserAddress.resolveOmnibox(addressText, engine: engine) else {
            lastError = "Invalid or unsupported web address."
            return
        }
        controller?.open(url.absoluteString)
    }
    #endif

    func releaseDiscardedPage() {
        navigationErrorBanner.clear()
        textSelection.dismiss()
        textSelection.onAsk = nil
        textSelection.annotationTarget = nil
#if os(macOS)
        annotations.cancel()
#endif
#if os(macOS) || os(iOS)
        browserRuntime?.detachForDiscard()
#endif
        nativeWebView?.stopLoading()
        browserRuntime = nil
        nativeWebView = nil
        retainedController = nil
        controller = nil
        onPresentationChange = nil
    }

    func applyTimeBlock(_ block: BrowserTimeBlock?) {
        if (timeBlock == nil) != (block == nil) {
            nativeWebView?.setAllMediaPlaybackSuspended(block != nil, completionHandler: nil)
        }
        timeBlock = block
    }

    func reload() {
        controller?.reload()
    }

    /// Cache deletion affects all tabs sharing this website data store, but keeps
    /// cookies, localStorage, IndexedDB, history and saved site permissions.
    func reloadWithoutCache() async {
        guard !isReloadingWithoutCache, let webView = nativeWebView,
              let url = webView.url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        isReloadingWithoutCache = true
        defer { isReloadingWithoutCache = false }
        let revision = browserRuntime?.operationRevision
        await webView.configuration.websiteDataStore.removeData(ofTypes: BrowserSiteData.cacheTypes, modifiedSince: .distantPast)
        guard !Task.isCancelled, nativeWebView === webView, webView.url == url,
              browserRuntime?.operationRevision == revision else { return }
        webView.reloadFromOrigin()
    }


    func goBack() {
        controller?.goBack()
    }

    func goForward() {
        controller?.goForward()
    }
}
