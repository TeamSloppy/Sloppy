#if os(macOS)
import AppKit
import SwiftUI
import ScreenCaptureKit
import SloppyClientCore
import SloppyClientUI
import SloppyFeatureChat
import Testing
import SloppyUITestSupport
@testable import SloppyClient

@MainActor
private final class CanvasTestNotifications: AgentResponseNotificationScheduling {
    func prepareAuthorization() async {}
    func schedule(_ notification: AgentResponseCompletionNotification) async {}
}

@Suite("Desktop workspace layout", .appKitUI, .appKitIsolation)
@MainActor
struct WorkspaceLayoutTests {
    @Test func compactDockOverlaysTheWorkspaceAndResizingRestoresTheSplit() async throws {
        let state = WorkspaceDockState()
        let tab = state.open(.terminal)
        var primary = CGRect.zero
        var secondary = CGRect.zero
        var panel = CGRect.zero
        let host = NSHostingView(rootView: GeometryReader { proxy in
            let layout = DesktopWorkspaceLayout(width: proxy.size.width, dockPresented: state.isPresented, split: true)
            WorkspaceResizableSidePanel(state: state, reservedContentWidth: layout.inspector,
                minimumPanelWidth: DesktopWorkspaceLayout.minimumDockWidth, minimumContentWidth: layout.contentMinimum) {
                HStack(spacing: 0) {
                    DesktopSplitContentView(fraction: 0.12, secondarySelected: true, onFractionChange: { _ in }, onClearSplit: {}) {
                        Color.gray.onGeometryChange(for: CGRect.self) { $0.frame(in: .named("layout")) } action: { primary = $0 }
                    } secondary: {
                        Color.blue.onGeometryChange(for: CGRect.self) { $0.frame(in: .named("layout")) } action: { secondary = $0 }
                    }
                    if layout.inspector > 0 { Color.gray.frame(width: layout.inspector) }
                }
            } panel: {
                WorkspaceDockView(state: state, onOpen: { state.open($0) }) { _ in Color.black }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("layout")) } action: { panel = $0 }
            }
        }.coordinateSpace(name: "layout").environment(\.theme, .sloppyDark))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 600),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        for width: CGFloat in [1080, 640, 920, 1320] {
            window.setContentSize(NSSize(width: width, height: 600))
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(150))
            #expect(abs(panel.maxX - width) < 1)
            #expect(panel.width >= 320)
            if width == 640 {
                #expect(abs(secondary.width - width) < 1)
                #expect(panel.minX < secondary.maxX)
            } else {
                #expect(secondary.maxX <= panel.minX + 1)
                if width >= 984 {
                    #expect(primary.width >= 320)
                    #expect(secondary.width >= 320)
                    #expect(abs(secondary.minX - primary.maxX - 24) < 1)
                } else {
                    #expect(secondary.width >= 480)
                }
            }
            #expect(state.selectedID == tab.id)
            #expect(state.preferredWidth == 480)
        }
    }
}

@Suite("Workspace dock rendering", .serialized, .appKitUI, .appKitIsolation)
@MainActor
struct WorkspaceDockRenderingTests {
    @Test func canvasOpensWithRoomToWorkAndSwitchesPanelsInACompactWindow() async throws {
        AppKitTestAccessibility.enable()
        let summary = #"{"id":"canvas-history","agentId":"planner","title":"Project planning","messageCount":1,"kind":"chat","updatedAt":"2026-10-01T00:00:00Z","workspaceId":"other","workspaceIds":["other","design"]}"#
        let markdown = "See [Plan](https://example.com/plan)."
        let messages = #"[{"id":"source-message","role":"user","createdAt":"2026-10-01T00:00:00Z","segments":[{"kind":"attachment","attachment":{"id":"plan-source","name":"plan.md","mimeType":"text/plain","sizeBytes":12}}]},{"id":"saved-plan","role":"assistant","createdAt":"2026-10-01T00:00:01Z","segments":[{"kind":"text","text":"\#(markdown)"}]}]"#
        let history = Data(#"{"summary":\#(summary),"events":[],"messages":\#(messages)}"#.utf8)
        let server = try BrowserHTTPFixture(responses: [
            "/v1/workspaces/design": ("application/json", Data(#"{"id":"design","title":"Project planning","description":"","ownerId":"user","revision":1,"isArchived":false,"createdAt":"2026-10-01T00:00:00Z","updatedAt":"2026-10-01T00:00:00Z"}"#.utf8)),
            "/v1/workspaces/other": ("application/json", Data(#"{"id":"other","title":"Research notes","description":"","ownerId":"user","revision":0,"isArchived":false,"createdAt":"2026-10-01T00:00:00Z","updatedAt":"2026-10-01T00:00:00Z"}"#.utf8)),
            "/v1/workspaces/design/document": ("application/json", Data("""
                {"document":{"workspaceId":"design","schemaVersion":1,"revision":0,"elements":[],"connections":[]}}
                """.utf8)),
            "/v1/workspaces/design/transactions": ("application/json", Data("""
                {"id":"first-note","workspaceId":"design","revision":1,"operations":[]}
                """.utf8)),
            "/v1/agent-sessions?includeWorkers=true&agentId=planner": ("application/json", Data("[\(summary)]".utf8)),
            "/v1/agents/planner/sessions/canvas-history": ("application/json", history),
            "/v1/agents/planner/sessions/canvas-history?eventLimit=64": ("application/json", history),
            "/v1/agents/planner/sessions/canvas-history/approval-policy": ("application/json", Data(#"{"mode":"ask_for_approval"}"#.utf8)),
            "/v1/agents": ("application/json", Data("""
                [{"id":"planner","displayName":"Planner","role":""}]
                """.utf8))
        ])
        let api = SloppyAPIClient(baseURL: try await server.start(), authSessionStore: AuthSessionStore(persistence: .memory))
        let model = CanvasWorkspaceViewModel(apiClient: api, makeChat: { context in
            ChatScreenViewModel(apiClient: api, cacheStore: ClientCacheStore(path: ":memory:"),
                settings: ClientSettings(), connectionMonitor: ConnectionMonitor(baseURL: api.baseURL),
                restoresLastSession: false, workspaceContext: context,
                responseNotificationScheduler: CanvasTestNotifications(),
                sessionStreamProvider: { _, _ in AsyncStream { $0.finish() } }, onOpenSettings: { _ in })
        })
        model.openWorkspace(.init(id: "design", title: "Project planning", ownerId: "user"))
        for _ in 0..<100 {
            if (model.document != nil && !model.isLoadingDocument) || model.pageError != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(model.document != nil)
        #expect(model.visiblePanel == nil)
        #expect(!model.isMiniMapPresented)

        let host = NSHostingView(rootView: CanvasWorkspaceEditorView(viewModel: model)
            .theme(.sloppyDark).preferredColorScheme(.dark))
        let window = NSWindow(contentRect: NSRect(x: 150, y: 150, width: 920, height: 620),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }

        func button(_ identifier: String) async throws -> NSObject {
            for _ in 0..<100 {
                host.layoutSubtreeIfNeeded()
                if let element = AppKitTestAccessibility.element(in: host, identifier: identifier) {
                    return element
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            return try #require(AppKitTestAccessibility.element(in: host, identifier: identifier))
        }

        func capture(_ name: String, view: NSView? = nil) throws {
            guard let directory = ProcessInfo.processInfo.environment["SLOPPY_DOCK_SCREENSHOTS"] else { return }
            let renderedView = view ?? host
            renderedView.layoutSubtreeIfNeeded()
            let bitmap = try #require(renderedView.bitmapImageRepForCachingDisplay(in: renderedView.bounds))
            renderedView.cacheDisplay(in: renderedView.bounds, to: bitmap)
            try #require(bitmap.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
        }

        try await Task.sleep(for: .milliseconds(200))
        try capture("canvas-empty")
        let askAgent = try await button("canvas-workspace-ask-agent")
        #expect(AppKitTestAccessibility.press(askAgent))
        #expect(model.visiblePanel == .agent)
        let chat = try #require(model.chat)
        await chat.waitForInitialData()
        #expect(chat.selectedAgent?.id == "planner")
        #expect(chat.selectedSessionId == "canvas-history")
        #expect(chat.workspaceIdsForSources == ["other", "design"])
        for _ in 0..<100 {
            if chat.transcript.messages.contains(where: { $0.id == "saved-plan" }) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(chat.transcript.messages.first { $0.id == "saved-plan" }?.textContent == markdown)
        _ = try await button("chat.composer.trailing-action")
        func descendants(_ view: NSView) -> [NSView] {
            view.subviews.flatMap { [$0] + descendants($0) }
        }
        let editor = try #require(descendants(host).compactMap { $0 as? NSTextView }.first { $0.isEditable })
        #expect(window.makeFirstResponder(editor))
        editor.insertText("Continue the plan", replacementRange: NSRange(location: 0, length: 0))
        #expect(chat.composerDraft.text == "Continue the plan")
        try await Task.sleep(for: .milliseconds(250))
        try capture("canvas-agent")

        window.setContentSize(NSSize(width: 452, height: 620))
        try await Task.sleep(for: .milliseconds(250))
        let send = try await button("chat.composer.trailing-action")
        let sendFrame = try #require(AppKitTestAccessibility.frame(of: send))
        #expect(sendFrame.maxX <= window.frame.maxX - 2)
        try capture("canvas-agent-compact")
        let layers = try await button("canvas-workspace-toggle-layers")
        #expect(AppKitTestAccessibility.press(layers))
        #expect(model.visiblePanel == .layers)

        let addNote = try await button("canvas-workspace-add-note")
        #expect(AppKitTestAccessibility.press(addNote))
        for _ in 0..<100 {
            if model.document?.revision == 1, model.selectedElementID != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(model.document?.revision == 1)
        let note = try #require(model.document?.elements.first)
        #expect(note.kind == .sticky)
        #expect(model.selectedElementID == note.id)

        let closeLayers = try await button("canvas-workspace-toggle-layers")
        #expect(AppKitTestAccessibility.press(closeLayers))
        #expect(model.visiblePanel == nil)

        var openedSources: [String] = []
        let sources = NSHostingView(rootView: WorkspaceChatSources(chat: chat, onOpenAttachment: {
            openedSources.append($0.id)
        }).environment(\.openCanvasInSidePanel, { canvas, _ in
            openedSources.append(canvas.id)
        }).theme(.sloppyDark).preferredColorScheme(.dark))
        window.contentView = sources
        try await Task.sleep(for: .milliseconds(200))
        let canvasSource = try #require(AppKitTestAccessibility.element(in: sources, identifier: "chat.sources.canvas.design"))
        let fileSource = try #require(AppKitTestAccessibility.element(in: sources, identifier: "chat.sources.file.plan-source"))
        #expect(AppKitTestAccessibility.press(canvasSource))
        #expect(AppKitTestAccessibility.press(fileSource))
        for _ in 0..<100 {
            if openedSources.contains("design") { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(Set(openedSources) == Set(["design", "plan-source"]))
        try capture("chat-sources", view: sources)
    }

    @Test func blankBrowserToolsOpenTabsAndAddressActionFocusesField() async throws {
        AppKitTestAccessibility.enable()
        let state = WorkspaceDockState()
        let tab = state.open(.browser)
        let model = try #require(tab.browser)
        let host = NSHostingView(rootView:
            WorkspaceDockView(state: state, onOpen: { state.open($0) }) { tab in
                if let browser = tab.browser {
                    WorkspaceBrowserPanelView(viewModel: browser, onOpenTool: { state.open($0) })
                } else {
                    Text(tab.title)
                }
            }
            .environment(\.theme, .sloppyDark)
            .preferredColorScheme(.dark)
        )
        let window = NSWindow(contentRect: NSRect(x: 150, y: 150, width: 700, height: 520),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(250))

        for width in [320.0, 700.0] {
            window.setContentSize(NSSize(width: width, height: 520))
            try await Task.sleep(for: .milliseconds(150))
            host.layoutSubtreeIfNeeded()
            if let directory = ProcessInfo.processInfo.environment["SLOPPY_DOCK_SCREENSHOTS"] {
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let image = try #require(bitmap.representation(using: .png, properties: [:]))
                try image.write(to: URL(fileURLWithPath: directory).appendingPathComponent("browser-start-\(Int(width)).png"))
            }
        }

        let focus = try #require(AppKitTestAccessibility.element(in: host, identifier: "workspace-browser-focus-address"))
        #expect(AppKitTestAccessibility.press(focus))
        try await Task.sleep(for: .milliseconds(100))
        #expect(window.firstResponder is NSTextView)
        let retainedRuntime = model.ensureBrowserRuntime()
        let addTab = try #require(AppKitTestAccessibility.element(in: host, identifier: "workspace.dock.add-tab"))
        #expect(AppKitTestAccessibility.press(addTab))
        try await Task.sleep(for: .milliseconds(100))
        let newBrowser = try #require(state.selectedTab)
        #expect(newBrowser.kind == .browser)
        #expect(newBrowser.id != tab.id)
        #expect(state.tabs.count == 2)
        #expect(tab.browser === model)
        #expect(model.ensureBrowserRuntime() === retainedRuntime)
        state.close(newBrowser.id)
        state.select(tab)
        try await Task.sleep(for: .milliseconds(100))
        let files = try #require(AppKitTestAccessibility.element(in: host, identifier: "workspace-browser-tool.files"))
        _ = AppKitTestAccessibility.press(files)
        #expect(state.selectedID == tab.id)
        let terminal = try #require(AppKitTestAccessibility.element(in: host, identifier: "workspace-browser-tool.terminal"))
        #expect(AppKitTestAccessibility.press(terminal))
        #expect(state.selectedTab?.kind == .terminal)
        #expect(state.tabs.count == 2)
        #expect(tab.browser === model)
        #expect(AppKitTestAccessibility.element(in: host, identifier: "workspace.dock.tools") != nil)
    }

    @Test func middleClickClosesLastTabAndHidesPanel() async throws {
        let state = WorkspaceDockState()
        state.open(.sideChat)
        state.open(.browser)
        let host = NSHostingView(rootView:
            WorkspaceDockView(state: state, onOpen: { state.open($0) }) { tab in
                Text(tab.title)
            }
            .environment(\.theme, .sloppyDark)
            .preferredColorScheme(.dark)
        )
        let window = NSWindow(
            contentRect: NSRect(x: 150, y: 150, width: 480, height: 320),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()

        func descendants(of view: NSView) -> [NSView] {
            view.subviews.flatMap { [$0] + descendants(of: $0) }
        }

        for _ in 0..<2 {
            let tabID = try #require(state.tabs.first?.id)
            let closeArea = try #require(descendants(of: host).compactMap {
                $0 as? MiddleClickCloseNSView
            }.first)
            let cgEvent = try #require(CGEvent(
                mouseEventSource: nil,
                mouseType: .otherMouseUp,
                mouseCursorPosition: .zero,
                mouseButton: .center
            ))
            let event = try #require(NSEvent(cgEvent: cgEvent))
            #expect(event.buttonNumber == 2)
            closeArea.otherMouseUp(with: event)
            try await Task.sleep(for: .milliseconds(50))
            #expect(!state.tabs.contains(where: { $0.id == tabID }))
        }

        #expect(state.tabs.isEmpty)
        #expect(!state.isPresented)
        #expect(state.selectedTab == nil)
        state.toggleVisibility()
        try await Task.sleep(for: .milliseconds(50))
        #expect(state.tabs.count == 1)
        #expect(state.selectedTab?.kind == .browser)
        if let directory = ProcessInfo.processInfo.environment["SLOPPY_DOCK_SCREENSHOTS"] {
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let image = try #require(bitmap.representation(using: .png, properties: [:]))
            try image.write(to: URL(fileURLWithPath: directory).appendingPathComponent("dock-new-browser.png"))
        }
    }

    @Test func rendersTabsResizesAndKeepsBlankBrowserDark() async throws {
        let state = WorkspaceDockState()
        let browser = state.open(.browser)
        state.open(.terminal)
        state.open(.sideChat)
        state.select(browser)
        let library = CanvasWorkspaceViewModel()
        var contentFrame = CGRect.zero
        var panelFrame = CGRect.zero
        let host = NSHostingView(rootView: WorkspaceResizableSidePanel(state: state) {
            HStack(spacing: 0) {
                CanvasWorkspaceLibraryView(viewModel: library, allowsProjectSelection: false)
                ProjectModeRail(selectedSection: .workspaces, onSelect: { _ in })
            }
            .background(AppTheme.sloppyDark.colors.background)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("panel-test")) } action: { contentFrame = $0 }
        } panel: {
            WorkspaceDockView(state: state, onOpen: { state.open($0) }) { tab in
                if let browser = tab.browser {
                    WorkspaceBrowserPanelView(viewModel: browser, onOpenTool: { state.open($0) })
                }
                else { Text(tab.title) }
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("panel-test")) } action: { panelFrame = $0 }
        }.coordinateSpace(name: "panel-test").environment(\.theme, .sloppyDark).preferredColorScheme(.dark))
        let window = NSWindow(contentRect: NSRect(x: 150, y: 150, width: 1200, height: 720),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(350))
        host.layoutSubtreeIfNeeded()
        let webView = try #require(browser.browser?.browserRuntime?.webView)
        let originalWidth = webView.bounds.width
        #expect(abs(originalWidth - 480) < 4)
        #expect(contentFrame.width > 0)
        #expect(abs(contentFrame.maxX - panelFrame.minX) < 0.5)

        // Dispatch real pointer events through this test window's AppKit event path.
        for (type, x) in [(NSEvent.EventType.leftMouseDown, 716.0), (.leftMouseDragged, 516.0), (.leftMouseUp, 516.0)] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 350), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            window.sendEvent(event)
            try await Task.sleep(for: .milliseconds(80))
        }
        host.layoutSubtreeIfNeeded()
        #expect(state.preferredWidth > 600)
        #expect(webView.bounds.width > originalWidth + 100)

        state.hide()
        try await Task.sleep(for: .milliseconds(300))
        state.toggleVisibility()
        try await Task.sleep(for: .milliseconds(350))
        #expect(browser.browser?.browserRuntime?.webView === webView)
        #expect(state.selectedID == browser.id)

        if let directory = ProcessInfo.processInfo.environment["SLOPPY_DOCK_SCREENSHOTS"] {
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let image = try #require(bitmap.representation(using: .png, properties: [:]))
            try image.write(to: URL(fileURLWithPath: directory).appendingPathComponent("dock-wide.png"))
            if CGPreflightScreenCaptureAccess() {
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                if let ownWindow = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) {
                    let configuration = SCStreamConfiguration()
                    configuration.width = Int(window.frame.width * window.backingScaleFactor)
                    configuration.height = Int(window.frame.height * window.backingScaleFactor)
                    configuration.showsCursor = false
                    let capture = try await SCScreenshotManager.captureImage(
                        contentFilter: SCContentFilter(desktopIndependentWindow: ownWindow), configuration: configuration)
                    let png = try #require(NSBitmapImageRep(cgImage: capture).representation(using: .png, properties: [:]))
                    try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("dock-wide-window.png"))
                }
            }
        }
    }

    @Test func enterLoadsPageAndArrowOpensCurrentPageExternally() async throws {
        AppKitTestAccessibility.enable()
        let server = try BrowserHTTPFixture()
        let url = try await server.start()
        let suite = "WorkspaceBrowserHistoryTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = WorkspaceWebViewModel(history: WorkspaceBrowserHistory(defaults: defaults))
        try server.allowHTTP(in: model)
        var externallyOpenedURL: URL?
        let host = NSHostingView(rootView: WorkspaceBrowserPanelView(viewModel: model)
            .environment(\.openURL, OpenURLAction { url in
                externallyOpenedURL = url
                return .handled
            })
            .environment(\.theme, .sloppyDark)
            .preferredColorScheme(.dark))
        let window = NSWindow(contentRect: NSRect(x: 150, y: 150, width: 700, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(200))
        let externalButton = try #require(AppKitTestAccessibility.element(in: host, identifier: "workspace-browser-open-external"))
        #expect((externalButton as AnyObject).isAccessibilityEnabled?() == false)
        func descendants(_ view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + descendants($0) } }
        let field = try #require(descendants(host).compactMap { $0 as? NSTextField }.first {
            $0.accessibilityIdentifier() == "workspace-browser-address" || $0.placeholderString == "Enter a URL"
        })
        #expect(!descendants(host).compactMap { $0 as? NSButton }.contains { $0.title == "Open" })
        model.addressText = url.absoluteString
        try await Task.sleep(for: .milliseconds(50))
        #expect(window.makeFirstResponder(field))
        let enter = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        window.sendEvent(enter)
        for _ in 0..<500 {
            if model.pageTitle == "Loaded through HTTP" { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(model.lastError == nil)
        #expect(model.currentURL == url)
        #expect(try await model.ensureBrowserRuntime().read().title == "Loaded through HTTP")
        #expect(model.pageTitle == "Loaded through HTTP")
        #expect(model.history.sites.first?.url == url)
        #expect(model.history.sites.first?.title == "Loaded through HTTP")
        model.addressText = "https://example.com/unsent-draft"
        try await Task.sleep(for: .milliseconds(100))
        let loadedExternalButton = try #require(AppKitTestAccessibility.element(in: host, identifier: "workspace-browser-open-external"))
        #expect((loadedExternalButton as AnyObject).isAccessibilityEnabled?() == true)
        #expect(AppKitTestAccessibility.press(loadedExternalButton))
        #expect(externallyOpenedURL == url)
        #expect(model.currentURL == url)
        if let directory = ProcessInfo.processInfo.environment["SLOPPY_DOCK_SCREENSHOTS"] {
            model.addressText = url.absoluteString
            for width in [320.0, 700.0] {
                window.setContentSize(NSSize(width: width, height: 500))
                try await Task.sleep(for: .milliseconds(150))
                host.layoutSubtreeIfNeeded()
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let image = try #require(bitmap.representation(using: .png, properties: [:]))
                try image.write(to: URL(fileURLWithPath: directory).appendingPathComponent("browser-external-\(Int(width)).png"))
            }
        }
        withExtendedLifetime(server) {}
    }

    @Test func recentSiteOpensInANewBrowserTab() async throws {
        AppKitTestAccessibility.enable()
        let suite = "WorkspaceBrowserHistoryTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = WorkspaceBrowserHistory(defaults: defaults)
        let server = try BrowserHTTPFixture()
        let url = try await server.start()
        let previous = WorkspaceWebViewModel(history: history)
        try server.allowHTTP(in: previous)
        _ = try await previous.ensureBrowserRuntime().open(url: url.absoluteString)
        #expect(history.sites.first?.url == url)
        let model = WorkspaceWebViewModel(history: history)
        try server.allowHTTP(in: model)
        let host = NSHostingView(rootView: WorkspaceBrowserPanelView(viewModel: model)
            .environment(\.theme, .sloppyDark).preferredColorScheme(.dark))
        let window = NSWindow(contentRect: NSRect(x: 150, y: 150, width: 700, height: 600),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(200))
        if let directory = ProcessInfo.processInfo.environment["SLOPPY_DOCK_SCREENSHOTS"] {
            for width in [320.0, 700.0] {
                window.setContentSize(NSSize(width: width, height: 600))
                try await Task.sleep(for: .milliseconds(100))
                host.layoutSubtreeIfNeeded()
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let image = try #require(bitmap.representation(using: .png, properties: [:]))
                try image.write(to: URL(fileURLWithPath: directory).appendingPathComponent("recent-sites-\(Int(width)).png"))
            }
        }
        let recent = try #require(AppKitTestAccessibility.element(in: host, identifier: "workspace-browser-recent.0"))
        #expect(AppKitTestAccessibility.press(recent))
        for _ in 0..<200 where model.pageTitle != "Loaded through HTTP" {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(model.currentURL == url)
        #expect(model.pageTitle == "Loaded through HTTP")
        #expect(history.sites.count == 1)
        withExtendedLifetime(server) {}
    }

    @Test func terminalRetainsShellAndBufferAcrossViewRemoval() async throws {
        let session = WorkspaceTerminalSession(id: UUID(), workingDirectory: FileManager.default.temporaryDirectory)
        let view = session.localTerminalView()
        defer { session.terminate() }
        let process = try #require(view.process)
        let pid = process.shellPid
        #expect(pid > 0)
        let token = "dock-retained-\(UUID().uuidString)"
        process.send(data: Array("printf '\\n\(token)\\n'\n".utf8)[...])
        for _ in 0..<100 {
            if String(decoding: view.getTerminal().getBufferAsData(), as: UTF8.self).contains(token) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let host = NSHostingView(rootView: WorkspaceTerminalMacHostView(session: session, onHostReady: { _ in }))
        host.frame = NSRect(x: 0, y: 0, width: 600, height: 350)
        host.layoutSubtreeIfNeeded()
        // This is what happens when SwiftUI switches tabs / hides the panel.
        WorkspaceTerminalMacHostView.dismantleNSView(view, coordinator: .init())
        let restored = session.localTerminalView()
        #expect(restored === view)
        #expect(restored.process.shellPid == pid)
        #expect(String(decoding: restored.getTerminal().getBufferAsData(), as: UTF8.self).contains(token))
        session.terminate()
        #expect(!session.isRunning)
    }
}
#endif
