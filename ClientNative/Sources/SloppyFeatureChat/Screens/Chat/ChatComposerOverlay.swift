import Foundation
import SwiftUI
import SloppyClientCore
import SloppyClientUI
import UniformTypeIdentifiers
#if canImport(PhotosUI) && !os(macOS)
import PhotosUI
#endif
#if os(iOS)
import UIKit
#endif

@MainActor
public struct ChatComposerOverlay: View {
    public let viewModel: ChatScreenViewModel
    public let contentWidth: CGFloat
    public let composerHorizontalInset: CGFloat?
    public let composerBottomInset: CGFloat
    public let tabs: [WorkspaceTab]
    public let tabActions: ChatComposerTabActions?

    @Environment(\.userInterfaceIdiom) private var idiom
    @Environment(\.theme) private var theme

    public init(
        viewModel: ChatScreenViewModel,
        contentWidth: CGFloat,
        composerHorizontalInset: CGFloat? = nil,
        composerBottomInset: CGFloat,
        tabs: [WorkspaceTab],
        tabActions: ChatComposerTabActions?
    ) {
        self.viewModel = viewModel
        self.contentWidth = contentWidth
        self.composerHorizontalInset = composerHorizontalInset
        self.composerBottomInset = composerBottomInset
        self.tabs = tabs
        self.tabActions = tabActions
    }

    public var body: some View {
        HStack {
            Spacer(minLength: 0)
            composerBar
#if os(visionOS)
                .padding3D(.front)
#endif
            Spacer(minLength: 0)
        }
        .padding(.horizontal, composerHorizontalInset ?? (idiom == .phone ? theme.spacing.m : 0))
        .padding(.bottom, composerBottomInset)
        #if os(macOS)
        .background(alignment: .bottom) {
            ComposerBackdrop(
                height: (viewModel.composerPanelHeight ?? ChatComposerView.panelHeight)
                    + composerBottomInset + 40
            )
        }
        #endif
        .dropDestination(for: String.self) { items, _ in
            guard let encoded = items.first,
                  let payload = WorkspacePanelDragPayload.decode(from: encoded) else {
                return false
            }
            viewModel.attachProjectFileReference(
                projectId: payload.projectId,
                path: payload.path,
                type: payload.type
            )
            return true
        }
        .modifier(ChatAttachmentDropZone(viewModel: viewModel))
        .task(id: viewModel.composerCatalogScope) {
            await viewModel.preloadComposerCatalog()
        }
    }

    @ViewBuilder
    private var composerBar: some View {
#if os(macOS)
        VStack(spacing: theme.spacing.s) {
            if !viewModel.isWorkerSession, viewModel.composerSuggestionState != .hidden || !viewModel.composerSuggestions.isEmpty {
                ComposerSuggestionsView(
                    suggestions: viewModel.composerSuggestions,
                    selectedSuggestionID: viewModel.composerSuggestionSelection.selectedID,
                    select: viewModel.applyComposerSuggestion,
                    loadState: viewModel.composerSuggestionState,
                    retry: viewModel.retryComposerSuggestions
                )
                .frame(maxWidth: maximumComposerWidth)
                .disabled(viewModel.activeInputRequest != nil)
            }
            composerControls
        }
#else
        composerControls
#endif
    }

    private var composerControls: some View {
        VStack(spacing: theme.spacing.s) {
            if let error = viewModel.sendErrorMessage {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: maximumComposerWidth, alignment: .leading)
                    .accessibilityIdentifier("chat.sendError")
            }

            if let approval = viewModel.pendingToolApproval {
                ChatToolApprovalCard(
                    approval: approval,
                    isResolving: viewModel.isResolvingToolApproval,
                    errorMessage: viewModel.toolApprovalErrorMessage,
                    decide: viewModel.resolvePendingToolApproval
                )
                .frame(maxWidth: maximumComposerWidth)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            if !viewModel.isWorkerSession, !viewModel.queuedMessages.isEmpty {
                ChatQueuedMessagesCard(
                    messages: viewModel.queuedMessages,
                    steerableMessageID: viewModel.nextSteerableQueuedMessageID,
                    steer: viewModel.steerQueuedMessage,
                    cancel: viewModel.cancelQueuedMessage
                )
                .frame(maxWidth: maximumComposerWidth)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

#if !os(macOS)
            if !viewModel.parallelAgents.agents.isEmpty {
                ChatWorkerActivityCard(viewModel: viewModel)
                    .frame(maxWidth: maximumComposerWidth)
            }
#endif

            if viewModel.isWorkerSession {
                Text("Worker session · Read only")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ChatComposerView(
                    draft: viewModel.composerDraft,
                    tabs: tabs,
                    viewModel: viewModel,
                    tabActions: tabActions
                )
                .id(ObjectIdentifier(viewModel))
                .frame(maxWidth: maximumComposerWidth)
            }

        }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
            viewModel.updateComposerPanelHeight(height)
        }
        .animation(
            .easeInOut(duration: 0.18),
            value: viewModel.workingTreeSourceControl?.diff
        )
        .animation(.easeInOut(duration: 0.18), value: viewModel.pendingToolApproval?.id)
        .animation(.easeInOut(duration: 0.18), value: viewModel.queuedMessages.map(\.id))
    }

    private var maximumComposerWidth: CGFloat {
#if os(macOS)
        min(contentWidth, ChatComposerView.desktopPanelWidth)
#else
        contentWidth
#endif
    }
}
