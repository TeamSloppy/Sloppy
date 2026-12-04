import Foundation
import Observation
import SwiftUI
import SloppyClientUI

@MainActor
@Observable
final class BrowserNavigationErrorPresentation {
    static let autoDismissDelay: Duration = .seconds(8)

    struct Failure: Identifiable {
        let id = UUID()
        let diagnostic: BrowserNavigationDiagnostic
    }

    private(set) var failure: Failure?
    private(set) var isVisible = false
    private(set) var showsDetails = false
    @ObservationIgnored private let sleep: @MainActor (Duration) async throws -> Void
    @ObservationIgnored private(set) var dismissalTask: Task<Void, Never>?
    @ObservationIgnored private var timeoutID: UUID?

    init(sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.sleep = sleep
    }

    func present(_ diagnostic: BrowserNavigationDiagnostic) {
        let failure = Failure(diagnostic: diagnostic)
        self.failure = failure
        showsDetails = false
        isVisible = true
        startTimeout(for: failure.id)
    }

    func clear() {
        cancelTimeout()
        showsDetails = false
        isVisible = false
        failure = nil
    }

    func dismiss(_ id: UUID) {
        guard failure?.id == id else { return }
        cancelTimeout()
        showsDetails = false
        isVisible = false
    }

    func setDetails(_ visible: Bool, for id: UUID) {
        guard failure?.id == id, isVisible, visible != showsDetails else { return }
        showsDetails = visible
        // Closing details grants a fresh reading interval rather than hiding immediately.
        if visible { cancelTimeout() }
        else { startTimeout(for: id) }
    }

    private func cancelTimeout() {
        dismissalTask?.cancel()
        dismissalTask = nil
        timeoutID = nil
    }

    private func startTimeout(for id: UUID) {
        cancelTimeout()
        let token = UUID()
        timeoutID = token
        dismissalTask = Task { [weak self, sleep] in
            do { try await sleep(Self.autoDismissDelay) }
            catch { return }
            guard let self, timeoutID == token, !showsDetails else { return }
            dismiss(id)
        }
    }
}

/// Browser errors belong above navigation backdrops so they remain readable and actionable.
struct BrowserNavigationErrorBanner: View {
    let page: WorkspaceWebViewModel
    @Environment(\.theme) private var theme

    var body: some View {
        let presentation = page.navigationErrorBanner
        if let failure = presentation.failure, presentation.isVisible {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .accessibilityHidden(true)
                Text("Couldn’t load this page")
                    .font(.callout.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                Button("Retry", action: page.reload)
                    .accessibilityIdentifier("browser-navigation-retry")
                Button("Details") { presentation.setDetails(true, for: failure.id) }
                    .accessibilityIdentifier("browser-navigation-details")
                    .popover(isPresented: Binding(
                        get: { presentation.failure?.id == failure.id && presentation.showsDetails },
                        set: { presentation.setDetails($0, for: failure.id) }
                    ), arrowEdge: .bottom) {
                        details(failure.diagnostic)
                    }
                Button {
                    presentation.dismiss(failure.id)
                } label: {
                    Image(systemName: "xmark")
                        .frame(minWidth: closeWidth, minHeight: touchHeight)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Dismiss navigation error")
                .accessibilityIdentifier("browser-navigation-dismiss")
#if os(macOS)
                .help("Dismiss navigation error")
#endif
            }
            .controlSize(controlSize)
            .padding(.leading, 10)
            .padding(.trailing, 6)
            .padding(.vertical, verticalPadding)
            .background(background, in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(theme.colors.border, lineWidth: 1) }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("browser-navigation-error")
            .id(failure.id)
            .onDisappear { presentation.setDetails(false, for: failure.id) }
        }
    }

    private func details(_ diagnostic: BrowserNavigationDiagnostic) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Navigation details").font(.headline)
            Text(verbatim: diagnostic.message)
            if let code = diagnostic.code {
                Group {
                    if let domain = diagnostic.domain { Text("\(domain) · Code \(code)") }
                    else { Text("Code \(code)") }
                }
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
            }
            if let url = WorkspaceBrowserAddress.httpAlternative(for: URL(string: page.addressText)) {
                Button("Open using HTTP") {
                    page.addressText = url.absoluteString
                    page.openAddress()
                }
            }
        }
        .textSelection(.enabled)
        .padding(14)
        .frame(idealWidth: 300, maxWidth: 320, alignment: .leading)
        .accessibilityIdentifier("browser-navigation-diagnostic")
        .presentationCompactAdaptation(.popover)
    }

    private var background: Color {
#if os(iOS)
        Color(uiColor: .secondarySystemBackground)
#else
        theme.colors.surfaceRaised
#endif
    }

#if os(macOS)
    private let closeWidth: CGFloat = 16
    private let touchHeight: CGFloat = 14
    private let verticalPadding: CGFloat = 5
    private let controlSize: ControlSize = .small
#else
    private let closeWidth: CGFloat = 44
    private let touchHeight: CGFloat = 44
    private let verticalPadding: CGFloat = 0
    private let controlSize: ControlSize = .regular
#endif
}
