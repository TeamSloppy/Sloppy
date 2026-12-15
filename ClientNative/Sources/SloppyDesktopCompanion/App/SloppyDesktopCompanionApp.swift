import SwiftUI
import AppKit
import SloppyClientCore
@preconcurrency import ApplicationServices

@MainActor
final class DesktopCompanionDelegate: NSObject, NSApplicationDelegate {
    let model = DesktopCompanionModel()
    private(set) lazy var updater = CompanionUpdateController(isBusy: { [weak self] in self?.model.isBusyForUpdates == true })
    private(set) var panels: DesktopPointerPanels?
    private var settingsWindow: NSWindow?
    private var pendingLive = false
    private var pendingListen = false
    private var dockPID: pid_t?

    func application(_ application: NSApplication, open urls: [URL]) {
        guard urls.contains(where: { $0.absoluteString == "sloppy-live://open" }) else { return }
        // A web page can open a URL. Only a local Sloppy launch or an
        // explicit control in Companion may also enable the microphone.
        let sender = NSAppleEventManager.shared().currentAppleEvent?
            .attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value
        let source = sender.flatMap { NSRunningApplication(processIdentifier: $0) }
        let fromDock = source?.bundleIdentifier == "team.sloppy.live"
        if fromDock { dockPID = sender }
        let fromClient = fromDock || source?.bundleIdentifier == "team.sloppy.client"
        if let panels { panels.showLive(listen: fromClient) }
        else { pendingLive = true; pendingListen = fromClient }
    }
    #if DEBUG
    private var pointerPreview: MagicPointerPreview?
    #endif

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        if ProcessInfo.processInfo.arguments.contains("--live-dock") {
            dockPID = NSRunningApplication.runningApplications(withBundleIdentifier: "team.sloppy.live").first?.processIdentifier
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(dockDidExit(_:)),
                                                          name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        let panels = DesktopPointerPanels(model: model)
        panels.openSettings = { [weak self] in self?.showSettings() }
        model.onLiveSettingsRequested = { [weak self] in self?.showSettings() }
        self.panels = panels
        panels.start()
        if ProcessInfo.processInfo.arguments.contains("--preview") {
            model.draft = ""
            model.status = "Interface preview"
            panels.showBubble(expanded: true)
            #if DEBUG
            let arguments = ProcessInfo.processInfo.arguments
            if let index = arguments.firstIndex(of: "--settings-snapshot-path"), index + 1 < arguments.count {
                let url = URL(fileURLWithPath: arguments[index + 1])
                panels.hideBubble()
                showSettings()
                Task {
                    try? await Task.sleep(for: .seconds(1))
                    do { try saveSettingsPreview(to: url) }
                    catch { model.error = error.localizedDescription }
                }
            }
            if arguments.contains("--preview-pointer") {
                panels.hideBubble()
                do {
                    let preview = try MagicPointerPreview()
                    pointerPreview = preview
                    preview.show()
                    if let index = arguments.firstIndex(of: "--pointer-snapshot-path"), index + 1 < arguments.count {
                        let url = URL(fileURLWithPath: arguments[index + 1])
                        Task {
                            try? await Task.sleep(for: .seconds(1))
                            let overlayReport = await panels.verifyMagicPointer()
                            try? await Task.sleep(for: .milliseconds(100))
                            do { try preview.save(to: url, overlayReport: overlayReport) }
                            catch { model.error = error.localizedDescription }
                        }
                    }
                } catch { model.error = error.localizedDescription }
            }
            if arguments.contains("--preview-connected") { model.isConnected = true }
            if arguments.contains("--preview-submit-clear") {
                model.draft = "Hello"
                panels.showBubble(expanded: true)
                Task {
                    try? await Task.sleep(for: .milliseconds(500))
                    model.onWillSubmit?()
                    model.didSubmitPrompt("Hello")
                    model.status = "Thinking…"
                    try? await Task.sleep(for: .milliseconds(200))
                    panels.showBubble(expanded: true)
                }
            }
            if arguments.contains("--preview-working") {
                model.didSubmitPrompt("Hello")
                model.status = "Thinking…"
            }
            if arguments.contains("--preview-response") {
                if arguments.contains("--live") { panels.showLive() }
                model.messages = [.init(role: .assistant, segments: [.init(kind: .text, text: "Done. You can continue in the main app.")])]
                if !model.liveVisible { panels.showBubble(expanded: false) }
            }
            if arguments.contains("--preview-hands-free") {
                panels.showLive(listen: false)
                previewHandsFree()
            }
            if arguments.contains("--preview-wheel") { panels.showWheelPreview() }
            if let index = arguments.firstIndex(of: "--interaction-report-path"), index + 1 < arguments.count {
                let url = URL(fileURLWithPath: arguments[index + 1])
                Task {
                    try? await Task.sleep(for: .seconds(1))
                    let report = panels.verifyInteractions()
                    if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                        try? data.write(to: url, options: .atomic)
                    }
                }
            }
            if let index = arguments.firstIndex(of: "--snapshot-path"), index + 1 < arguments.count {
                let url = URL(fileURLWithPath: arguments[index + 1])
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    do { try panels.savePreview(to: url) }
                    catch { model.error = error.localizedDescription }
                }
            }
            #endif
        } else {
            updater.start()
            Task {
                await model.connect()
                #if DEBUG
                let arguments = ProcessInfo.processInfo.arguments
                if let index = arguments.firstIndex(of: "--connection-report-path"), index + 1 < arguments.count {
                    try? model.saveConnectionReport(to: URL(fileURLWithPath: arguments[index + 1]))
                }
                #endif
            }
            if !AXIsProcessTrusted() { showSettings() }
        }
        if ProcessInfo.processInfo.arguments.contains("--show-settings") { showSettings() }
        if pendingLive || ProcessInfo.processInfo.arguments.contains("--live") {
            pendingLive = false
            panels.showLive(listen: pendingListen || ProcessInfo.processInfo.arguments.contains("--live"))
            pendingListen = false
        }
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "--update-report-path"), index + 1 < arguments.count {
            updater.start()
            try? updater.saveReport(to: URL(fileURLWithPath: arguments[index + 1]))
        }
        #endif
    }

    #if DEBUG
    /// Synthetic speech through the real detector, without device or network access.
    private func previewHandsFree() {
        let (stream, frames) = LiveMicrophone.Stream.makeStream()
        model.isConnected = true
        model.liveVoice.start(.init(
            open: { .init(rate: 1000, stream: stream) },
            close: { frames.finish() },
            transcribe: { _, _ in "Show me the next step" },
            submit: { [weak self] _ in
                self?.model.messages.append(.init(role: .assistant, segments: [
                    .init(kind: .text, text: "Choose the window button to share a single window with Live.")
                ]))
            }
        ))
        for i in 0..<42 {
            frames.yield([Float](repeating: i < 10 ? 0.2 : 0, count: 50))
        }
    }

    private func saveSettingsPreview(to url: URL) throws {
        guard let view = settingsWindow?.contentView,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw DesktopCaptureError.encodeFailed }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { throw DesktopCaptureError.encodeFailed }
        try data.write(to: url, options: .atomic)
    }
    #endif

    func showSettings() {
        if let settingsWindow {
            settingsWindow.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 460, height: 720),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Sloppy Desktop Companion"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: DesktopCompanionSettingsView(
            model: model,
            requestAccessibility: {
                _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
            },
            applyShortcut: { [weak self] in self?.panels?.restartShortcut() }
        ))
        window.center()
        settingsWindow = window
        model.capture.excludedWindowIDs.insert(CGWindowID(window.windowNumber))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    @objc private func dockDidExit(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.processIdentifier == dockPID else { return }
        dockPID = nil
        panels?.closeLive()
    }

    func applicationDidHide(_ notification: Notification) {
        panels?.closeLive()
    }

    func applicationWillTerminate(_ notification: Notification) {
        #if DEBUG
        pointerPreview?.stop()
        #endif
        panels?.shutdown()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main
struct SloppyDesktopCompanionApp: App {
    @NSApplicationDelegateAdaptor(DesktopCompanionDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra("Sloppy Pointer", systemImage: "sparkles") {
            Button("Open Sloppy Live (⌃⇧L)", systemImage: "cursorarrow.rays") { delegate.panels?.showLive() }
            if delegate.model.liveVisible {
                Button("Close Live") { delegate.panels?.closeLive() }
            }
            Divider()
            Button(delegate.model.magicPointer?.isActive == true ? "End voice mode" : "Magic Pointer (Left Option ×2)") {
                delegate.panels?.toggleMagicPointer()
            }.disabled(!delegate.model.magicPointerEnabled)
            Button("Finish turn") { delegate.model.magicPointer?.finishUtterance() }
                .disabled(delegate.model.magicPointer?.state != .listening)
            Divider()
            Button("Action Ring (⌥ Space)", systemImage: "circle.grid.2x2") { delegate.panels?.openActionRing() }
            Button("Show Chat") { delegate.panels?.showBubble(expanded: true) }
            Button("Hide") { delegate.panels?.closeLive(); delegate.panels?.hideBubble() }
            Button("Stop Agent") { Task { await delegate.model.stop() } }
                .disabled(!delegate.model.canStop || delegate.model.isStopping)
            Divider()
            Button("Settings…") { delegate.showSettings() }
            Button("Check for Updates…") { delegate.updater.checkForUpdates() }
                .disabled(delegate.model.isBusyForUpdates)
            Button("Quit Companion") { NSApp.terminate(nil) }
        }
    }
}
