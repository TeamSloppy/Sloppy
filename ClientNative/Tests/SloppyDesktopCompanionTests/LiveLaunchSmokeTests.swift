import AppKit
import AVFoundation
import Foundation
import SloppyClientCore
import Testing
@testable import SloppyDesktopCompanion

/// Explicit opt-in only. Use a disposable loopback Core with a "livecheck"
/// agent whose only enabled tools are computer.open_app and session.complete.
@MainActor
struct LiveLaunchSmokeTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SLOPPY_ISOLATED_LIVE_SMOKE"] != nil))
    func spokenRequestOpensCalculator() async throws {
        let root = try #require(ProcessInfo.processInfo.environment["SLOPPY_ISOLATED_LIVE_SMOKE"])
        let directory = URL(fileURLWithPath: root, isDirectory: true)
        let url = try #require(URL(string: "http://127.0.0.1:26483"))
        let config = try Data(contentsOf: directory.appendingPathComponent(".sloppy/sloppy.json"))
        let settings = try #require(JSONSerialization.jsonObject(with: config) as? [String: Any])
        let auth = try #require(settings["auth"] as? [String: String])
        let token = try #require(auth["token"])
        let store = AuthSessionStore(persistence: .memory)
        await store.saveStaticToken(token, for: url)
        let client = SloppyAPIClient(baseURL: url, authSessionStore: store)
        let http = BackendHTTPClient(baseURL: url, authSessionStore: store)
        let session = try await client.createAgentSession(agentId: "livecheck", title: "Live smoke")
        let binding = DesktopComputerBinding(connectionId: UUID().uuidString, deviceId: UUID().uuidString,
                                            agentId: "livecheck", sessionId: session.id)
        let clock = ContinuousClock()
        var lastVoice: ContinuousClock.Instant?
        var acknowledged = false
        let model = ProcessInfo.processInfo.environment["SLOPPY_LIVE_FAST_MODEL"]
        let router = LiveAppRouter()
        defer { router.stop() }
        if let model {
            let start = clock.now
            router.start(model: URL(fileURLWithPath: model))
            if ProcessInfo.processInfo.environment["SLOPPY_LIVE_COLD_START"] == nil {
                while !router.ready && start.duration(to: clock.now) < .seconds(18) {
                    try await Task.sleep(for: .milliseconds(50))
                }
                try #require(router.ready)
                print("Live smoke: warmup", start.duration(to: clock.now))
            }
        }
        var boundary: ContinuousClock.Instant?
        var submitted: ContinuousClock.Instant?
        var results: [DesktopComputerCompletion] = []
        let bridge = DesktopComputerConnection(capture: DesktopContextCapture(), dependencies: .init(
            register: {
                let reply: [String: String] = try await http.post("/v1/desktop-computer/register", body: $0)
                return reply["appLaunchTool"] == "computer.open_app"
            },
            poll: { owner in
                let received: DesktopComputerCommands = try await http.post("/v1/desktop-computer/poll?wait=1", body: owner)
                for command in received.commands {
                    guard command.name == "computer.open_app",
                          (model != nil ? command.input.application == "com.apple.calculator" :
                            try DesktopApplicationLauncher.resolve(command.input.application).lastPathComponent == "Calculator.app")
                    else { throw CocoaError(.userCancelled) }
                }
                return received
            },
            complete: { result in
                if let lastVoice { print("Live smoke: last voice to launch", lastVoice.duration(to: clock.now)) }
                try await http.post("/v1/desktop-computer/complete", body: result)
                results.append(result)
                if let submitted { print("Live smoke: POST to launch completion", submitted.duration(to: clock.now)) }
            },
            disconnect: { try await http.post("/v1/desktop-computer/disconnect", body: $0) },
            launch: { try await DesktopComputerConnection.invokeLaunch(http: http, binding: $0, bundleID: $1) }
        ))
        try await bridge.connect(binding)
        defer { bridge.stopLocally() }
        let audio = try AVAudioFile(forReading: directory.appendingPathComponent("request.wav"))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.length)))
        try audio.read(into: buffer)
        let channel = try #require(buffer.floatChannelData?[0])
        let rate = buffer.format.sampleRate
        let samples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))) + [Float](repeating: 0, count: Int(rate * 1.6))
        let engine = try #require(LiveLocalWhisper.installed())
        let whisper = LiveLocalWhisper.Session(engine: engine, locale: "ru-RU")
        let (stream, frames) = LiveMicrophone.Stream.makeStream()
        let live = LiveVoiceSession()
        defer { live.mute() }
        live.start(.init(
            open: { .init(rate: rate, stream: stream) }, close: { frames.finish(); whisper.stop() },
            transcribe: { samples, rate in
                boundary = clock.now
                let text = try await whisper.transcribe(samples, rate: rate)
                print("Live smoke transcript:", text)
                return text
            }, submit: { text in
                submitted = clock.now
                if let boundary { print("Live smoke: recognition", boundary.duration(to: clock.now)) }
                if model != nil {
                    let target = await router.launchID(for: text, locale: "ru-RU")
                    let id = try #require(target)
                    try #require(id == "com.apple.calculator")
                    _ = try await bridge.launchApplication(bundleID: id)
                    acknowledged = true
                    return
                }
                _ = try await client.postSessionMessageWithReceipt(agentId: "livecheck", sessionId: session.id,
                                                                  content: text, clientMessageId: UUID().uuidString)
                acknowledged = true
            }, allowLocalPreview: true, prepareRecognition: { whisper.prepare() }
        ))
        let start = clock.now
        for offset in stride(from: 0, to: samples.count, by: 960) {
            let end = min(offset + 960, samples.count)
            let chunk = Array(samples[offset..<end])
            try await clock.sleep(until: start.advanced(by: .seconds(Double(end) / rate)))
            let power = chunk.reduce(Float(0)) { $0 + $1 * $1 } / Float(chunk.count)
            if 10 * log10(power) >= -42 { lastVoice = clock.now }
            frames.yield(chunk)
        }
        let deadline = clock.now.advanced(by: .seconds(45))
        while (results.isEmpty || !acknowledged) && live.error == nil && clock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        await bridge.disconnect()
        #expect(live.error == nil)
        #expect(acknowledged)
        #expect(results.count == 1)
        let completion = try #require(results.first)
        #expect(completion.error == nil)
        let launched = try #require(completion.data?.bundleIdentifier)
        #expect(launched == "com.apple.calculator")
        #expect(!NSRunningApplication.runningApplications(withBundleIdentifier: launched).isEmpty)
        if model != nil {
            for other in ["Как открыть калькулятор?", "Не открывай Калькулятор", "Открой Калькулятор и посчитай два плюс три"] {
                let id = await router.launchID(for: other, locale: "ru-RU")
                #expect(id == nil)
            }
        }
    }
}
