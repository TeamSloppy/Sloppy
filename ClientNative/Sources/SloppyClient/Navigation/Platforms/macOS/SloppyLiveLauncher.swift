#if os(macOS)
import AppKit
import SloppyClientUI
import SwiftUI

@MainActor
enum SloppyLiveLauncher {
    static func open() {
        Task {
            let workspace = NSWorkspace.shared
            let identifier = "team.sloppy.desktop-companion"
            let sibling = Bundle.main.bundleURL.deletingLastPathComponent()
                .appendingPathComponent("Sloppy Desktop Companion.app")
            let candidates = [sibling, workspace.urlForApplication(withBundleIdentifier: identifier)].compactMap { $0 }
            guard let target = candidates.first(where: { url in
                guard let bundle = Bundle(url: url), bundle.bundleIdentifier == identifier,
                      let types = bundle.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] else { return false }
                return types.contains { ($0["CFBundleURLSchemes"] as? [String])?.contains("sloppy-live") == true }
            }), let url = URL(string: "sloppy-live://open") else {
                let alert = NSAlert()
                alert.messageText = "Sloppy Live needs Desktop Companion"
                alert.informativeText = "Install the full Sloppy .pkg or the Sloppy Live archive. Open Live again to set up local models."
                alert.addButton(withTitle: "Open downloads")
                alert.addButton(withTitle: "Cancel")
                if alert.runModal() == .alertFirstButtonReturn,
                   let releases = URL(string: "https://github.com/TeamSloppy/Sloppy/releases/latest") {
                    workspace.open(releases)
                }
                return
            }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            configuration.arguments = ["--live"]
            do {
                _ = try await workspace.open([url], withApplicationAt: target, configuration: configuration)
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }
}

struct SidebarLiveButton: View {
    let agentID: String?
    let paletteID: String?
    @State private var hovered = false

    var body: some View {
        Button(action: SloppyLiveLauncher.open) {
            AgentBotAvatar(agentID: agentID ?? "sloppy-live", size: 26,
                           paletteID: agentID == nil ? "amber" : paletteID, isHovered: hovered)
                .frame(width: 30, height: 30)
                .background(.primary.opacity(hovered ? 0.1 : 0), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help("Open Sloppy Live (⌃⇧L)")
        .accessibilityLabel("Open Sloppy Live")
        .accessibilityIdentifier("sidebar.live")
    }
}
#endif
