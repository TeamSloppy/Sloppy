#if os(iOS)
import Foundation
import Observation
import SloppyLocalAgent
import WebKit

/// Owns the agent's subset of the existing Sloppy browser workspace. Existing
/// personal tabs aren't discoverable by a model until the user shares one.
@MainActor
@Observable
final class LocalBrowserSession {
    var workspace: BrowserWorkspaceState?
    var visible = false
    var manualAddress = ""
    var error: String?
    private var shared = Set<UUID>()
    private var approvedOrigins = Set<String>()
    private(set) var currentID: UUID?

    var page: WorkspaceWebViewModel? { currentID.flatMap { workspace?.pages[$0] } }
    var tabs: [BrowserTabRecord] { workspace?.tabs.filter { shared.contains($0.id) } ?? [] }
    var hasPage: Bool { page != nil }

    func reset() {
        visible = false
        shared.removeAll()
        currentID = nil
        manualAddress = ""
        beginTurn()
    }

    func beginTurn() {
        approvedOrigins.removeAll()
        error = nil
    }

    func select(_ id: UUID) {
        guard let workspace, workspace.tabs.contains(where: { $0.id == id }) else { return }
        workspace.select(id)
        currentID = id
        shared.insert(id)
        visible = true
    }

    func openManually() {
        guard let workspace, let url = workspace.searchEngine.destination(for: manualAddress),
              url.scheme?.lowercased() == "https" else {
            error = LocalToolError.invalidURL.localizedDescription
            return
        }
        let id = workspace.createBlankTab()
        select(id)
        manualAddress = ""
        error = nil
        page?.ensureBrowserRuntime().open(url.absoluteString)
    }

    func closeCurrent() {
        if let currentID {
            shared.remove(currentID)
            workspace?.close(currentID)
        }
        currentID = nil
        if let other = tabs.last { select(other.id) }
        else { visible = false }
    }

    private func origin(_ url: URL) throws -> String {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil, let host = url.host else {
            throw LocalToolError.invalidURL
        }
        return "https://" + host + (url.port.map { ":\($0)" } ?? "")
    }

    private func confirm(
        _ title: String, _ detail: String, action: String, approve: LocalToolEnvironment.Approval
    ) async throws {
        try Task.checkCancellation()
        guard await approve(.init(title, detail, action: action)) else { throw LocalToolError.denied }
        try Task.checkCancellation()
    }

    private func share(
        _ page: WorkspaceWebViewModel, url: URL, approve: LocalToolEnvironment.Approval
    ) async throws {
        let domain = try origin(url)
        if !approvedOrigins.contains(domain) {
            try await confirm("Share this page with ChatGPT?",
                              "\(domain)\n\nAllow the agent to read visible text and field labels on this origin for this turn. Form values are excluded.",
                              action: "Share for this turn", approve: approve)
            guard self.page === page, page.nativeWebView?.url == url else { throw LocalToolError.changed }
            approvedOrigins.insert(domain)
        }
    }

    func run(_ call: LocalDeviceCall, approve: LocalToolEnvironment.Approval) async throws -> LocalValue {
        guard let workspace else { throw LocalToolError.unavailable }
        if call.name == "browser.tabs" || call.name == "browser.status" {
            return .array(tabs.filter { call.name == "browser.tabs" || $0.id == currentID }.map { tab in
                .object(["id": .string(tab.id.uuidString), "active": .bool(tab.id == currentID),
                         "host": .string(tab.url?.host ?? ""), "loading": .bool(workspace.pages[tab.id]?.isLoading == true)])
            })
        }
        if call.name == "browser.close" {
            guard let id = currentID else { throw LocalToolError.missing }
            try await confirm("Close tab?", page?.pageTitle ?? "Unsaved form entries may be lost.",
                              action: "Close", approve: approve)
            guard id == currentID else { throw LocalToolError.changed }
            closeCurrent()
            return .bool(true)
        }
        if call.name == "browser.select_tab" {
            let id = try call.id()
            guard shared.contains(id), tabs.contains(where: { $0.id == id }) else { throw LocalToolError.missing }
            select(id)
        }
        var navigate: URL?
        var next = call
        switch call.name {
        case "web.search":
            let query = try call.string("query")
            guard let destination = workspace.searchEngine.searchURL(for: query) else { throw LocalToolError.invalidURL }
            navigate = destination
        case "browser.open", "browser.navigate", "web.fetch":
            navigate = try call.url()
        default: break
        }
        if let navigate {
            let domain = try origin(navigate)
            let detail = call.name == "web.search" ? try call.string("query") : navigate.absoluteString
            try await confirm("Open \(domain)?",
                              detail + "\n\nShare visible page text and field labels on this origin with ChatGPT for this turn.",
                              action: "Open and read", approve: approve)
            approvedOrigins.insert(domain)
            if call.name != "browser.navigate" || currentID == nil { select(workspace.createBlankTab()) }
            next = .init(name: "browser.read", arguments: [:])
        }
        guard let page, let currentID else { throw LocalToolError.missing }
        visible = true
        page.beginAutomation()
        defer { page.endAutomation() }
        let runtime = page.ensureBrowserRuntime()
        if let navigate {
            try await runtime.loadPage(url: navigate.absoluteString)
        } else if call.name == "browser.back" || call.name == "browser.forward" {
            let back = call.name == "browser.back"
            guard back ? page.canGoBack : page.canGoForward else { throw LocalToolError.missing }
            try await confirm("Navigate \(back ? "back" : "forward")?", "Unsaved entries on this page may be lost.",
                              action: "Continue", approve: approve)
            if back { page.goBack() } else { page.goForward() }
            try await Task.sleep(for: .milliseconds(200))
            next = .init(name: "browser.read", arguments: [:])
        } else if call.name == "browser.select_tab" {
            next = .init(name: "browser.read", arguments: [:])
        }
        try await runtime.waitForNavigation()
        guard currentID == self.currentID, self.page === page, let url = runtime.webView.url else {
            throw LocalToolError.changed
        }
        try await share(page, url: url, approve: approve)
        let document = LocalBrowserDocument(webView: runtime.webView)
        let revision = runtime.documentRevision
        let result = try await document.run(next, expectedURL: url) { [weak self] request in
            guard await approve(request) else { return false }
            return await MainActor.run {
                guard let self, self.currentID == currentID, self.visible else { return false }
                return runtime.documentRevision == revision
            }
        }
        if call.name == "browser.click" || call.name == "browser.fill" || call.name == "browser.type" {
            try await Task.sleep(for: .milliseconds(250))
        }
        return result
    }
}
#endif
