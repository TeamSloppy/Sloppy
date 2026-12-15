import Foundation
import AppKit
import SloppyClientCore
import SloppyComputerControl
import SloppyClientUI
import SwiftUI

@MainActor
final class DesktopComputerConnection {
    struct Dependencies {
        var register: (DesktopComputerBinding) async throws -> Bool
        var poll: (DesktopComputerBinding) async throws -> DesktopComputerCommands
        var complete: (DesktopComputerCompletion) async throws -> Void
        var disconnect: (DesktopComputerBinding) async throws -> Void
        var sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
        var launch: (DesktopComputerBinding, String) async throws -> String = { _, _ in
            throw CompanionError.disconnected
        }
    }

    private let dependencies: Dependencies
    private let capture: DesktopContextCapture
    private let input = DesktopComputerInput()
    private var pointer: AgentPointerOverlay?
    var livePanelVisible = false {
        didSet { if oldValue != livePanelVisible { hidePointer() } }
    }
    var onLiveTarget: ((CGPoint) -> Void)?
    var agentPaletteID: String?
    private(set) var binding: DesktopComputerBinding?
    private(set) var supportsAppLaunch = false
    private var task: Task<Void, Never>?
    private var generation = UUID()
    var onError: ((String) -> Void)?
    var onAction: (() -> Void)?
    var onReconnected: (() -> Void)?
    var screenPoint: CGPoint = .zero

    init(baseURL: URL, capture: DesktopContextCapture, tlsFingerprint: String? = nil,
         authSessionStore: AuthSessionStore = .shared) {
        let http = BackendHTTPClient(baseURL: baseURL, tlsFingerprint: tlsFingerprint, authSessionStore: authSessionStore)
        dependencies = Dependencies(
            register: {
                let reply: [String: String] = try await http.post("/v1/desktop-computer/register", body: $0)
                return reply["appLaunchTool"] == "computer.open_app"
            },
            poll: { try await http.post("/v1/desktop-computer/poll?wait=1", body: $0) },
            complete: { try await http.post("/v1/desktop-computer/complete", body: $0) },
            disconnect: { try await http.post("/v1/desktop-computer/disconnect", body: $0) },
            launch: { try await Self.invokeLaunch(http: http, binding: $0, bundleID: $1) }
        )
        self.capture = capture
    }

    init(capture: DesktopContextCapture, dependencies: Dependencies) {
        self.capture = capture
        self.dependencies = dependencies
    }

    // The local model only proposes a target. Core still applies the agent's
    // tool policy, approvals and binding before dispatching to this Mac.
    static func invokeLaunch(http: BackendHTTPClient, binding: DesktopComputerBinding, bundleID: String) async throws -> String {
        struct Request: Encodable {
            let tool = "computer.open_app"
            let arguments: [String: String]
        }
        struct Response: Decodable {
            struct Result: Decodable { let application: String?; let bundleIdentifier: String? }
            struct Failure: Decodable { let message: String }
            let ok: Bool
            let data: Result?
            let error: Failure?
        }
        let agent = BackendHTTPClient.encodePathSegment(binding.agentId)
        let session = BackendHTTPClient.encodePathSegment(binding.sessionId)
        let result: Response = try await http.post("/v1/agents/\(agent)/sessions/\(session)/tools/invoke",
                                                   body: Request(arguments: ["application": bundleID]))
        guard result.ok, result.data?.bundleIdentifier == bundleID else {
            throw ComputerControlError.operationFailed(result.error?.message ?? "Could not verify the application launch.")
        }
        return result.data?.application ?? bundleID
    }

    func launchApplication(bundleID: String) async throws -> String {
        guard let binding, supportsAppLaunch else { throw CompanionError.disconnected }
        return try await dependencies.launch(binding, bundleID)
    }

    func connect(_ binding: DesktopComputerBinding) async throws {
        stopLocally()
        let generation = self.generation
        self.binding = binding
        var needsRegistration = false
        do {
            // After a fast relaunch Core can still hold the previous process's
            // ten-second lease. Retry only registration, with the same device
            // and session. A persistent conflict remains an error.
            var retries = 0
            while true {
                do {
                    try await register(binding, generation: generation)
                    break
                } catch let error as APIError where error.statusCode == 409 && retries < 4 {
                    retries += 1
                    try await dependencies.sleep(.seconds(3))
                    guard self.generation == generation, !Task.isCancelled else { throw CancellationError() }
                }
            }
        } catch {
            guard self.generation == generation else { throw CancellationError() }
            if Task.isCancelled { stopLocally(); throw CancellationError() }
            guard Self.canRetry(error) else { stopLocally(); throw error }
            needsRegistration = true
            reportRetry(error)
        }
        task = Task { [weak self, needsRegistration] in
            guard let self else { return }
            await self.poll(binding, generation: generation, needsRegistration: needsRegistration)
        }
    }

    private func register(_ binding: DesktopComputerBinding, generation: UUID) async throws {
        let supportsLaunch = try await dependencies.register(binding)
        guard self.generation == generation, !Task.isCancelled else {
            try? await dependencies.disconnect(binding)
            throw CancellationError()
        }
        supportsAppLaunch = supportsLaunch
    }

    private func poll(_ binding: DesktopComputerBinding, generation: UUID, needsRegistration: Bool) async {
        var needsRegistration = needsRegistration
        while !Task.isCancelled, self.generation == generation {
            do {
                if needsRegistration {
                    try await dependencies.sleep(.seconds(3))
                    guard self.generation == generation, !Task.isCancelled else { return }
                    try await register(binding, generation: generation)
                    needsRegistration = false
                    onReconnected?()
                }
                let result = try await dependencies.poll(binding)
                for command in result.commands {
                    guard !Task.isCancelled, self.generation == generation, self.binding == binding,
                          command.expiresAt > Date() else { continue }
                    let completion = await perform(command, binding: binding, generation: generation)
                    guard self.generation == generation, !Task.isCancelled else { return }
                    // A failed delivery must never replay the computer action.
                    try await dependencies.complete(completion)
                }
                // Older Cores ignore the query parameter and return immediately.
                if result.longPolling != true {
                    try await dependencies.sleep(.milliseconds(300))
                }
            } catch is CancellationError {
                return
            } catch {
                guard self.generation == generation, !Task.isCancelled else { return }
                guard Self.canRetry(error) else {
                    stopLocally()
                    onError?("Computer control disconnected: " + error.localizedDescription)
                    return
                }
                needsRegistration = true
                reportRetry(error)
            }
        }
    }

    private func reportRetry(_ error: Error) {
        supportsAppLaunch = false
        hidePointer()
        onError?("Computer control reconnecting in 3 seconds: " + error.localizedDescription)
    }

    private static func canRetry(_ error: Error) -> Bool {
        if let apiError = error as? APIError, let status = apiError.statusCode {
            return status == 404 || status == 408 || status == 429 || status >= 500
        }
        return error is URLError && (error as? URLError)?.code != .cancelled
    }

    /// Revoke locally before any network await: Stop must not wait for Core.
    func stopLocally() {
        supportsAppLaunch = false
        hidePointer()
        generation = UUID()
        task?.cancel()
        task = nil
        binding = nil
    }

    private func hidePointer() {
        if let pointer {
            capture.excludedWindowIDs.remove(pointer.windowID)
            pointer.hide()
            self.pointer = nil
        }
    }

    func disconnect() async {
        let old = binding
        stopLocally()
        if let old { try? await dependencies.disconnect(old) }
    }

    private func makeOverlay(agentID: String) -> AgentPointerOverlay {
        guard !livePanelVisible else { return AgentPointerOverlay() }
        let renderer = ImageRenderer(content: AgentBotAvatar(agentID: agentID, size: 30, paletteID: agentPaletteID))
        renderer.scale = 2
        return AgentPointerOverlay(mascot: renderer.cgImage)
    }

    private func perform(_ command: DesktopComputerCommand, binding: DesktopComputerBinding, generation: UUID) async -> DesktopComputerCompletion {
        do {
            guard self.generation == generation, command.expiresAt > Date() else { throw CancellationError() }
            if command.name == "computer.screenshot" {
                let image = try await capture.captureDisplay(at: screenPoint)
                return .init(binding: binding, commandId: command.id, data: image.result, imageBase64: image.png.base64EncodedString())
            }
            if command.name == "computer.open_app" {
                let url = try await DesktopApplicationLauncher.locate(command.input.application)
                try Task.checkCancellation()
                guard self.generation == generation, binding == self.binding, command.expiresAt > Date() else {
                    throw CancellationError()
                }
                onAction?()
                let app = try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
                guard !app.isTerminated else { throw ComputerControlError.operationFailed("The application exited.") }
                return .init(binding: binding, commandId: command.id,
                             data: .init(application: app.localizedName, bundleIdentifier: app.bundleIdentifier))
            }
            guard AXIsProcessTrusted() else {
                throw ComputerControlError.permissionDenied("Enable Accessibility for Sloppy Desktop Companion.")
            }
            onAction?()
            switch command.name {
            case "computer.click":
                let point = try input.clickPoint(command.input)
                let overlay = pointer ?? makeOverlay(agentID: binding.agentId)
                pointer = overlay
                let target = AgentPointerOverlay.appKitPoint(point)
                overlay.showsBadge = !livePanelVisible
                if livePanelVisible { onLiveTarget?(target) }
                let travel = overlay.move(to: target, agent: binding.agentId,
                                          status: "Live", seconds: 0.18)
                capture.excludedWindowIDs.insert(overlay.windowID)
                if travel > .zero { try await Task.sleep(for: travel) }
                try Task.checkCancellation()
                guard self.generation == generation, binding == self.binding, command.expiresAt > Date(),
                      AXIsProcessTrusted() else { throw CancellationError() }
                try input.click(command.input)
                overlay.markAction(fadeWhenIdle: true)
            case "computer.type":
                pointer?.markAction(fadeWhenIdle: true, textEntry: true)
                let text = command.input.text ?? ""
                try await DesktopTextEntry.insert(text) {
                    self.generation == generation && self.binding == binding && command.expiresAt > Date()
                }
                return .init(binding: binding, commandId: command.id,
                             data: .init(textVerified: true, characters: text.count))
            case "computer.key":
                try input.key(command.input)
            default:
                throw ComputerControlError.invalidArguments("Unsupported desktop command.")
            }
            return .init(binding: binding, commandId: command.id, data: .init())
        } catch {
            return .init(binding: binding, commandId: command.id, error: error.localizedDescription)
        }
    }
}
