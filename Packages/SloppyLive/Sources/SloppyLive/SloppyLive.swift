import Foundation
import SloppyComputerControl
#if os(macOS)
import AppKit
#endif

final class SampleForm: FormSurface {
    let fields = ["Project", "Owner", "City", "Team", "Platform", "Language", "Branch", "Version"]
    private(set) var values: [String: String] = [:]
    func read(_ field: String) throws -> String { values[field] ?? "" }
    func write(_ edit: Edit) throws { values[edit.field] = edit.text }
}

@main
@MainActor
struct SloppyLive {
    static func main() async {
        do {
            let args = Array(CommandLine.arguments.dropFirst())
            if args == ["fixture"] || args == ["fixture-step"] {
                try await run(SampleForm(), singleStep: args == ["fixture-step"])
                return
            }
            #if os(macOS)
            if args == ["demo"] || (args.isEmpty && Bundle.main.bundleIdentifier == "local.sloppy.LivePreview") {
                LiveDemo.launch()
                return
            }
            if args.first == "form", args.count == 2 || (args.count == 3 && args.last == "--visual") {
                let visual = args.count == 3
                if visual { NSApplication.shared.setActivationPolicy(.accessory) }
                try await run(MacForm(bundleID: args[1]), visual: visual)
                return
            }
            #endif
            print("""
            sloppy-live fixture | fixture-step | demo | form <frontmost-bundle-id> [--visual]
            Reads one JSON line from stdin after printing empty field names.
            Example: {"edits":[{"field":"Project","text":"Sloppy"}]}
            Writes at most 16 empty fields. No submit. Ctrl-C to stop.
            """)
            if args != ["--help"] { exit(2) }
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }

    private static func run(_ surface: some FormSurface, singleStep: Bool = false, visual: Bool = false) async throws {
        var session = FormSession(surface: surface)
        let encoder = JSONEncoder()
        let start = ContinuousClock.now
        var applyTime = Duration.zero
        var bytes = 0
        var plans = 0
        repeat {
            let observation = try session.observe()
            if observation.emptyFields.isEmpty && plans > 0 { break }
            let payload = try encoder.encode(observation)
            bytes += payload.count
            FileHandle.standardOutput.write(payload + Data([10]))
            guard !observation.emptyFields.isEmpty else { return }
            guard let line = readLine(), line.utf8.count <= 32768, start.duration(to: .now) < .seconds(90) else {
                throw ComputerControlError.invalidArguments("Expected a bounded JSON plan within 90 seconds.")
            }
            let plan = try JSONDecoder().decode(FormPlan.self, from: Data(line.utf8))
            guard !singleStep || plan.edits.count == 1 else {
                throw ComputerControlError.invalidArguments("The baseline accepts one field per turn.")
            }
            do {
                let applyStart = ContinuousClock.now
                #if os(macOS)
                if visual {
                    try await session.applyVisual(plan, observed: observation)
                } else {
                    try session.apply(plan, observed: observation)
                }
                #else
                try session.apply(plan, observed: observation)
                #endif
                applyTime += applyStart.duration(to: .now)
                plans += 1
            } catch {
                throw ComputerControlError.operationFailed(
                    "Stopped after \(session.verified) verified edits. Partial changes may remain. " + error.localizedDescription
                )
            }
        } while singleStep
        let result: [String: Double] = [
            "verified": Double(session.verified), "applyMS": milliseconds(applyTime),
            "observationBytes": Double(bytes), "plans": Double(plans),
            "wallMS": milliseconds(start.duration(to: .now))
        ]
        FileHandle.standardOutput.write(try encoder.encode(result) + Data([10]))
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }
}
