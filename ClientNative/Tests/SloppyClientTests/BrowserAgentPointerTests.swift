#if os(macOS)
import AppKit
import SloppyClientCore
import SloppyClientUI
import WebKit
import SwiftUI
import Testing
import SloppyUITestSupport
@testable import SloppyClient

@Suite("Browser agent pointer", .appKitUI, .appKitIsolation)
@MainActor
struct BrowserAgentPointerTests {
    @Test func followsObservedElementAndClearsOnStop() async throws {
        let runtime = WorkspaceBrowserToolRuntime()
        runtime.webView.loadHTMLString("<button id='go' onclick='this.textContent=\"Done\"'>Go</button>", baseURL: nil)
        _ = try await runtime.read()
        runtime.agentID = "Yadev"
        runtime.agentPaletteID = "mint"
        _ = try await runtime.click(selector: "#go")
        #expect(runtime.agentPointer.state.point != nil)
        #expect(runtime.agentPointer.state.agentID == "Yadev")
        #expect(try await runtime.read().visibleText == "Done")
        let point = try #require(runtime.agentPointer.state.point)
        #expect((0...1).contains(point.x) && (0...1).contains(point.y))
        #expect(runtime.webView.subviews.last?.hitTest(.zero) == nil)
        runtime.stop()
        #expect(runtime.agentPointer.state.point == nil)
    }

    @Test func sessionKeepsPointerOnItsOwnBrowseTabUntilExpiry() async throws {
        let key = "pointer-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let fixture = try BrowserHTTPFixture()
        let url = try await fixture.start()
        let tabs = BrowserWorkspaceState(defaults: defaults, startsPageMaintenance: false)
        try fixture.allowHTTP(in: tabs)
        tabs.open(url.appendingPathComponent("first"), inNewTab: true)
        let first = try #require(tabs.selectedID)
        tabs.open(url.appendingPathComponent("second"), inNewTab: true)
        let second = try #require(tabs.selectedID)
        tabs.select(first)
        let window = NSWindow(contentRect: NSRect(x: 100, y: 120, width: 900, height: 640),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView:
            BrowserWorkspaceView(state: tabs, onAskAgent: { _ in }, onCollect: { _ in }).theme(.sloppyDark))
        window.makeKeyAndOrderFront(nil)
        defer { window.contentView = nil; window.close() }
        let firstPage = try #require(tabs.pages[first])
        let secondPage = try #require(tabs.pages[second])
        let firstRuntime = firstPage.ensureBrowserRuntime()
        let secondRuntime = secondPage.ensureBrowserRuntime()
        _ = try await firstRuntime.read()
        _ = try await firstRuntime.evaluate(expression: "document.body.innerHTML = '<button id=go>Click me</button>'")
        let session = WorkspaceBrowserSession(apiClient: SloppyAPIClient(), agentID: "agent-id", sessionID: "browse",
            viewModel: firstPage, workspace: tabs, agentName: "Yadev") {}
        let command = try JSONDecoder().decode(WorkspaceBrowserCommand.self, from: Data("""
        {"id":"click","name":"click","input":{"selector":"#go"}}
        """.utf8))
        let result = await session.execute(command)
        try #require(result.error == nil, "\(result.error ?? "")")
        #expect(firstRuntime.agentPointer.state.agentName == "Yadev")
        try #require(firstRuntime.agentPointer.state.point != nil)
        #expect(firstRuntime.webView.window === window)
        if let directory = ProcessInfo.processInfo.environment["SLOPPY_AGENT_POINTER_ARTIFACTS"] {
            try await Task.sleep(for: .milliseconds(90))
            try capturePointerWindow(window, directory: directory, name: "browse-pointer")
        }
        tabs.select(second)
        session.viewModel = secondPage
        try await Task.sleep(for: .milliseconds(120))
        #expect(secondRuntime.webView.window === window)
        #expect(firstRuntime.webView.window == nil)
        #expect(secondRuntime.agentPointer.state.point == nil)
        if let directory = ProcessInfo.processInfo.environment["SLOPPY_AGENT_POINTER_ARTIFACTS"] {
            try capturePointerWindow(window, directory: directory, name: "browse-other-tab")
        }
        try await Task.sleep(for: .seconds(1))
        #expect(firstRuntime.agentPointer.state.point == nil)
    }
}

@MainActor
func capturePointerWindow(_ window: NSWindow, directory: String, name: String) throws {
    // Capture the real composed window, including WebKit and the native overlay.
    let target = URL(fileURLWithPath: directory).appendingPathComponent("\(name).png")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    process.arguments = ["-x", "-o", "-l", String(window.windowNumber), target.path]
    try process.run()
    process.waitUntilExit()
    try #require(process.terminationStatus == 0)
}
#endif
