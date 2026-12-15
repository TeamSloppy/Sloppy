import SwiftUI
import SloppyClientUI
import SloppyFeatureChat
#if os(macOS)
import AppKit
import CryptoKit
import UniformTypeIdentifiers
import WebKit
import SloppyClientCore
#endif

@MainActor
struct WorkspaceBrowserPanelView: View {
    @Bindable var viewModel: WorkspaceWebViewModel
    @Environment(\.theme) private var theme
    @Environment(\.openURL) private var openURL
    var onOpenTool: (@MainActor (WorkspaceSidePanelItem) -> Void)? = nil
    var allowsProjectTools = false
    var onAnnotate: (@MainActor () -> (@MainActor (ChatComposerAttachment) -> Bool))? = nil
    var onAskSelection: (@MainActor (String) -> Void)?
    var onAnnotateSelection: BrowserTextAnnotationTarget?
    @FocusState private var isAddressFocused: Bool
#if os(macOS)
    @State private var compactAddress = false
    @State private var showsPlugins = false
    @Environment(RootShellViewModel.self) private var root: RootShellViewModel?
#endif

    var body: some View {
        Group {
#if os(macOS)
            if showsPlugins, let root {
                let endpoint = root.settings.activeInstanceEndpoint
                WorkspaceUIPluginsView(endpoint: endpoint) { showsPlugins = false }
                    .id(endpoint.cacheNamespace)
            } else {
                desktopBrowser
            }
#else
            compactBrowser
#endif
        }
        .onAppear {
            viewModel.textSelection.onAsk = onAskSelection
            viewModel.textSelection.annotationTarget = onAnnotateSelection
        }
        .onDisappear {
            viewModel.textSelection.dismiss()
            viewModel.textSelection.onAsk = nil
            viewModel.textSelection.annotationTarget = nil
        }
    }

#if os(macOS)
    private var desktopBrowser: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 0) {
                    navigationButton("arrow.left", title: "Back", enabled: viewModel.canGoBack, action: viewModel.goBack)
                    navigationButton("arrow.right", title: "Forward", enabled: viewModel.canGoForward, action: viewModel.goForward)
                    Rectangle().fill(theme.colors.borderBold).frame(width: 1, height: 16).padding(.horizontal, 3)
                    navigationButton("arrow.clockwise", title: "Reload", action: viewModel.reload)
                }
                .padding(.horizontal, 4)
                .background(theme.colors.surfaceRaised, in: Capsule())

                annotationButton

                HStack(spacing: 4) {
                    TextField("Search or enter address", text: $viewModel.addressText,
                              prompt: compactAddress ? Text("Search") : Text("Search or enter address"))
                        .onGeometryChange(for: Bool.self) { $0.size.width < 160 } action: { compactAddress = $0 }
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .foregroundStyle(theme.colors.textPrimary)
                        .focused($isAddressFocused)
                        .onSubmit {
                            viewModel.submitOmnibox()
                            isAddressFocused = false
                        }
                        .accessibilityLabel("Search or enter address")
                        .accessibilityIdentifier("workspace-browser-address")

                    navigationButton("arrow.up.right", title: "Open in default browser", enabled: externalBrowserURL != nil) {
                        if let url = externalBrowserURL {
                            openURL(url)
                        }
                    }
                    .accessibilityIdentifier("workspace-browser-open-external")
                }
                .padding(.leading, 16)
                .padding(.trailing, 6)
                .frame(minWidth: 60, minHeight: 36)
                .background(theme.colors.surfaceRaised, in: Capsule())
                .overlay {
                    Capsule().strokeBorder(isAddressFocused ? theme.colors.borderBold : theme.colors.border, lineWidth: 1)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(theme.colors.surface)
            .overlay(alignment: .bottom) {
                Rectangle().fill(theme.colors.border).frame(height: 1)
            }

            if viewModel.isLoading {
                ProgressView().controlSize(.small).padding(.vertical, 6)
            }
            if let error = viewModel.lastError {
                Text(error).font(.caption).foregroundStyle(theme.colors.statusBlocked)
                    .textSelection(.enabled).padding(10)
            }
            if let error = viewModel.annotations.errorMessage {
                Text(error).font(.caption).foregroundStyle(theme.colors.statusBlocked).padding(10)
            }
            WorkspaceWebView(viewModel: viewModel)
                .id(ObjectIdentifier(viewModel))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("workspace-browser-page")
                .overlay {
                    if viewModel.annotations.isSelecting || viewModel.annotations.isCapturing {
                        WorkspaceBrowserAnnotationPicker(model: viewModel.annotations)
                    } else if let draft = viewModel.annotations.draft {
                        WorkspaceBrowserAnnotationOverlay(model: viewModel.annotations, draft: draft)
                    }
                }
                .overlay { browserHome }
        }
        .background(theme.colors.surface)
        .onDisappear { viewModel.annotations.stopPicking() }
    }

    private var openPluginsAction: (@MainActor () -> Void)? {
        guard root != nil else { return nil }
        return { showsPlugins = true }
    }

    @ViewBuilder
    private var browserHome: some View {
        if !viewModel.isLoading && (viewModel.currentURL == nil || viewModel.currentURL?.absoluteString == "about:blank") {
            WorkspaceBrowserStartView(
                allowsProjectTools: allowsProjectTools,
                onOpenTool: onOpenTool,
                onFocusAddress: { isAddressFocused = true },
                recentSites: Array(viewModel.history.sites.prefix(8)),
                onOpenRecentSite: { url in
                    viewModel.addressText = url.absoluteString
                    viewModel.openAddress()
                },
                onOpenPlugins: openPluginsAction
            )
        }
    }

    private var annotationButton: some View {
        let annotations = viewModel.annotations
        let isActive = annotations.isSelecting || annotations.draft != nil
        return Button {
            if isActive { annotations.cancel() }
            else if let onAnnotate {
                let receive = onAnnotate()
                Task { await annotations.begin(in: viewModel.ensureBrowserRuntime().webView, receive: receive) }
            }
        } label: {
            ViewThatFits(in: .horizontal) {
                Label("Annotate", systemImage: "cursorarrow.click.2").fixedSize()
                Image(systemName: "cursorarrow.click.2")
            }
                .font(.system(size: 13, weight: .medium))
                .padding(.horizontal, 10)
                .frame(minWidth: 36, minHeight: 36)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(isActive ? theme.colors.textPrimary : theme.colors.textSecondary)
        .background(isActive ? theme.colors.surfaceRaised : theme.colors.surfaceGlow, in: Capsule())
        .disabled(onAnnotate == nil || externalBrowserURL == nil || viewModel.isLoading || annotations.isCapturing)
        .help(onAnnotate == nil ? "Open a chat to annotate this page" : "Annotate an element on this page")
        .accessibilityLabel("Annotate")
        .accessibilityIdentifier("workspace-browser-annotate")
    }
#endif

    private var externalBrowserURL: URL? {
        guard let url = viewModel.currentURL,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return nil }
        return url
    }

    private func navigationButton(
        _ symbol: String,
        title: String,
        enabled: Bool = true,
        action: @escaping @MainActor () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 28, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? theme.colors.textSecondary : theme.colors.textMuted.opacity(0.45))
        .disabled(!enabled)
        .help(title)
        .accessibilityLabel(title)
    }

    private var compactBrowser: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button(action: viewModel.goBack) { Image(systemName: "chevron.left") }
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(!viewModel.canGoBack)
                    .accessibilityLabel("Back")
                Button(action: viewModel.goForward) { Image(systemName: "chevron.right") }
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(!viewModel.canGoForward)
                    .accessibilityLabel("Forward")
#if !os(iOS)
                Button(action: viewModel.reload) { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel("Reload")
#endif
                TextField("Open URL", text: $viewModel.addressText)
#if os(iOS)
                    .font(.body)
                    .appTextField()
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.go)
#else
                    .textFieldStyle(.roundedBorder)
#endif
                    .onSubmit(viewModel.openAddress)
                    .accessibilityIdentifier("workspace-browser-address")
            }
            .buttonStyle(.plain)
            .padding(10)
            if viewModel.isLoading { ProgressView().controlSize(.small) }
            if let error = viewModel.lastError {
                Text(error).font(.caption).foregroundStyle(.secondary).padding(8)
            }
            Divider()
            WorkspaceWebView(viewModel: viewModel)
                .id(ObjectIdentifier(viewModel))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("workspace-browser-page")
                .overlay {
                    if !viewModel.isLoading && (viewModel.currentURL == nil || viewModel.currentURL?.absoluteString == "about:blank") {
                        theme.colors.surface
                            .overlay {
                                VStack(spacing: 12) {
                                    Image(systemName: "globe").font(.system(size: 28, weight: .light))
                                    Text("Enter a URL above").font(.callout)
                                }
                                .foregroundStyle(theme.colors.textMuted)
                            }
                            .allowsHitTesting(false)
                    }
                }
        }
        .background(theme.colors.surface)
    }
}

#if os(macOS)
struct WorkspaceUIPluginManifest: Decodable, Sendable {
    struct Permission: Decodable, Identifiable, Sendable {
        let capability: String
        let required: Bool
        let reason: String
        var id: String { capability }
    }

    let id: String
    let name: String
    let version: String
    let description: String
    let permissions: [Permission]
}

struct WorkspaceUIPluginPreview: Decodable, Sendable {
    let previewId: UUID
    let manifest: WorkspaceUIPluginManifest
    let supportedCapabilities: [String]

    func canActivate(grants: Set<String>) -> Bool {
        let supported = Set(supportedCapabilities)
        let declared = Set(manifest.permissions.map(\.capability))
        let required = Set(manifest.permissions.filter(\.required).map(\.capability))
        return required.isSubset(of: grants) && grants.isSubset(of: supported.intersection(declared))
            && (!grants.contains("background.schedule") || grants.contains("core.health.read"))
    }
}

struct WorkspaceUIPluginInstallation: Decodable, Identifiable, Sendable {
    let manifest: WorkspaceUIPluginManifest
    let grants: [String]
    var id: String { manifest.id }
}

@MainActor
struct WorkspaceUIPluginsView: View {
    let endpoint: SloppyInstanceEndpoint
    let onClose: @MainActor () -> Void
    @Environment(\.theme) private var theme

    @State private var client: BackendHTTPClient
    @State private var installing: WorkspaceUIPluginPreview?
    @State private var grants: Set<String> = []
    @State private var installations: [WorkspaceUIPluginInstallation] = []
    @State private var importing = false
    @State private var exporting = false
    @State private var exportDocument: ArchiveDocument?
    @State private var filename = "sloppy-plugin.zip"
    @State private var busy = false
    @State private var health: [String: WorkspacePluginHealth] = [:]
    @State private var issue: String?
    @State private var panel: WorkspaceServerStatusDocument?

    private static let route = "/v1/ui-plugins"
    private static let maximumArchiveBytes = 2 * 1_024 * 1_024

    init(endpoint: SloppyInstanceEndpoint, onClose: @escaping @MainActor () -> Void) {
        self.endpoint = endpoint
        self.onClose = onClose
        _client = State(initialValue: BackendHTTPClient(endpoint: endpoint))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button(action: onClose) { Label("Back to Browser", systemImage: "chevron.left") }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("Import ZIP…") { importing = true }.disabled(busy || installing != nil)
            }
            .padding(12)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Plugins").font(.title2.bold())
                    Text("Active Core: \(endpoint.coordinatorBaseURL.host ?? "Unknown")")
                        .foregroundStyle(theme.colors.textSecondary)
                    Text("The reviewed Server Status panel can run here. Other packages are not executed.")
                        .font(.callout).foregroundStyle(theme.colors.textSecondary)
                    if let issue {
                        Text(issue).font(.callout).foregroundStyle(theme.colors.statusBlocked)
                            .accessibilityIdentifier("workspace-ui-plugins-error")
                    }
                    if let panel {
                        HStack {
                            Text("Server Status").font(.headline)
                            Spacer()
                            Button("Close panel") { self.panel = nil }
                        }
                        WorkspaceServerStatusWebView(document: panel, tokens: themeTokens) { method in
                            try await requestHealth(id: WorkspaceServerStatusDocument.pluginID, refresh: method == .refresh)
                        }
                        .id(panel.id)
                        .frame(height: 275)
                        .accessibilityIdentifier("workspace-server-status-web-panel")
                    }
                    if let installing { preview(installing) }
                    Divider()
                    if installations.isEmpty && !busy { Text("No plugins listed").foregroundStyle(theme.colors.textSecondary) }
                    ForEach(installations) { installation in
                        installationRow(installation)
                    }
                    Button("Reload plugins") { Task { await run { try await reload() } } }.disabled(busy)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
        }
        .background(theme.colors.surface)
        .accessibilityIdentifier("workspace-ui-plugins")
        .task { await run { try await reload() } }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.zip]) { result in
            Task { await run { try await previewArchive(at: result.get()) } }
        }
        .fileExporter(isPresented: $exporting, document: exportDocument, contentType: .zip, defaultFilename: filename) { result in
            if case .failure(let error) = result { issue = error.localizedDescription }
            exportDocument = nil
        }
    }

    private func preview(_ draft: WorkspaceUIPluginPreview) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Review unverified package").font(.headline)
            Text("\(draft.manifest.name) \(draft.manifest.version)")
            Text(draft.manifest.description).font(.callout)
            ForEach(draft.manifest.permissions) { permission in
                let supported = draft.supportedCapabilities.contains(permission.capability)
                let requirement = permission.required ? " · Required" : " · Optional"
                Toggle(isOn: grantBinding(permission.capability)) {
                    VStack(alignment: .leading) {
                        Text(Self.title(for: permission.capability) + requirement)
                        Text("Author’s reason: \(permission.reason)").font(.caption)
                        if !supported { Text("Not supported by this Core").font(.caption) }
                    }
                }
                .disabled(!supported || busy || (permission.capability == "background.schedule" && !grants.contains("core.health.read")))
            }
            HStack {
                Button("Cancel") { installing = nil; grants = [] }.disabled(busy)
                Button("Install package") { Task { await run { try await activate(draft) } } }
                    .disabled(busy || !draft.canActivate(grants: grants))
            }
        }
    }

    private func installationRow(_ installation: WorkspaceUIPluginInstallation) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(installation.manifest.name).font(.headline)
            Text("Version \(installation.manifest.version)").font(.caption)
            ForEach(installation.grants, id: \.self) { grant in
                HStack {
                    Text(Self.title(for: grant)).font(.callout)
                    Spacer(minLength: 4)
                    Button("Revoke") { Task { await run { try await revoke(grant, from: installation) } } }
                        .accessibilityLabel("Revoke \(Self.title(for: grant))")
                        .disabled(busy)
                }
            }
            if installation.grants.contains("core.health.read") {
                if let result = health[installation.id] {
                    Text(result.stale ? "Snapshot is stale" : "Core is running").font(.callout)
                    if let snapshot = result.snapshot {
                        Text("Core \(snapshot.version) · \(snapshot.updatedAt.formatted())").font(.caption)
                    }
                }
                HStack {
                    if WorkspaceServerStatusDocument.accepts(id: installation.id, version: installation.manifest.version) {
                        Button("Open web panel") { Task { await run { try await openPanel(installation) } } }
                    }
                    Button("Read snapshot") { Task { await run { try await loadHealth(installation, refresh: false) } } }
                    Button("Refresh now") { Task { await run { try await loadHealth(installation, refresh: true) } } }
                }
                .disabled(busy)
            }
            Button("Export ZIP…") { Task { await run { try await export(installation) } } }.disabled(busy || exporting)
            Divider()
        }
    }

    private func grantBinding(_ capability: String) -> Binding<Bool> {
        Binding(get: { grants.contains(capability) }, set: { enabled in
            if enabled { grants.insert(capability) } else {
                grants.remove(capability)
                if capability == "core.health.read" { grants.remove("background.schedule") }
            }
        })
    }

    private static func title(for capability: String) -> String {
        switch capability {
        case "core.health.read": "Read active Core status"
        case "background.schedule": "Schedule background refresh on Core"
        default: capability
        }
    }

    private func reload() async throws {
        panel = nil
        installations = try await client.get(Self.route)
    }

    private func run(_ operation: @MainActor () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        issue = nil
        defer { busy = false }
        do { try await operation() }
        catch is CancellationError { }
        catch { issue = error.localizedDescription }
    }

    private func previewArchive(at url: URL) async throws {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let bytes = try file.read(upToCount: Self.maximumArchiveBytes + 1) ?? Data()
        guard (22...Self.maximumArchiveBytes).contains(bytes.count) else { throw ArchiveError.invalidSize }
        let body = Archive(archiveBase64: bytes.base64EncodedString())
        installing = try await client.post(Self.route + "/preview", body: body)
        grants = []
    }

    private func activate(_ draft: WorkspaceUIPluginPreview) async throws {
        guard draft.canActivate(grants: grants) else { return }
        panel = nil
        let _: WorkspaceUIPluginInstallation = try await client.post(Self.route + "/activate", body: Activation(previewId: draft.previewId, grants: grants.sorted()))
        installing = nil
        grants = []
        try await reload()
    }

    private func revoke(_ grant: String, from installation: WorkspaceUIPluginInstallation) async throws {
        panel = nil
        let remaining = installation.grants.filter { $0 != grant && !(grant == "core.health.read" && $0 == "background.schedule") }
        let path = Self.route + "/" + BackendHTTPClient.encodePathSegment(installation.id)
        let _: WorkspaceUIPluginInstallation = try await client.patch(path, body: ["grants": remaining])
        health[installation.id] = nil
        try await reload()
    }

    private func loadHealth(_ installation: WorkspaceUIPluginInstallation, refresh: Bool) async throws {
        health[installation.id] = nil
        health[installation.id] = try await requestHealth(id: installation.id, refresh: refresh)
    }

    private func requestHealth(id: String, refresh: Bool) async throws -> WorkspacePluginHealth {
        let path = Self.route + "/" + BackendHTTPClient.encodePathSegment(id)
        if refresh { return try await client.post(path + "/refresh", body: [String: String]()) }
        return try await client.get(path + "/health", timeout: 4)
    }

    private func openPanel(_ installation: WorkspaceUIPluginInstallation) async throws {
        panel = nil
        let path = Self.route + "/" + BackendHTTPClient.encodePathSegment(installation.id) + "/panel"
        let response: WorkspacePluginPanelAssets = try await client.get(path)
        try Task.checkCancellation()
        panel = try WorkspaceServerStatusDocument(id: installation.id, version: installation.manifest.version, assets: response)
    }

    private var themeTokens: [String: String] {
        let colors = theme.colors
        return ["bg": colors.surface, "fg": colors.textPrimary, "muted": colors.textMuted,
                "border": colors.border, "accent": colors.accent].compactMapValues { color in
            guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return nil }
            return String(format: "#%02x%02x%02x", Int((rgb.redComponent * 255).rounded()),
                          Int((rgb.greenComponent * 255).rounded()), Int((rgb.blueComponent * 255).rounded()))
        }
    }

    private func export(_ installation: WorkspaceUIPluginInstallation) async throws {
        let archive: Archive = try await client.get(Self.route + "/" + BackendHTTPClient.encodePathSegment(installation.id) + "/package")
        guard let data = Data(base64Encoded: archive.archiveBase64), data.count <= Self.maximumArchiveBytes else {
            throw ArchiveError.invalidSize
        }
        exportDocument = ArchiveDocument(data: data)
        filename = "\(installation.id).sloppy-plugin.zip"
        exporting = true
    }

    private struct Archive: Codable { let archiveBase64: String }
    private struct Activation: Encodable { let previewId: UUID; let grants: [String] }
    private enum ArchiveError: LocalizedError {
        case invalidSize
        var errorDescription: String? { "The plugin archive is invalid or exceeds 2 MiB." }
    }

    private struct ArchiveDocument: FileDocument {
        static let readableContentTypes: [UTType] = [.zip]
        let data: Data
        init(data: Data) { self.data = data }
        init(configuration: ReadConfiguration) throws {
            guard let data = configuration.file.regularFileContents else { throw ArchiveError.invalidSize }
            self.data = data
        }
        func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
            FileWrapper(regularFileWithContents: data)
        }
    }
}

struct WorkspacePluginHealth: Codable, Sendable {
    struct Snapshot: Codable, Sendable {
        let status: String
        let version: String
        let updatedAt: Date
    }
    let snapshot: Snapshot?
    let stale: Bool
}

struct WorkspacePluginPanelAssets: Decodable, Sendable {
    struct Asset: Decodable, Sendable { let path: String; let base64: String }
    let entry: String
    let assets: [Asset]
}

struct WorkspaceServerStatusDocument {
    static let pluginID = "team.sloppy.server-status"
    private static let entry = "web/index.html"
    private static let pins = [
        entry: "3df04ad098d9d35c6379dd34643f895ded094a3a825d08d23993236a92de5029",
        "web/assets/app.css": "ed50d31b988e89ebe5369529955d353c3f52fad777e2b0342e2fc3fc5d969e0f",
        "web/assets/app.js": "851a6034ae1001080677f68015a029ee8fffe123a4e80d565340d3d97822e0ca"
    ]

    enum Method: String { case get = "health.get", refresh = "health.refresh" }

    let id = UUID()
    let html: String
    let childURL: String
    let bridgeDocumentID: String

    static func accepts(id: String, version: String) -> Bool { id == pluginID && version == "0.1.0" }

    init(id: String, version: String, assets: WorkspacePluginPanelAssets) throws {
        guard Self.accepts(id: id, version: version), assets.entry == Self.entry, assets.assets.count == Self.pins.count else {
            throw UnreviewedPanel()
        }
        var verified: [String: String] = [:]
        for file in assets.assets {
            guard verified[file.path] == nil, let pin = Self.pins[file.path], file.base64.utf8.count <= 16_384,
                  let bytes = Data(base64Encoded: file.base64),
                  SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == pin,
                  let text = String(data: bytes, encoding: .utf8) else { throw UnreviewedPanel() }
            verified[file.path] = text
        }
        guard let entry = verified[Self.entry], let css = verified["web/assets/app.css"],
              let js = verified["web/assets/app.js"] else { throw UnreviewedPanel() }
        let nonce = UUID().uuidString
        bridgeDocumentID = nonce
        let child = entry
            .replacingOccurrences(of: "<head>", with: """
                <head><meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'nonce-\(nonce)'; style-src 'nonce-\(nonce)'; form-action 'none'; base-uri 'none'">
                """)
            .replacingOccurrences(of: #"<link rel="stylesheet" href="assets/app.css">"#, with: "<style nonce=\"\(nonce)\">\(css)</style>")
            .replacingOccurrences(of: #"<script defer src="assets/app.js"></script>"#, with: "")
            .replacingOccurrences(of: "</body>", with: "<script nonce=\"\(nonce)\">\(js)</script></body>")
        childURL = "data:text/html;base64," + Data(child.utf8).base64EncodedString()
        html = """
        <!doctype html><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'nonce-\(nonce)'; style-src 'nonce-\(nonce)'; frame-src data:; form-action 'none'; base-uri 'none'">
        <style nonce="\(nonce)">html,body,iframe{margin:0;width:100%;height:100%;border:0;display:block}</style>
        <iframe title="Server Status" sandbox="allow-scripts"></iframe>
        <script nonce="\(nonce)">
        const panel = document.querySelector('iframe');
        window.addEventListener('message', event => {
          if (event.source !== panel.contentWindow || event.origin !== 'null' || event.data?.type !== 'sloppy.plugin.request') return;
          window.webkit.messageHandlers.sloppyServerStatus.postMessage({id: event.data.id, method: event.data.method, document: '\(nonce)'});
        });
        window.deliver = value => panel.contentWindow.postMessage(value, '*');
        panel.src = '\(childURL)';
        </script>
        """
    }

    private struct UnreviewedPanel: LocalizedError {
        var errorDescription: String? { "The web panel does not match the reviewed Server Status package. You can still read its Core snapshot." }
    }
}

@MainActor
struct WorkspaceServerStatusWebView: NSViewRepresentable {
    let document: WorkspaceServerStatusDocument
    let tokens: [String: String]
    let request: @MainActor (WorkspaceServerStatusDocument.Method) async throws -> WorkspacePluginHealth

    func makeCoordinator() -> Coordinator { Coordinator(owner: self) }

    func makeNSView(context: Context) -> WKWebView { makeWebView(coordinator: context.coordinator) }

    func makeWebView(coordinator: Coordinator, configure: (WKWebViewConfiguration) -> Void = { _ in }) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.userContentController.add(coordinator, name: "sloppyServerStatus")
        configure(config)
        let view = WKWebView(frame: .zero, configuration: config)
        coordinator.webView = view
        view.navigationDelegate = coordinator
        view.loadHTMLString(document.html, baseURL: nil)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        let previous = context.coordinator.owner.tokens
        context.coordinator.owner = self
        if previous != tokens { context.coordinator.sendTheme() }
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.invalidate()
        view.configuration.userContentController.removeScriptMessageHandler(forName: "sloppyServerStatus")
        view.stopLoading()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var owner: WorkspaceServerStatusWebView
        weak var webView: WKWebView?
        private var task: Task<Void, Never>?
        private var allowedShell = false
        private var allowedChild = false

        init(owner: WorkspaceServerStatusWebView) { self.owner = owner }

        func invalidate() {
            task?.cancel()
            task = nil
            webView = nil
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard webView === self.webView, let frame = action.targetFrame, let url = action.request.url?.absoluteString else { return .cancel }
            if frame.isMainFrame && !allowedShell && url == "about:blank" {
                allowedShell = true
                return .allow
            }
            if !frame.isMainFrame && !allowedChild && url == owner.document.childURL {
                allowedChild = true
                return .allow
            }
            return .cancel
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.webView === webView, allowedShell, allowedChild, message.frameInfo.isMainFrame,
                  message.frameInfo.request.url?.absoluteString == "about:blank",
                  let value = message.body as? [String: String], value["document"] == owner.document.bridgeDocumentID,
                  let id = value["id"],
                  id.utf8.count == 32, id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  let method = value["method"].flatMap(WorkspaceServerStatusDocument.Method.init(rawValue:)), task == nil else { return }
            sendTheme()
            task = Task { [weak self] in
                guard let self else { return }
                defer { self.task = nil }
                do {
                    let result = try await self.owner.request(method)
                    try Task.checkCancellation()
                    let encoder = JSONEncoder()
                    encoder.dateEncodingStrategy = .iso8601
                    let payload = try JSONSerialization.jsonObject(with: encoder.encode(result))
                    self.deliver(["type": "sloppy.plugin.response", "id": id, "result": payload])
                } catch {
                    guard !Task.isCancelled else { return }
                    self.deliver(["type": "sloppy.plugin.response", "id": id, "error": "Core unavailable"])
                }
            }
        }

        func sendTheme() { deliver(["type": "sloppy.plugin.theme", "tokens": owner.tokens]) }

        private func deliver(_ value: [String: Any]) {
            webView?.callAsyncJavaScript("window.deliver?.(message)", arguments: ["message": value], in: nil, in: .page) { _ in }
        }
    }
}
#endif
