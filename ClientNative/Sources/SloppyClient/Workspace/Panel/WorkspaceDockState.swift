import Foundation
import Observation
import SloppyClientCore
import SloppyFeatureChat
import SloppyFeatureProjects

/// Layout uses the detail column after the native sidebar has taken its space.
struct DesktopWorkspaceLayout {
    static let minimumChatWidth: CGFloat = 480
    static let minimumPaneWidth: CGFloat = 320
    static let splitHandleWidth: CGFloat = 24
    static let splitWidth = minimumPaneWidth * 2 + splitHandleWidth
    static let inspectorWidth: CGFloat = 304
    static let minimumDockWidth: CGFloat = 320

    let contentMinimum: CGFloat
    let inspector: CGFloat

    init(width: CGFloat, dockPresented: Bool, split: Bool) {
        let dock = dockPresented ? Self.minimumDockWidth : 0
        contentMinimum = split && width >= Self.splitWidth + dock ? Self.splitWidth : Self.minimumChatWidth
        let remaining = width - contentMinimum - dock
        inspector = remaining >= 264 ? min(remaining, Self.inspectorWidth) : 0
    }

    static func primaryWidth(in width: CGFloat, fraction: CGFloat) -> CGFloat {
        let proposed = width * fraction - splitHandleWidth / 2
        return min(max(minimumPaneWidth, proposed), width - splitHandleWidth - minimumPaneWidth)
    }
}

/// UI state belongs to a project (and server), not to the panel's visibility.
@Observable
@MainActor
final class WorkspaceDockState {
    var isPresented = false
    var preferredWidth: CGFloat = 480
    private(set) var tabs: [WorkspaceDockTab] = []
    var selectedID: UUID?
    var context: WorkspacePanelContext?

    init(context: WorkspacePanelContext? = nil) {
        self.context = context
    }

    var selectedTab: WorkspaceDockTab? { tabs.first { $0.id == selectedID } }

    func openCanvas(_ canvas: CanvasWorkspaceViewModel) {
        let number = (tabs.filter { $0.kind == .files }.map(\.number).max() ?? 0) + 1
        let tab = WorkspaceDockTab(kind: .files, number: number)
        tab.canvas = canvas
        tabs.append(tab)
        select(tab)
    }

    @discardableResult
    func open(_ kind: WorkspaceSidePanelItem, browser: WorkspaceWebViewModel? = nil, present: Bool = true) -> WorkspaceDockTab {
        if let browser, let tab = tabs.first(where: { $0.browser === browser }) {
            if present { select(tab) }
            return tab
        }
        if kind == .files || kind == .review, let tab = tabs.first(where: {
            $0.kind == kind && $0.sourceFile == nil && $0.referencePreview == nil && $0.workflowReference == nil && $0.canvas == nil
        }) {
            if present { select(tab) }
            return tab
        }
        let number = (tabs.filter { $0.kind == kind }.map(\.number).max() ?? 0) + 1
        let tab = WorkspaceDockTab(kind: kind, number: number, browser: browser)
        tabs.append(tab)
        if present { select(tab) }
        return tab
    }

    @discardableResult
    func openReferencePreview(_ reference: ChatComposerReference, apiClient: SloppyAPIClient) -> WorkspaceDockTab {
        if let tab = tabs.first(where: { $0.referencedObject?.target == reference.target && $0.referencePreview?.apiClient.endpoint == apiClient.endpoint }) {
            select(tab)
            return tab
        }
        let tab = WorkspaceDockTab(kind: .files, number: (tabs.filter { $0.kind == .files }.map(\.number).max() ?? 0) + 1)
        tab.referencedObject = reference
        tab.referencePreview = WorkspaceReferencePreviewModel(reference: reference, apiClient: apiClient)
        tabs.append(tab)
        select(tab)
        return tab
    }

    @discardableResult
    func openWorkflow(_ reference: ProjectWorkflowReference, apiClient: SloppyAPIClient) -> WorkspaceDockTab {
        if let tab = tabs.first(where: { $0.workflowReference == reference && $0.workflowEndpoint == apiClient.endpoint }) {
            if tab.workflow?.selectedWorkflowID != reference.workflowID {
                tab.workflow?.selectWorkflow(reference.workflowID)
                tab.workflow?.selectRun(nil)
            }
            select(tab)
            return tab
        }
        let tab = WorkspaceDockTab(kind: .files, number: (tabs.filter { $0.kind == .files }.map(\.number).max() ?? 0) + 1)
        tab.workflowReference = reference
        tab.workflowEndpoint = apiClient.endpoint
        tab.workflow = ProjectWorkflowViewModel(apiClient: apiClient, initialWorkflowID: reference.workflowID)
        tabs.append(tab)
        select(tab)
        return tab
    }

    @discardableResult
    func openSourceFile(_ reference: SourceFileReference, apiClient: SloppyAPIClient,
                        scope: WorkspaceSourceFileViewModel.Scope) -> WorkspaceDockTab {
        if let tab = tabs.first(where: {
            $0.sourceFile?.reference.path == reference.path && $0.sourceFile?.scope == scope
                && $0.sourceFile?.apiClient.endpoint == apiClient.endpoint
        }) {
            tab.sourceFile?.navigate(to: reference)
            select(tab)
            return tab
        }
        let number = (tabs.filter { $0.kind == .files }.map(\.number).max() ?? 0) + 1
        let tab = WorkspaceDockTab(kind: .files, number: number)
        tab.sourceFile = WorkspaceSourceFileViewModel(reference: reference, apiClient: apiClient, scope: scope)
        tabs.append(tab)
        select(tab)
        return tab
    }

    func select(_ tab: WorkspaceDockTab) {
        guard tabs.contains(where: { $0.id == tab.id }) else { return }
        selectedID = tab.id
        isPresented = true
    }

#if os(macOS)
    @discardableResult
    func presentDevice(_ session: WorkspaceDeviceSession) -> WorkspaceDockTab {
        let tab = tabs.first { $0.devices === session } ?? open(.devices)
        tab.devices = session
        tab.isChatDevice = true
        select(tab)
        return tab
    }
#endif

    func toggleVisibility() {
#if os(macOS)
        if isPresented {
            hide()
        } else if selectedTab == nil {
            if let browser = tabs.first(where: { $0.kind == .browser }) {
                select(browser)
            } else {
                open(.browser)
            }
        } else {
            isPresented = true
        }
#else
        isPresented.toggle()
#endif
    }
    func hide() { isPresented = false }

    func close(_ id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        let tab = tabs.remove(at: index)
        tab.terminal?.terminate()
        tab.canvas?.chat?.closeSession()
#if os(macOS)
        if !tab.isChatDevice { tab.devices?.stop() }
#endif
        if selectedID == id {
            selectedID = tabs.isEmpty ? nil : tabs[min(index, tabs.count - 1)].id
        }
#if os(macOS)
        if tabs.isEmpty { hide() }
#endif
    }

    func closeSelectedTabOrHide() {
        if let selectedID {
            close(selectedID)
        } else {
            hide()
        }
    }

    static func visibleWidth(preferred: CGFloat, available: CGFloat, minimum: CGFloat = 240,
                             contentMinimum: CGFloat? = nil) -> CGFloat {
        let maximum = max(0, available - (contentMinimum ?? min(320, available * 0.45)))
        return min(max(preferred, min(minimum, maximum)), maximum)
    }
}

@Observable
@MainActor
final class WorkspaceDockTab: Identifiable {
    let id = UUID()
    let kind: WorkspaceSidePanelItem
    let number: Int
    let browser: WorkspaceWebViewModel?
    var reviewReference: CodeReviewReference?
    var reviewSessionID: String?
    var reviewDisplayTitle: String?
    var chat: ChatScreenViewModel?
    var terminal: WorkspaceTerminalSession?
    var panel: WorkspacePanelViewModel?
    var workflowReference: ProjectWorkflowReference?
    var workflowEndpoint: SloppyInstanceEndpoint?
    var workflow: ProjectWorkflowViewModel?
    var sourceFile: WorkspaceSourceFileViewModel?
    var referencedObject: ChatComposerReference?
    var referencePreview: WorkspaceReferencePreviewModel?
    var canvas: CanvasWorkspaceViewModel?
#if os(macOS)
    var devices: WorkspaceDeviceSession?
    var isChatDevice = false
#endif

    var systemImage: String {
        if canvas != nil { return "square.grid.2x2" }
        if workflow != nil { return "arrow.triangle.branch" }
        return referencedObject?.systemImage ?? (sourceFile == nil ? kind.systemImage : "chevron.left.forwardslash.chevron.right")
    }

    init(kind: WorkspaceSidePanelItem, number: Int, browser: WorkspaceWebViewModel? = nil) {
        self.kind = kind
        self.number = number
        self.browser = kind == .browser ? (browser ?? WorkspaceWebViewModel()) : nil
    }

    var title: String {
        if let canvas { return canvas.title }
        if let referencedObject { return referencedObject.title }
        if let reviewDisplayTitle { return reviewDisplayTitle }
        if let workflowReference { return workflow?.selectedWorkflow?.name ?? workflowReference.workflowID }
        if let sourceFile { return sourceFile.title }
        if let browser {
            if let title = browser.pageTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
                return title
            }
            if let url = browser.currentURL, url.absoluteString != "about:blank" {
                return url.host ?? url.absoluteString
            }
            return "New tab"
        }
        return number == 1 ? kind.title : "\(kind.title) \(number)"
    }
}

@MainActor
final class WorkspaceDockStore {
    private var states: [String: WorkspaceDockState] = [:]

    func state(server: String, projectID: String?, fallbackID: String, context: WorkspacePanelContext?) -> WorkspaceDockState {
        let key = "\(server)|\(projectID.map { "project:\($0)" } ?? "tab:\(fallbackID)")"
        if let state = states[key] { return state }
        let state = WorkspaceDockState(context: context)
        states[key] = state
        return state
    }

    func terminateAll() {
        for state in states.values {
            for tab in state.tabs { tab.terminal?.terminate() }
        }
    }

#if os(macOS)
    func dismissDevice(_ session: WorkspaceDeviceSession) {
        for state in states.values {
            for tab in state.tabs where tab.devices === session {
                state.close(tab.id)
            }
        }
    }
#endif
}
