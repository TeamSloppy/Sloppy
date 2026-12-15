#if os(macOS)
import AppKit
import SloppyComputerControl

/// Standalone native example that never reads or controls another application.
@MainActor
final class LiveDemo: NSObject, NSApplicationDelegate, NSWindowDelegate, VisualFormSurface {
    private let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 538, height: 508),
                                  styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
    private let status = NSTextField(labelWithString: "")
    private let replay = NSButton(title: "Повторить", target: nil, action: nil)
    private var run: Task<Void, Never>?
    private var started = false
    private var controls: [String: NSTextField] = [:]
    let fields = SampleForm().fields

    static func launch() {
        let app = NSApplication.shared
        let demo = LiveDemo()
        if app.activationPolicy() != .regular { app.setActivationPolicy(.regular) }
        app.delegate = demo
        withExtendedLifetime(demo) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        window.title = "Sloppy Live"
        window.isReleasedWhenClosed = false
        let title = NSTextField(labelWithString: "Новый проект")
        title.font = .systemFont(ofSize: 24, weight: .semibold)
        title.frame = CGRect(x: 30, y: 446, width: 450, height: 34)
        window.contentView?.addSubview(title)
        let subtitle = NSTextField(labelWithString: "Тестовая форма · Данные остаются на этом Mac")
        subtitle.textColor = .secondaryLabelColor
        subtitle.frame = CGRect(x: 31, y: 418, width: 465, height: 22)
        window.contentView?.addSubview(subtitle)

        let labels = ["Проект", "Владелец", "Город", "Команда", "Платформа", "Язык", "Ветка", "Версия"]
        for (index, name) in fields.enumerated() {
            let x = 32 + index % 2 * 248
            let y = 332 - index / 2 * 82
            let label = NSTextField(labelWithString: labels[index])
            label.frame = CGRect(x: x, y: y + 35, width: 222, height: 20)
            label.textColor = .secondaryLabelColor
            window.contentView?.addSubview(label)
            let field = NSTextField(frame: CGRect(x: x, y: y, width: 224, height: 29))
            field.font = .systemFont(ofSize: 15)
            field.isEditable = false
            field.setAccessibilityLabel(labels[index])
            field.setAccessibilityIdentifier(name)
            controls[name] = field
            window.contentView?.addSubview(field)
        }
        status.frame = CGRect(x: 31, y: 25, width: 306, height: 23)
        status.font = .systemFont(ofSize: 14, weight: .medium)
        window.contentView?.addSubview(status)
        replay.frame = CGRect(x: 369, y: 21, width: 140, height: 32)
        replay.target = self
        replay.action = #selector(toggle)
        replay.keyEquivalent = "\r"
        window.contentView?.addSubview(replay)
        window.center()
        window.delegate = self
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        startWhenReady()
    }

    func windowDidBecomeKey(_ notification: Notification) { startWhenReady() }
    func applicationDidBecomeActive(_ notification: Notification) { startWhenReady() }

    private func startWhenReady() {
        guard !started, NSApp.isActive, window.isKeyWindow else { return }
        started = true
        toggle()
    }

    func applicationDidResignActive(_ notification: Notification) { run?.cancel() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    @objc private func toggle() {
        if let run {
            run.cancel()
            return
        }
        controls.values.forEach { $0.stringValue = "" }
        status.stringValue = "Заполняю форму…"
        replay.title = "Остановить"
        run = Task { @MainActor in
            defer {
                replay.title = "Повторить"
                run = nil
            }
            do {
                try await Task.sleep(for: .milliseconds(400))
                let values = ["Atlas", "Alex", "Tokyo", "Blue", "macOS", "Swift", "main", "1.0"]
                let plan = FormPlan(edits: zip(fields, values).map { Edit(field: $0, text: $1) })
                var session = FormSession(surface: self)
                let observed = try session.observe()
                try await session.applyVisual(plan, observed: observed, demo: true) { count in
                    status.stringValue = "Заполнено \(count) из \(fields.count)"
                }
                status.stringValue = "Готово · Проверены все поля"
            } catch is CancellationError {
                status.stringValue = "Остановлено"
            } catch {
                status.stringValue = error.localizedDescription
            }
        }
    }

    private func control(_ field: String) throws -> NSTextField {
        guard let control = controls[field], window.isKeyWindow else { throw CancellationError() }
        return control
    }

    func target(_ field: String) throws -> CGPoint {
        let control = try control(field)
        let frame = window.convertToScreen(control.convert(control.bounds, to: nil))
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    func read(_ field: String) throws -> String { try control(field).stringValue }
    func write(_ edit: Edit) throws { try control(edit.field).stringValue = edit.text }
}
#endif
