import AppKit

/// The Dock icon owns no microphone, credentials or independent agent session.
/// Companion remains the only process responsible for desktop control.
@MainActor
final class LiveDockDelegate: NSObject, NSApplicationDelegate {
    private var opening = false
    private var companion: NSRunningApplication?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Open Live", action: #selector(openLive), keyEquivalent: "o").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Sloppy Live", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let item = NSMenuItem()
        item.submenu = appMenu
        menu.addItem(item)
        NSApp.mainMenu = menu
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(applicationExited(_:)),
                                                          name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        if !ProcessInfo.processInfo.arguments.contains("--standby") { openLive() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openLive()
        return false
    }

    @objc private func applicationExited(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.processIdentifier == companion?.processIdentifier else { return }
        NSApp.terminate(nil)
    }

    @objc private func openLive() {
        guard !opening else { return }
        let workspace = NSWorkspace.shared
        let identifier = "team.sloppy.desktop-companion"
        let sibling = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("Sloppy Desktop Companion.app")
        let locations = [sibling, workspace.urlForApplication(withBundleIdentifier: identifier)].compactMap { $0 }
        guard let app = locations.first(where: { url in
            guard let bundle = Bundle(url: url), bundle.bundleIdentifier == identifier,
                  let types = bundle.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] else { return false }
            return types.contains { ($0["CFBundleURLSchemes"] as? [String])?.contains("sloppy-live") == true }
        }), let live = URL(string: "sloppy-live://open") else {
            showFailure("Move Sloppy Desktop Companion from the same package into Applications, then reopen Sloppy Live.")
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.arguments = ["--live", "--live-dock"]
        opening = true
        workspace.open([live], withApplicationAt: app, configuration: configuration) { [weak self] running, error in
            Task { @MainActor in
                guard let self else { return }
                self.opening = false
                if let error { self.showFailure(error.localizedDescription); return }
                self.companion = running
            }
        }
    }

    private func showFailure(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Could not open Sloppy Live"
        alert.informativeText = message
        alert.runModal()
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
let delegate = LiveDockDelegate()
app.delegate = delegate
app.run()
