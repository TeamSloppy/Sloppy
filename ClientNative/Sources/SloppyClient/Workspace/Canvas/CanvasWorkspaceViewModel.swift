import Foundation
import Observation
import SloppyClientCore
import SloppyFeatureChat

enum MainContentMode: String {
    case coding
    case workspace
}

private struct CanvasWorkspaceTarget: Equatable {
    var workspaceID: String?
    var projectID: String?
    var projectName: String?
}

#if os(macOS)
enum CanvasWorkspacePanel: Equatable {
    case layers, agent
}
#endif

@Observable
@MainActor
final class CanvasWorkspaceViewModel {
    private static let defaultAPIBaseURL = URL(string: "http://localhost:25101")!
    private static let defaultDashboardBaseURL = URL(string: "http://localhost:25102")!
    static let personalWorkspaceName = "Personal"

    private let apiClient: SloppyAPIClient
    var endpoint: SloppyInstanceEndpoint { apiClient.endpoint }
    private let apiBaseURL: URL
    private let dashboardBaseURL: URL
    private var target: CanvasWorkspaceTarget?
    private var resolutionID = UUID()
    @ObservationIgnored private let makeChat: (@MainActor (ChatWorkspaceContext) -> ChatScreenViewModel?)?

    private(set) var projects: [APIProjectRecord] = []
    private(set) var workspaces: [CanvasWorkspaceSummary] = []
    private(set) var selectedWorkspaceID: String?
    private(set) var suggestedWorkspaceID: String?
    private(set) var projectID: String?
    private(set) var projectName: String?
    private(set) var url: URL?
    private(set) var title = "Canvases"
    private(set) var isResolving = false
    private(set) var libraryError: String?
    private(set) var pageReloadToken = 0
    private(set) var document: CanvasWorkspaceDocument?
    private(set) var chat: ChatScreenViewModel?
    private(set) var widgetHTML: [String: String] = [:]
    private(set) var isLoadingDocument = false
    private(set) var editorStatus = "Ready"

    var isSendingPrompt: Bool {
        guard let chat else { return false }
        return chat.isSending || chat.isAwaitingAgentResponse
    }

    #if os(macOS)
    var visiblePanel: CanvasWorkspacePanel?
    var isMiniMapPresented = false
    #else
    var isInspectorPresented = true
    var isLayersPanelPresented = true
    var isMiniMapPresented = true
    #endif
    var selectedElementID: String?
    var isLoadingPage = false
    var pageError: String?

    var isShowingLibrary: Bool {
        selectedWorkspaceID == nil
    }

    var libraryTitle: String {
        projectID == nil ? "Personal Canvases" : "Project Canvases"
    }

    var librarySubtitle: String {
        if let projectName {
            return "Canvases in \(projectName)"
        }
        if projectID != nil {
            return "Canvases in the current project"
        }
        return "Canvases in \(Self.personalWorkspaceName)"
    }

    init(
        baseURL: URL? = nil,
        dashboardBaseURL: URL? = nil,
        apiClient: SloppyAPIClient? = nil,
        makeChat: (@MainActor (ChatWorkspaceContext) -> ChatScreenViewModel?)? = nil
    ) {
        let resolvedAPIBaseURL = baseURL ?? apiClient?.baseURL ?? Self.defaultAPIBaseURL
        self.apiClient = apiClient ?? SloppyAPIClient(baseURL: resolvedAPIBaseURL)
        self.apiBaseURL = resolvedAPIBaseURL
        self.makeChat = makeChat
        self.dashboardBaseURL = dashboardBaseURL ?? Self.defaultDashboardBaseURL
    }

    func resolve(
        workspaceID: String?,
        projectID: String?,
        projectName: String? = nil,
        force: Bool = false
    ) async {
        let normalizedProjectID = Self.normalized(projectID)
        let nextTarget = CanvasWorkspaceTarget(
            workspaceID: Self.normalized(workspaceID),
            projectID: normalizedProjectID,
            projectName: normalizedProjectID == nil ? nil : Self.normalized(projectName)
        )
        guard force || target != nextTarget else {
            return
        }

        target = nextTarget
        self.projectID = nextTarget.projectID
        self.projectName = nextTarget.projectName
        suggestedWorkspaceID = nextTarget.workspaceID
        showLibrary()
        await refreshLibrary()
    }

    func refreshLibrary() async {
        let requestID = UUID()
        resolutionID = requestID
        isResolving = true
        libraryError = nil
        defer {
            if resolutionID == requestID {
                isResolving = false
            }
        }

        var errors: [String] = []

        do {
            let fetchedProjects = try await apiClient.fetchProjectSummaries()
            let sortedProjects = try await ClientBackgroundWork.run {
                fetchedProjects.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            }
            guard resolutionID == requestID, !Task.isCancelled else { return }
            projects = sortedProjects
            if let projectID,
               let selectedProject = projects.first(where: { $0.id == projectID }) {
                projectName = selectedProject.name
            }
        } catch {
            errors.append(error.localizedDescription)
        }

        do {
            let requestedProjectID = projectID
            let fetchedRecords = try await apiClient.fetchCanvasWorkspaces(projectId: requestedProjectID)
            let records = try await ClientBackgroundWork.run {
                fetchedRecords.filter { !$0.isArchived }
                    .filter { requestedProjectID != nil || $0.projectId == nil }
                    .sorted { $0.updatedAt > $1.updatedAt }
            }
            guard resolutionID == requestID else {
                return
            }
            workspaces = records
        } catch {
            errors.append(error.localizedDescription)
        }

        guard resolutionID == requestID else {
            return
        }
        libraryError = errors.first
    }

    func selectProject(_ project: APIProjectRecord?) async {
        let nextProjectID = project?.id
        guard projectID != nextProjectID else {
            return
        }

        projectID = nextProjectID
        projectName = project?.name
        target = CanvasWorkspaceTarget(
            workspaceID: nil,
            projectID: nextProjectID,
            projectName: project?.name
        )
        suggestedWorkspaceID = nil
        showLibrary()
        await refreshLibrary()
    }

    @discardableResult
    func createWorkspace(title: String, description: String?) async throws -> CanvasWorkspaceSummary {
        let workspace = try await apiClient.createCanvasWorkspace(
            title: title,
            description: Self.normalized(description),
            projectId: projectID
        )
        workspaces = ([workspace] + workspaces.filter { $0.id != workspace.id })
            .sorted { $0.updatedAt > $1.updatedAt }
        openWorkspace(workspace)
        return workspace
    }

    func openWorkspace(_ workspace: CanvasWorkspaceSummary) {
        if selectedWorkspaceID != workspace.id {
            chat?.closeSession()
            document = nil
            selectedElementID = nil
            editorStatus = "Ready"
            let context = ChatWorkspaceContext(id: workspace.id, title: workspace.title, projectId: workspace.projectId)
            chat = makeChat?(context) ?? ChatScreenViewModel(
                apiClient: apiClient,
                cacheStore: ClientCacheStore(namespace: apiClient.endpoint.cacheNamespace),
                settings: ClientSettings(),
                connectionMonitor: ConnectionMonitor(baseURL: apiBaseURL),
                restoresLastSession: false,
                workspaceContext: context,
                onOpenSettings: { _ in }
            )
        }
        selectedWorkspaceID = workspace.id
        title = workspace.title
        pageError = nil
        isLoadingPage = false
        url = Self.workspaceURL(
            baseURL: dashboardBaseURL,
            apiBaseURL: apiBaseURL,
            workspaceID: workspace.id
        )
        Task {
            await loadNativeEditor()
        }
    }

    func showLibrary() {
        selectedWorkspaceID = nil
        url = nil
        title = libraryTitle
        pageError = nil
        isLoadingPage = false
        document = nil
        chat?.closeSession()
        chat = nil
    }

    func retry() async {
        pageError = nil
        if selectedWorkspaceID != nil {
            pageReloadToken += 1
        } else {
            await refreshLibrary()
        }
    }

    func currentAccessToken() async -> String? {
        await apiClient.currentAccessToken()
    }

    #if os(macOS)
    func togglePanel(_ panel: CanvasWorkspacePanel) {
        visiblePanel = visiblePanel == panel ? nil : panel
    }
    #endif

    func showAgentChat(focusComposer: Bool = false) {
        #if os(macOS)
        visiblePanel = .agent
        #else
        isInspectorPresented = true
        #endif
        if focusComposer { chat?.requestComposerFocus() }
    }

    func loadNativeEditor(showsLoading: Bool = true) async {
        guard let workspaceID = selectedWorkspaceID else { return }
        if showsLoading {
            isLoadingDocument = true
            pageError = nil
        }
        defer {
            if showsLoading, selectedWorkspaceID == workspaceID { isLoadingDocument = false }
        }
        do {
            let nextDocument = try await apiClient.fetchCanvasWorkspaceDocument(workspaceId: workspaceID)
            guard selectedWorkspaceID == workspaceID else { return }
            if nextDocument.revision >= (document?.revision ?? 0) {
                document = nextDocument
                await loadWidgetArtifacts()
            }
        } catch {
            if showsLoading, selectedWorkspaceID == workspaceID { pageError = error.localizedDescription }
        }
    }

    func addElement(_ kind: CanvasWorkspaceElementKind) async {
        guard let document else { return }
        let offset = Double(document.elements.count % 8) * 28
        let size: (Double, Double) = switch kind {
        case .frame: (520, 340)
        case .table, .widget: (360, 240)
        case .text: (280, 120)
        default: (220, 160)
        }
        let text = kind == .sticky ? "New idea" : kind == .frame ? "Frame" : "New \(kind.rawValue)"
        let element = CanvasWorkspaceElement(
            id: "el-\(UUID().uuidString.lowercased())",
            kind: kind,
            bounds: CanvasWorkspaceRect(x: 180 + offset, y: 160 + offset, width: size.0, height: size.1),
            zIndex: (document.elements.map(\.zIndex).max() ?? 0) + 1,
            data: ["text": .string(text)]
        )
        await commit(
            [.init(kind: .createElement, element: element)],
            summary: "Added \(kind.rawValue)"
        )
        selectedElementID = element.id
    }

    /// Keep research sources on the existing editable canvas, alongside notes and agent results.
    func collectBrowserTabs(_ tabs: [BrowserTabRecord]) async throws -> CanvasWorkspaceSummary {
        let sources = tabs.filter { $0.url != nil }
        let workspace = try await apiClient.createCanvasWorkspace(
            title: "Browsing research", description: "Sources collected from browser tabs", projectId: nil
        )
        let document = try await apiClient.fetchCanvasWorkspaceDocument(workspaceId: workspace.id)
        let operations = sources.enumerated().map { index, tab in
            CanvasWorkspaceOperation(kind: .createElement, element: CanvasWorkspaceElement(
                id: "source-\(tab.id.uuidString.lowercased())", kind: .text,
                bounds: .init(x: 120 + Double(index % 3) * 340, y: 120 + Double(index / 3) * 200, width: 300, height: 160),
                zIndex: index, data: ["text": .string("\(tab.title)\n\(tab.url?.absoluteString ?? "")")]
            ))
        }
        _ = try await apiClient.applyCanvasWorkspaceTransaction(workspaceId: workspace.id, request: .init(
            id: "tx-\(UUID().uuidString.lowercased())", baseRevision: document.revision,
            expectedElementRevisions: [:], operations: operations, summary: "Collected browser sources"
        ))
        return workspace
    }

    func updateElement(_ element: CanvasWorkspaceElement, summary: String = "Updated element") async {
        await commit([.init(kind: .updateElement, element: element)], summary: summary)
    }

    func deleteSelectedElement() async {
        guard let selectedElementID else { return }
        await commit(
            [.init(kind: .deleteElement, targetId: selectedElementID)],
            summary: "Deleted element"
        )
        self.selectedElementID = nil
    }

    func savePencilDrawing(_ data: Data, previewPNG: Data?) async {
        guard var document else { return }
        let drawingID = "native-pencil-drawing"
        let value = CanvasJSONValue.string(data.base64EncodedString())
        let previewURL = previewPNG.map {
            CanvasJSONValue.string("data:image/png;base64,\($0.base64EncodedString())")
        }
        if let index = document.elements.firstIndex(where: { $0.id == drawingID }) {
            document.elements[index].data["pencilDrawing"] = value
            if let previewURL {
                document.elements[index].data["url"] = previewURL
            }
            await updateElement(document.elements[index], summary: "Updated Apple Pencil drawing")
        } else {
            var elementData: [String: CanvasJSONValue] = [
                "title": .string("Apple Pencil drawing"),
                "pencilDrawing": value,
            ]
            if let previewURL {
                elementData["url"] = previewURL
            }
            let element = CanvasWorkspaceElement(
                id: drawingID,
                kind: .image,
                bounds: CanvasWorkspaceRect(x: 0, y: 0, width: 3200, height: 2400),
                zIndex: -1,
                data: elementData
            )
            await commit([.init(kind: .createElement, element: element)], summary: "Added Apple Pencil drawing")
        }
    }

    var pencilDrawingData: Data? {
        guard let encoded = document?.elements.first(where: { $0.id == "native-pencil-drawing" })?
            .data["pencilDrawing"]?.stringValue else { return nil }
        return Data(base64Encoded: encoded)
    }

    func sendRegionPrompt(
        _ prompt: String,
        action: CanvasRegionAgentAction,
        pngData: Data
    ) async -> Bool {
        guard let chat else { return false }
        showAgentChat()
        await chat.waitForInitialData()
        guard self.chat === chat else { return false }
        return chat.sendCanvasSelection(action.agentPrompt(userPrompt: prompt), pngData: pngData)
    }

    private func commit(_ operations: [CanvasWorkspaceOperation], summary: String) async {
        guard var current = document, let workspaceID = selectedWorkspaceID else { return }
        let expected: [String: Int] = Dictionary(uniqueKeysWithValues: operations.compactMap { operation -> (String, Int)? in
            guard let id = operation.element?.id,
                  let existing = current.elements.first(where: { $0.id == id }) else { return nil }
            return (id, existing.revision)
        })
        let request = CanvasWorkspaceTransactionRequest(
            id: "tx-\(UUID().uuidString.lowercased())",
            baseRevision: current.revision,
            expectedElementRevisions: expected,
            operations: operations,
            summary: summary
        )
        apply(operations, to: &current)
        document = current
        do {
            let transaction = try await apiClient.applyCanvasWorkspaceTransaction(
                workspaceId: workspaceID,
                request: request
            )
            if var committedDocument = self.document {
                apply(transaction.operations, to: &committedDocument)
                committedDocument.revision = transaction.revision
                self.document = committedDocument
            }
            editorStatus = "Saved"
        } catch {
            pageError = error.localizedDescription
            await loadNativeEditor()
        }
    }

    private func apply(_ operations: [CanvasWorkspaceOperation], to document: inout CanvasWorkspaceDocument) {
        for operation in operations {
            switch operation.kind {
            case .createElement, .updateElement:
                guard let element = operation.element else { continue }
                document.elements.removeAll { $0.id == element.id }
                document.elements.append(element)
            case .deleteElement:
                document.elements.removeAll { $0.id == operation.targetId }
            }
        }
    }

    private func loadWidgetArtifacts() async {
        let ids = Set((document?.elements ?? []).compactMap { element in
            element.kind == .widget ? element.data["artifactId"]?.stringValue : nil
        })
        for id in ids where widgetHTML[id] == nil {
            if let artifact = try? await apiClient.fetchCanvasWidgetArtifact(id: id) {
                widgetHTML[id] = artifact.html
            }
        }
    }

    private static func workspaceURL(
        baseURL: URL,
        apiBaseURL: URL,
        workspaceID: String
    ) -> URL {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.path = "/workspaces/\(workspaceID)"
        components?.queryItems = [
            URLQueryItem(name: "embed", value: "workspace"),
            URLQueryItem(name: "apiBase", value: apiBaseURL.absoluteString),
        ]
        return components?.url ?? baseURL
    }

    private static func normalized(_ value: String?) -> String? {
        guard let normalized = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !normalized.isEmpty else {
            return nil
        }
        return normalized
    }

}

enum CanvasRegionAgentAction: String, CaseIterable, Identifiable {
    case explain
    case research
    case work

    var id: String { rawValue }

    var title: String { rawValue.capitalized }

    var systemImage: String {
        switch self {
        case .explain: "lightbulb"
        case .research: "magnifyingglass"
        case .work: "hammer"
        }
    }

    func agentPrompt(userPrompt: String) -> String {
        switch self {
        case .explain:
            "Explain the selected canvas region in the attached image. User request: \(userPrompt)"
        case .research:
            "Research the topic shown in the selected canvas region and answer with useful findings and sources. User request: \(userPrompt)"
        case .work:
            "Work collaboratively on the selected canvas region. Use the attached image as context and update or extend the relevant workspace content. User request: \(userPrompt)"
        }
    }
}
