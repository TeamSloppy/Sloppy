import SwiftUI
import SloppyClientUI

@MainActor
struct WorkspaceDockView<Content: View>: View {
    @Bindable var state: WorkspaceDockState
    let onOpen: @MainActor @Sendable (WorkspaceSidePanelItem) -> Void
    @ViewBuilder let content: (WorkspaceDockTab) -> Content
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(state.tabs) { tab in
                                HStack(spacing: 4) {
                                    Button { state.select(tab) } label: {
                                        HStack(spacing: 8) {
                                            Image(systemName: tab.systemImage)
                                                .foregroundStyle(theme.colors.textSecondary)
                                            Text(tab.title).lineLimit(1)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                        .font(.system(size: 13))
                                        .padding(.leading, 12)
                                        .frame(minWidth: 80, maxWidth: 180, minHeight: 36)
                                        .contentShape(Rectangle())
                                    }
                                    .accessibilityIdentifier("workspace.dock.tab.\(tab.kind.rawValue).\(tab.number)")
                                    .accessibilityAddTraits(state.selectedID == tab.id ? .isSelected : [])
                                    Button { state.close(tab.id) } label: {
                                        Image(systemName: "xmark").font(.system(size: 9, weight: .medium))
                                            .foregroundStyle(theme.colors.textMuted)
                                            .frame(width: 24, height: 36)
                                            .contentShape(Rectangle())
                                    }
                                    .help("Close \(tab.title)")
                                    .accessibilityLabel("Close \(tab.title)")
                                }
                                .foregroundStyle(state.selectedID == tab.id ? theme.colors.textPrimary : theme.colors.textSecondary)
                                .padding(.trailing, 4)
                                .background(state.selectedID == tab.id ? theme.colors.surfaceRaised : .clear,
                                            in: RoundedRectangle(cornerRadius: 10))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 10)
                                        .strokeBorder(state.selectedID == tab.id ? theme.colors.borderBold.opacity(0.65) : .clear, lineWidth: 1)
                                }
                                #if os(macOS)
                                .overlay {
                                    MiddleClickCloseArea(onMiddleClick: { state.close(tab.id) })
                                }
                                #endif
                                .id(tab.id)
                            }
                        }
                    }
                    .onChange(of: state.selectedID) { _, id in
                        if let id {
                            withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id, anchor: .trailing) }
                        }
                    }
                }
#if os(macOS)
                Button { onOpen(.browser) } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 15, weight: .light))
                        .foregroundStyle(theme.colors.textSecondary)
                        .frame(width: 30, height: 36)
                }
                .help("New browser tab")
                .accessibilityLabel("New browser tab")
                .accessibilityIdentifier("workspace.dock.add-tab")
#endif

                Menu {
                    ForEach(WorkspaceSidePanelItem.allCases) { kind in
                        Button { onOpen(kind) } label: { Label(kind.title, systemImage: kind.systemImage) }
                            .disabled(kind.requiresProject && state.context == nil)
                    }
                } label: {
                    Image(systemName: toolsMenuSymbol)
                        .font(.system(size: 15, weight: .light))
                        .foregroundStyle(theme.colors.textSecondary)
                        .frame(width: 30, height: 36)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(toolsMenuTitle)
                .accessibilityLabel(toolsMenuTitle)
                .accessibilityIdentifier(toolsMenuIdentifier)

            }
            .buttonStyle(.plain)
            .padding(8)
            .background(theme.colors.surfaceGlow)
            Divider()
            if let tab = state.selectedTab {
                content(tab)
                    .id(tab.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
#if os(macOS)
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .task {
                        if state.isPresented, state.selectedTab == nil { onOpen(.browser) }
                    }
#else
                WorkspaceSidePanelPickerView(onSelect: onOpen)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
#endif
            }
        }
        .background(theme.colors.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(theme.colors.border, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workspace.dock")
    }

    private var toolsMenuSymbol: String {
#if os(macOS)
        "ellipsis"
#else
        "plus"
#endif
    }

    private var toolsMenuTitle: String {
#if os(macOS)
        "Workspace tools"
#else
        "New panel tab"
#endif
    }

    private var toolsMenuIdentifier: String {
#if os(macOS)
        "workspace.dock.tools"
#else
        "workspace.dock.add-tab"
#endif
    }
}

#if os(macOS)
import AppKit

@MainActor
struct WorkspaceResizableSidePanel<Content: View, Panel: View>: View {
    @Bindable var state: WorkspaceDockState
    var reservedContentWidth: CGFloat = 0
    var minimumPanelWidth: CGFloat = 240
    var minimumContentWidth: CGFloat?
    @ViewBuilder let content: () -> Content
    @ViewBuilder let panel: () -> Panel
    @State private var dragStart: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let available = max(0, geometry.size.width - reservedContentWidth)
            let overlays = minimumContentWidth.map { available < $0 + minimumPanelWidth } ?? false
            let width = overlays
                ? min(available, max(minimumPanelWidth, state.preferredWidth))
                : WorkspaceDockState.visibleWidth(preferred: state.preferredWidth, available: available,
                    minimum: minimumPanelWidth, contentMinimum: minimumContentWidth)
            ZStack(alignment: .trailing) {
                content()
                    .frame(width: max(0, geometry.size.width - (state.isPresented && !overlays ? width : 0)))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .clipped()
                    .allowsHitTesting(!overlays || !state.isPresented)
                    .accessibilityHidden(overlays && state.isPresented)
                if state.isPresented {
                    if overlays {
                        Color.black.opacity(0.18)
                            .onTapGesture { state.hide() }
                            .accessibilityHidden(true)
                    }
                    panel().frame(width: width).frame(maxHeight: .infinity).clipped()
                        .overlay(alignment: .leading) {
                            if !overlays {
                                resizeHandle(width: width, available: available)
                            }
                        }
                        .transition(reduceMotion ? .identity : .move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: state.isPresented)
        }
    }

    private func resizeHandle(width: CGFloat, available: CGFloat) -> some View {
        WorkspacePanelResizeHandle { translation in
            let start = dragStart ?? width
            dragStart = start
            state.preferredWidth = WorkspaceDockState.visibleWidth(
                preferred: start - translation, available: available, minimum: minimumPanelWidth, contentMinimum: minimumContentWidth)
        } onEnd: {
            dragStart = nil
        }
        .frame(width: 12)
        .offset(x: -6)
        .accessibilityLabel("Resize side panel")
        .accessibilityIdentifier("workspace.dock.resize")
        .accessibilityValue("\(Int(width)) points")
        .accessibilityAdjustableAction { direction in
            state.preferredWidth = WorkspaceDockState.visibleWidth(
                preferred: width + (direction == .increment ? 40 : -40), available: available, minimum: minimumPanelWidth, contentMinimum: minimumContentWidth)
        }
    }
}

/// Captures the drag in AppKit so crossing into a WKWebView cannot steal it.
struct WorkspacePanelResizeHandle: NSViewRepresentable {
    let onDrag: @MainActor (CGFloat) -> Void
    let onEnd: @MainActor () -> Void

    func makeNSView(context: Context) -> WorkspacePanelResizeView {
        let view = WorkspacePanelResizeView()
        view.onDrag = onDrag
        view.onEnd = onEnd
        return view
    }

    func updateNSView(_ view: WorkspacePanelResizeView, context: Context) {
        view.onDrag = onDrag
        view.onEnd = onEnd
    }
}

final class WorkspacePanelResizeView: NSView {
    var onDrag: (@MainActor (CGFloat) -> Void)?
    var onEnd: (@MainActor () -> Void)?
    private var startX: CGFloat?

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.midX, y: 0, width: 1, height: bounds.height).fill()
    }
    override func mouseDown(with event: NSEvent) {
        startX = event.locationInWindow.x
        onDrag?(0)
    }
    override func mouseDragged(with event: NSEvent) {
        guard let startX else { return }
        onDrag?(event.locationInWindow.x - startX)
    }
    override func mouseUp(with event: NSEvent) {
        if let startX { onDrag?(event.locationInWindow.x - startX) }
        startX = nil
        onEnd?()
    }
}

#Preview {
    WorkspaceResizableSidePanel(state: .init()) {
        Color.red
    } panel: {
        Color.blue
    }

}
#endif
