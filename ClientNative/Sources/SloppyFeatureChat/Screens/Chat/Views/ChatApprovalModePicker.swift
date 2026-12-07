import SwiftUI
import SloppyClientCore
import SloppyClientUI

struct ChatApprovalModePicker: View {
    let viewModel: ChatScreenViewModel
    @Environment(\.theme) private var theme

    var body: some View {
        #if os(iOS)
        if viewModel.isLoadingApprovalMode || (viewModel.selectedAgent == nil && viewModel.isLoadingInitialData) {
            ComposerPickerSkeleton(width: 84, label: "Loading approval mode")
        } else {
            picker
        }
        #else
        VStack(alignment: .leading, spacing: 4) {
            picker
            if let error = viewModel.approvalModeErrorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(theme.colors.statusBlocked)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("chat.composer.approval-mode-error")
                Button("Retry") { viewModel.reloadApprovalMode() }
                    .font(.caption)
            }
        }
        #endif
    }

    private var picker: some View {
        Menu {
            if viewModel.approvalModeErrorMessage != nil {
                Button("Retry loading approval mode", systemImage: "arrow.clockwise") {
                    viewModel.reloadApprovalMode()
                }
            }
            ForEach(ChatApprovalMode.allCases, id: \.self) { mode in
                Button {
                    viewModel.selectApprovalMode(mode)
                } label: {
                    Label(mode.title, systemImage: viewModel.selectedApprovalMode == mode ? "checkmark" : "shield")
                    Text(mode.detail)
                }
            }
        } label: {
            Label(labelTitle, systemImage: viewModel.approvalModeErrorMessage == nil
                  ? viewModel.selectedApprovalMode.symbol : "exclamationmark.triangle")
                .font(.caption)
                .lineLimit(1)
                .foregroundStyle(modeColor)
        }
        .menuStyle(.borderlessButton)
        .tint(modeColor)
        .disabled(viewModel.isSavingApprovalMode || viewModel.isLoadingApprovalMode || viewModel.isSending || viewModel.selectedAgent == nil)
        .help(viewModel.approvalModeErrorMessage ?? viewModel.selectedApprovalMode.detail)
        .accessibilityLabel("Action approval mode")
        .accessibilityValue(viewModel.approvalModeErrorMessage == nil ? viewModel.selectedApprovalMode.title : "Unavailable")
        .accessibilityIdentifier("chat.composer.approval-mode")
    }

    private var modeColor: Color {
        viewModel.selectedApprovalMode == .fullAccess ? .orange : theme.colors.textMuted
    }

    private var labelTitle: String {
        var title = viewModel.selectedApprovalMode.title
        if viewModel.selectedApprovalMode == .approveForMe { title += " · JEV" }
        if viewModel.isSavingApprovalMode || viewModel.isLoadingApprovalMode { title += "…" }
        return title
    }
}
