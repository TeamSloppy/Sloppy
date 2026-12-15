#if os(macOS)
import AppKit
import SloppyComputerControl

@MainActor
protocol VisualFormSurface: FormSurface {
    func target(_ field: String) throws -> CGPoint
}

extension FormSession {
    mutating func applyVisual(
        _ plan: FormPlan, observed: Observation, demo: Bool = false,
        progress: (Int) -> Void = { _ in }
    ) async throws {
        guard let form = surface as? any VisualFormSurface else {
            throw ComputerControlError.unsupportedPlatform("Visual mode requires a macOS form.")
        }
        try preflight(plan, observed: observed)
        let overlay = AgentPointerOverlay()
        defer { overlay.hide() }
        for (index, edit) in plan.edits.enumerated() {
            try Task.checkCancellation()
            let point = try form.target(edit.field)
            let duration = overlay.move(to: point, agent: "Sloppy", status: "\(index + 1) / \(plan.edits.count)",
                                        seconds: demo ? 0.42 : 0.20)
            if duration > .zero { try await Task.sleep(for: duration) }
            // The window can move or another app may take focus during travel.
            guard try form.target(edit.field) == point else {
                throw ComputerControlError.operationFailed("Target moved during pointer travel.")
            }
            try perform(edit)
            overlay.markAction(textEntry: true)
            progress(verified)
            if demo && index + 1 < plan.edits.count { try await Task.sleep(for: .milliseconds(260)) }
        }
        try verifyAll(plan)
        // Once all writes have been verified, losing focus only ends the
        // visual feedback. It cannot retroactively cancel the finished plan.
        try? await Task.sleep(for: .milliseconds(demo ? 420 : 240))
    }
}
#endif
