import SloppyClientCore
import SloppyClientUI
import SloppyFeatureChat
import SwiftUI

@MainActor
struct CanvasWorkspaceInspector: View {
    let viewModel: CanvasWorkspaceViewModel
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            #if os(macOS)
            CanvasPanelHeader(title: "Agent", icon: "sparkles", closeLabel: "Close Agent") {
                viewModel.visiblePanel = nil
            }
            #else
            HStack {
                Label("Agent", systemImage: "sparkles")
                    .font(.headline)
                Spacer()
                Button {
                    viewModel.isInspectorPresented = false
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Close Agent")
            }
            .padding(14)
            #endif

            Divider()

            if let chat = viewModel.chat {
                GeometryReader { geometry in
                    ZStack(alignment: .bottom) {
                        ChatScreen(viewModel: chat, showsContextToolbar: false, showsNavigationToolbar: false)
                        ChatComposerOverlay(
                            viewModel: chat,
                            contentWidth: max(0, geometry.size.width - 24),
                            composerHorizontalInset: 0,
                            composerBottomInset: theme.spacing.s,
                            tabs: [],
                            tabActions: nil
                        )
                    }
                }
                .id(ObjectIdentifier(chat))
                .environment(\.chatUsesCompactLayout, true)
            }
        }
        #if !os(macOS)
        .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("canvas-workspace-inspector")
    }
}

@MainActor
struct CanvasWorkspaceLayersPanel: View {
    let viewModel: CanvasWorkspaceViewModel

    var body: some View {
        VStack(spacing: 0) {
            #if os(macOS)
            CanvasPanelHeader(title: "Layers", icon: "square.3.layers.3d", closeLabel: "Close Layers") {
                viewModel.visiblePanel = nil
            }
            #else
            HStack {
                Label("Layers", systemImage: "square.3.layers.3d")
                    .font(.headline)
                Spacer()
                Button {
                    viewModel.isLayersPanelPresented = false
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Close Layers")
            }
            .padding(14)
            #endif

            Divider()

            layers
        }
        #if !os(macOS)
        .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.secondary.opacity(0.18), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.18), radius: 18, y: 6)
        #endif
        .accessibilityIdentifier("canvas-workspace-layers-panel")
    }

    private var orderedLayers: [CanvasWorkspaceElement] {
        (viewModel.document?.elements ?? []).filter { $0.id != "native-pencil-drawing" }.sorted { $0.zIndex > $1.zIndex }
    }

    private var layers: some View {
        List(selection: Binding(
            get: { viewModel.selectedElementID },
            set: { viewModel.selectedElementID = $0 }
        )) {
            ForEach(orderedLayers) { element in
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(element.title).lineLimit(1)
                        Text(element.kind.rawValue.capitalized)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: icon(for: element.kind))
                        .foregroundStyle(.secondary)
                }
                .tag(element.id)
            }
        }
        .listStyle(.sidebar)
        #if os(macOS)
        .scrollContentBackground(.hidden)
        .overlay(alignment: .topLeading) {
            if orderedLayers.isEmpty {
                Text("Items you add will appear here.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(14)
            }
        }
        #else
        .overlay {
            if orderedLayers.isEmpty {
                ContentUnavailableView("No Layers", systemImage: "square.3.layers.3d", description: Text("Add something to the canvas."))
            }
        }
        #endif
    }

    private func icon(for kind: CanvasWorkspaceElementKind) -> String {
        switch kind {
        case .sticky: "note.text"
        case .text: "textformat"
        case .shape: "square.on.circle"
        case .image: "photo"
        case .table: "tablecells"
        case .frame: "rectangle.dashed"
        case .widget: "safari"
        }
    }
}

#if os(macOS)
private struct CanvasPanelHeader: View {
    let title: LocalizedStringKey
    let icon: String
    let closeLabel: LocalizedStringKey
    let onClose: () -> Void

    var body: some View {
        HStack {
            Label(title, systemImage: icon)
                .font(.callout.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .accessibilityLabel(Text(closeLabel))
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
    }
}
#endif
