import Foundation
import AppKit
import SwiftUI
import Testing
import SloppyClientCore
@testable import SloppyDesktopCompanion

@MainActor
struct LivePanelLayoutTests {
    private let phrase = "Слушай, давай откроешь чат Create Action Items, глянешь быстренько на задачи и сколько нужно отправить сегодня до конца дня."

    private func host<V: View>(_ view: V) -> NSHostingView<V> {
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        return host
    }

    private func scrollView(in node: NSView) -> NSScrollView? {
        if let scroll = node as? NSScrollView { return scroll }
        for child in node.subviews {
            if let result = scrollView(in: child) { return result }
        }
        return nil
    }

    private func snapshot(_ view: NSView, name: String) throws {
        // An offscreen panel has no display pass of its own. Realize the
        // backing views before simulating input even when not saving a PNG.
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let directory = ProcessInfo.processInfo.environment["SLOPPY_LAYOUT_PREVIEW"] else { return }
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
    }

    private func scrollToBottom(_ scroll: NSScrollView) throws {
        let document = try #require(scroll.documentView)
        let bottom = document.frame.height - scroll.contentSize.height
        try #require(bottom > 0)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: bottom))
        scroll.reflectScrolledClipView(scroll.contentView)
        #expect(scroll.contentView.bounds.origin.y > 0)
    }

    @Test func transcriptWrapsAndOnlyLongTextScrolls() async throws {
        let short = host(LiveTranscriptView(text: "Short request").fixedSize())
        let medium = host(LiveTranscriptView(text: phrase).fixedSize())
        let long = host(LiveTranscriptView(text: String(repeating: phrase + " ", count: 16)).fixedSize())
        #expect(short.frame.width <= 412 && short.frame.height < 50)
        #expect(medium.frame.height > short.frame.height + 24)
        #expect(medium.frame.height < long.frame.height)
        #expect(long.frame.height <= 161)
        try snapshot(medium, name: "transcript")
        let panel = NSPanel(contentRect: long.frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = long
        defer { panel.close() }
        try await Task.sleep(for: .milliseconds(120))
        long.layoutSubtreeIfNeeded()
        let scroll = try #require(scrollView(in: long))
        try snapshot(long, name: "long")
        try scrollToBottom(scroll)
    }

    @Test func searchAndDuplicateTitlesPreserveWindowIdentity() {
        let windows = LiveWindow.labeled([
            .init(id: 1, pid: 7, name: "Sloppy", title: ""),
            .init(id: 2, pid: 7, name: "Sloppy", title: "Sloppy"),
            .init(id: 3, pid: 7, name: "Sloppy", title: "  Рабочий чат  "),
            .init(id: 4, pid: 8, name: "Editor", title: "Create Action Items")
        ])
        #expect(windows[0].displayTitle != windows[1].displayTitle)
        #expect(windows[2].sharingLabel == "Sloppy · Рабочий чат")
        #expect(windows.filter { $0.matches("  ЧАТ ") }.map(\.id) == [3])
        #expect(windows.filter { $0.matches("sloppy") }.map(\.id) == [1, 2, 3])
        #expect(windows.filter { $0.matches("action") }.first?.pid == 8)
        #expect(windows.filter { $0.matches("  ") } == windows)
    }

    @Test func loadingAndScrollableWindowListUseSameSize() async throws {
        try await checkWindowList(useWheel: false)
    }

    // Synthetic NSEvents require an interactive WindowServer. Keep actual
    // wheel delivery as a separate desktop check, like the audio fixtures.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SLOPPY_TEST_WINDOW_WHEEL"] == "1"))
    func wheelScrollsWindowList() async throws {
        try await checkWindowList(useWheel: true)
    }

    private func checkWindowList(useWheel: Bool) async throws {
        let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "team.sloppy.client").first?.processIdentifier ?? -1
        let windows = (0..<22).map { index in
            LiveWindow(id: UInt32(100 + index), pid: pid,
                       name: "Sloppy", title: index == 0 ? "Create Action Items" : "Project \(index)")
        }
        let content = LiveWindowChooser(load: { windows }, select: { _ in })
            .environment(\.colorScheme, .dark).background(Color(white: 0.12))
        let view = host(content)
        let before = view.fittingSize
        let panel = NSPanel(contentRect: view.frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = view
        defer { panel.close() }
        for _ in 0..<80 {
            try await Task.sleep(for: .milliseconds(20))
            view.layoutSubtreeIfNeeded()
            if let scroll = scrollView(in: view), (scroll.documentView?.frame.height ?? 0) > 400 { break }
        }
        #expect(abs(view.fittingSize.height - before.height) < 2)
        let scroll = try #require(scrollView(in: view))
        let document = try #require(scroll.documentView)
        #expect(scroll.contentSize.height >= 240)
        #expect(document.frame.height > scroll.contentSize.height * 3)
        let viewport = scroll.convert(scroll.bounds, to: view)
        try snapshot(view, name: useWheel ? "windows-wheel" : "windows")
        if useWheel {
            // Deliver to the fixture only, never to another window.
            let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                                             wheelCount: 1, wheel1: -150, wheel2: 0, wheel3: 0))
            scroll.scrollWheel(with: try #require(NSEvent(cgEvent: event)))
            for _ in 0..<20 {
                if scroll.documentVisibleRect.minY > 0 { break }
                try await Task.sleep(for: .milliseconds(20))
            }
        } else {
            // Exercise the real document view without relying on pointer
            // location, hardware scroll direction, or an active desktop.
            let middle = CGRect(x: 0, y: document.bounds.midY, width: 1, height: 20)
            #expect(!scroll.documentVisibleRect.intersects(middle))
            document.scrollToVisible(middle)
            view.layoutSubtreeIfNeeded()
            #expect(scroll.documentVisibleRect.contains(middle))
        }
        #expect(scroll.documentVisibleRect.minY > 0)
        #expect(scroll.convert(scroll.bounds, to: view) == viewport)
        try scrollToBottom(scroll)
        view.layoutSubtreeIfNeeded()
        #expect(scroll.contentView.bounds.origin.y > 0)
        #expect(scroll.contentView.bounds.maxY >= document.frame.height - 2)
        try snapshot(view, name: useWheel ? "windows-wheel-end" : "windows-end")
    }

    @Test func workingPanelResizesForTheFullSpokenRequest() async throws {
        let suite = "LivePanel.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = DesktopCompanionModel(defaults: defaults)
        model.agents = [.init(id: "yadev", displayName: "Yadev")]
        model.selectedAgentID = "yadev"
        model.isConnected = true
        model.isWorking = true
        model.status = "Responding…"
        var sizes: [CGSize] = []
        let view = host(DesktopLiveView(model: model, close: {}, resize: { sizes.append($0) }))
        let panel = NSPanel(contentRect: view.frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = view
        defer { model.liveVoice.mute(); panel.close() }
        let before = view.fittingSize
        let (stream, frames) = LiveMicrophone.Stream.makeStream()
        model.liveVoice.start(.init(
            open: { .init(rate: 1000, stream: stream) }, close: { frames.finish() },
            transcribe: { _, _ in phrase }, submit: { _ in }
        ))
        for _ in 0..<5 { frames.yield([Float](repeating: 0.2, count: 100)) }
        for _ in 0..<16 { frames.yield([Float](repeating: 0, count: 100)) }
        for _ in 0..<80 {
            try await Task.sleep(for: .milliseconds(20))
            view.layoutSubtreeIfNeeded()
            if (sizes.last?.height ?? 0) > before.height { break }
        }
        let after = try #require(sizes.last)
        #expect(after.height > before.height + 55)
        #expect(after.width == 428)
        panel.setContentSize(after)
        view.layoutSubtreeIfNeeded()
        try snapshot(view, name: "working")
    }
}
