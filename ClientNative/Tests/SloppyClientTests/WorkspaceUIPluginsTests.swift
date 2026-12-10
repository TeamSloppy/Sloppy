#if os(macOS)
import Foundation
import Testing
import WebKit
@testable import SloppyClient

struct WorkspaceUIPluginsTests {
    @Test func installRequiresExplicitHealthGrantAndRejectsUnsupportedGrants() throws {
        let preview = try JSONDecoder().decode(WorkspaceUIPluginPreview.self, from: Data("""
        {
          "previewId":"C47FE231-6815-47C4-8EAA-5473816243A6",
          "manifest":{"id":"team.sloppy.server-status","name":"Server Status","version":"0.1.0","description":"Health",
            "permissions":[
              {"capability":"core.health.read","required":true,"reason":"Show health"},
              {"capability":"background.schedule","required":false,"reason":"Refresh health"},
              {"capability":"computer.input","required":false,"reason":"Unsupported"}
            ]},
          "supportedCapabilities":["core.health.read", "background.schedule"]
        }
        """.utf8))
        #expect(!preview.canActivate(grants: []))
        #expect(!preview.canActivate(grants: ["background.schedule"]))
        #expect(preview.canActivate(grants: ["core.health.read"]))
        #expect(preview.canActivate(grants: ["core.health.read", "background.schedule"]))
        #expect(!preview.canActivate(grants: ["core.health.read", "computer.input"]))
    }

    private func referenceAssets() throws -> WorkspacePluginPanelAssets {
        let root = (0..<4).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
            .appendingPathComponent("Examples/UIPlugins/ServerStatus")
        let paths = ["web/index.html", "web/assets/app.css", "web/assets/app.js"]
        return try WorkspacePluginPanelAssets(entry: paths[0], assets: paths.map {
            .init(path: $0, base64: try Data(contentsOf: root.appendingPathComponent($0)).base64EncodedString())
        })
    }

    @Test func rejectsChangedAssetAndUnknownMethod() throws {
        let assets = try referenceAssets()
        let id = WorkspaceServerStatusDocument.pluginID
        _ = try WorkspaceServerStatusDocument(id: id, version: "0.1.0", assets: assets)
        let changed = WorkspacePluginPanelAssets(entry: assets.entry, assets: Array(assets.assets.dropLast()) + [
            .init(path: "web/assets/app.js", base64: Data("// different".utf8).base64EncodedString())
        ])
        #expect(throws: (any Error).self) { try WorkspaceServerStatusDocument(id: id, version: "0.1.0", assets: changed) }
        #expect(throws: (any Error).self) { try WorkspaceServerStatusDocument(id: id, version: "0.1.1", assets: assets) }
        #expect(WorkspaceServerStatusDocument.Method(rawValue: "health.get") == .get)
        #expect(WorkspaceServerStatusDocument.Method(rawValue: "health.refresh") == .refresh)
        #expect(WorkspaceServerStatusDocument.Method(rawValue: "network.http") == nil)
    }

    @MainActor
    @Test func reviewedWebKitPanelDisplaysAndRefreshesHealth() async throws {
        let document = try WorkspaceServerStatusDocument(id: WorkspaceServerStatusDocument.pluginID,
                                                         version: "0.1.0", assets: referenceAssets())
        var methods: [WorkspaceServerStatusDocument.Method] = []
        let host = WorkspaceServerStatusWebView(document: document, tokens: ["bg": "#222222"]) { method in
            methods.append(method)
            return .init(snapshot: .init(status: "running", version: "fixture-version", updatedAt: .now), stale: false)
        }
        let coordinator = host.makeCoordinator()
        let probe = PluginFrameProbe()
        let view = host.makeWebView(coordinator: coordinator) { configuration in
            let controller = configuration.userContentController
            controller.add(probe, contentWorld: .defaultClient, name: "pluginTestProbe")
            controller.addUserScript(WKUserScript(
                source: "if (window !== parent) window.webkit.messageHandlers.pluginTestProbe.postMessage(null)",
                injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: .defaultClient
            ))
        }
        defer {
            view.configuration.userContentController.removeScriptMessageHandler(forName: "pluginTestProbe", contentWorld: .defaultClient)
            WorkspaceServerStatusWebView.dismantleNSView(view, coordinator: coordinator)
        }
        #expect(!view.configuration.websiteDataStore.isPersistent)
        for _ in 0..<50 where probe.frame == nil { try await Task.sleep(for: .milliseconds(100)) }
        let frame = try #require(probe.frame)
        var version: String?
        for _ in 0..<50 where version != "fixture-version" {
            version = try await view.callAsyncJavaScript("return document.querySelector('#version').textContent",
                                                        arguments: [:], in: frame, contentWorld: .defaultClient) as? String
            if version != "fixture-version" { try await Task.sleep(for: .milliseconds(100)) }
        }
        #expect(version == "fixture-version")
        try #require(methods == [.get])
        _ = try await view.callAsyncJavaScript("document.querySelector('#refresh').click()",
                                             arguments: [:], in: frame, contentWorld: .defaultClient)
        for _ in 0..<30 where methods.count < 2 { try await Task.sleep(for: .milliseconds(100)) }
        #expect(methods == [.get, .refresh])
    }

}

@MainActor
private final class PluginFrameProbe: NSObject, WKScriptMessageHandler {
    var frame: WKFrameInfo?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if !message.frameInfo.isMainFrame { frame = message.frameInfo }
    }
}
#endif
