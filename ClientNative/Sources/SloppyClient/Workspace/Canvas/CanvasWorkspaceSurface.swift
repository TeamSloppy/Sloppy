import SwiftUI
import SloppyClientCore
import SloppyClientUI

extension EnvironmentValues {
    @Entry var canvasWorkspaceToolbarEnabled = true
    @Entry var openCanvasInSidePanel: (@MainActor (CanvasWorkspaceSummary, SloppyInstanceEndpoint) -> Void)? = nil
}

@MainActor
struct CanvasWorkspaceSurface: View {
    let viewModel: CanvasWorkspaceViewModel
    var allowsProjectSelection = true

    var body: some View {
        Group {
            if viewModel.isShowingLibrary {
                CanvasWorkspaceLibraryView(
                    viewModel: viewModel,
                    allowsProjectSelection: allowsProjectSelection
                )
            } else {
                nativeEditor
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .mobileScreenBackground()
    }

    private var nativeEditor: some View {
        ZStack {
            CanvasWorkspaceEditorView(viewModel: viewModel)

            if viewModel.isLoadingDocument {
                LoadingSkeleton("Loading canvas…", style: .detail)
                    #if os(macOS)
                    .desktopPanel()
                    #else
                    .background(.regularMaterial)
                    #endif
                    .accessibilityLabel("Loading canvas")
            }

            if let error = viewModel.pageError {
                VStack(spacing: 12) {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.system(size: 28))
                        .foregroundStyle(Color.accentColor)
                    Text("Canvas unavailable")
                        .font(.headline)
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                    HStack {
                        Button("Back") {
                            returnToLibrary()
                        }
                        Button("Retry") {
                            Task {
                                #if os(macOS)
                                await viewModel.loadNativeEditor()
                                #else
                                await viewModel.retry()
                                #endif
                            }
                        }
                        .appPrimaryButton()
                    }
                }
                .frame(maxWidth: 360)
                .padding(24)
                #if os(macOS)
                .desktopPanel()
                #else
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .shadow(radius: 18)
                #endif
            }
        }
    }

    private func returnToLibrary() {
        viewModel.showLibrary()
        Task {
            await viewModel.refreshLibrary()
        }
    }
}
