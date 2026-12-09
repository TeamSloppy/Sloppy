#if os(macOS)
import Foundation
import Testing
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
}
#endif
