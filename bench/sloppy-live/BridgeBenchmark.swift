import Foundation
import Protocols

/// Real actor, in-process companion, no model, HTTP, screen capture or input events.
@main
struct BridgeBenchmark {
    static func main() async throws {
        for wait in [false, true] {
            let bridge = DesktopComputerBridgeService()
            let binding = DesktopComputerBinding(connectionId: UUID().uuidString, deviceId: UUID().uuidString,
                                                 agentId: "bench", sessionId: "form")
            try await bridge.register(binding)
            let worker = Task {
                while !Task.isCancelled {
                    let result = try await (wait ? bridge.waitForCommands(binding) : bridge.poll(binding))
                    for command in result.commands {
                        try await bridge.complete(.init(binding: binding, commandId: command.id, data: command.input))
                    }
                    if result.longPolling != true { try await Task.sleep(for: .milliseconds(300)) }
                }
            }
            defer { worker.cancel() }
            // Warm up the connection before measuring eight dependent actions.
            var elapsed = Duration.zero
            for index in 0...8 {
                let input: JSONValue = .object(["index": .number(Double(index))])
                let start = ContinuousClock.now
                let output = try await bridge.run(agentID: binding.agentId, sessionID: binding.sessionId,
                                                  name: "computer.type", input: input)
                guard output.asObject?["index"] == .number(Double(index)) else {
                    throw DesktopComputerBridgeError.unknownCommand
                }
                if index > 0 { elapsed += start.duration(to: .now) }
            }
            print(wait ? "wait" : "legacy", "8/8", elapsed)
            worker.cancel()
            await bridge.shutdown()
            _ = await worker.result
        }
    }
}
