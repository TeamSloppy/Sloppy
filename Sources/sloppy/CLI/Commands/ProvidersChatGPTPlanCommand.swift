import ArgumentParser
import Foundation

struct ProvidersChatGPTPlanCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "chatgpt", abstract: "Connect a ChatGPT plan to Sloppy via browser sign-in."
    )

    enum Action: String, ExpressibleByArgument {
        case connect, status, disconnect
    }

    @Argument(help: "The ChatGPT plan action.") var action: Action
    @Option(name: .long) var url: String?
    @Option(name: .long) var token: String?
    @Flag(name: .long, help: "Register a different account when connecting.") var newAccount = false
    @Flag(name: .long) var verbose = false

    mutating func run() async throws {
        let client = SloppyCLIClient.resolve(url: url, token: token, verbose: verbose)
        let path = "/v1/providers/openai/chatgpt/"
        let decoder = JSONDecoder()

        switch action {
        case .connect:
            let body = try client.encode(["newAccount": newAccount])
            let data = try await client.post(path + "start", body: body)
            let login = try decoder.decode(ChatGPTPlanOAuthService.Login.self, from: data)
            print("Finish signing in on the computer running Sloppy:")
            print(login.authorizationURL.absoluteString)
            openBrowser(login.authorizationURL)
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(login.expiresIn))
            while clock.now < deadline {
                try await Task.sleep(for: .seconds(2))
                let status = try decoder.decode(ChatGPTPlanOAuthService.Status.self, from: await client.get(path + "status"))
                guard status.attemptID == login.id, status.phase != .waiting else { continue }
                if status.phase == .connected {
                    CLIStyle.success("ChatGPT plan connected.")
                    print("Manage usage: \(status.usageURL)")
                    return
                }
                CLIStyle.error(status.message ?? "ChatGPT sign-in ended.")
                throw ExitCode.failure
            }
            CLIStyle.error("ChatGPT sign-in timed out.")
            throw ExitCode.failure
        case .status:
            let data = try await client.get(path + "status")
            CLIFormatters.output(data, format: CLIFormatters.resolveFormat("json"))
        case .disconnect:
            let data = try await client.post(path + "disconnect")
            let status = try decoder.decode(ChatGPTPlanOAuthService.Status.self, from: data)
            CLIStyle.success("ChatGPT plan disconnected.")
            if let message = status.message { print(message) }
        }
    }

    private func openBrowser(_ url: URL) {
        #if os(macOS) || os(Linux)
        let process = Process()
        #if os(macOS)
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = [url.absoluteString]
        #else
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["xdg-open", url.absoluteString]
        #endif
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        #endif
    }
}
