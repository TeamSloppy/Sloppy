import Foundation
import SloppyConsoleProtocol

@main
struct BridgeMain {
    static func main() async {
        let bridge = RelayBridge { reply in
            guard var data = try? ConsoleWire.encode(reply) else { return }
            data.append(0x0A)
            FileHandle.standardOutput.write(data)
        }
        let commands = AsyncStream<String> { continuation in
            Thread.detachNewThread {
                while let line = readLine() { continuation.yield(line) }
                continuation.finish()
            }
        }
        for await line in commands {
            guard let command = try? ConsoleWire.decode(BridgeCommand.self, from: Data(line.utf8)) else {
                // A malformed frame means the parent and child protocols disagree.
                return
            }
            await bridge.handle(command)
        }
    }
}
