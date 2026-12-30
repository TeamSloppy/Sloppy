import Foundation
import WebKit

/// The host supplies a visible WKWebView. The agent only sees a bounded projection,
/// never a JavaScript evaluator, arbitrary selectors, cookies or form values.
@MainActor
public final class LocalBrowserDocument {
    private static let world = WKContentWorld.world(name: "team.sloppy.agent.form")
    private static let script: String? = {
        guard let url = Bundle.module.url(forResource: "LocalBrowser", withExtension: "js") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }()
    private let webView: WKWebView

    public init(webView: WKWebView) {
        self.webView = webView
    }

    private func evaluate(_ arguments: [String: LocalValue], url: URL) async throws -> LocalValue {
        try Task.checkCancellation()
        guard let script = Self.script, webView.url == url, !webView.isLoading else { throw LocalToolError.changed }
        var input = arguments
        input["url"] = .string(url.absoluteString)
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(input))
        let raw = try await webView.callAsyncJavaScript(
            script, arguments: ["command": object], in: nil, contentWorld: Self.world
        )
        guard let json = raw as? String, json.utf8.count <= 256 * 1024 else { throw LocalToolError.invalidResponse }
        let result = try JSONDecoder().decode(LocalValue.self, from: Data(json.utf8))
        if let failure = result.asObject?["error"]?.asString {
            switch failure {
            case "changed": throw LocalToolError.changed
            case "manual": throw LocalToolError.interactionRequired
            case "sensitive": throw LocalToolError.sensitive
            default: throw LocalToolError.invalid
            }
        }
        return result
    }

    public func run(
        _ call: LocalDeviceCall, expectedURL: URL, approve: LocalToolEnvironment.Approval
    ) async throws -> LocalValue {
        guard expectedURL.scheme?.lowercased() == "https", expectedURL.user == nil, expectedURL.password == nil,
              let host = expectedURL.host else { throw LocalToolError.invalidURL }
        let token = LocalValue.string(String(UUID().uuidString.prefix(8)))
        let origin = expectedURL.port.map { "\(host):\($0)" } ?? host
        var command: [String: LocalValue] = ["token": token]
        switch call.name {
        case "browser.read":
            let offset = try call.integer("offset", default: 0)
            guard (0...128_000).contains(offset) else { throw LocalToolError.invalid }
            command["operation"] = .string("read")
            command["offset"] = .number(Double(offset))
        case "browser.find":
            command["operation"] = .string("find")
            command["query"] = .string(try call.string("query"))
        case "browser.scroll":
            command["operation"] = .string("scroll")
            command["ref"] = call.arguments["ref"]
            let pixels = try call.integer("pixels", default: 650)
            command["pixels"] = .number(Double(max(-10_000, min(10_000, pixels))))
        case "browser.fill", "browser.type", "browser.click":
            let click = call.name == "browser.click"
            command["operation"] = .string("preview")
            command["click"] = .bool(click)
            if call.name == "browser.fill" {
                guard let fields = call.arguments["fields"]?.asArray, (1...20).contains(fields.count),
                      fields.allSatisfy({ $0.asObject?["ref"]?.asString != nil && $0.asObject?["value"]?.asString != nil })
                else { throw LocalToolError.invalid }
                command["fields"] = .array(fields)
            } else {
                let text: String
                if click { text = "" }
                else if let value = call.arguments["text"]?.asString { text = value }
                else { throw LocalToolError.invalid }
                command["fields"] = .array([.object(["ref": .string(try call.string("ref")), "value": .string(text)])])
            }
            let preview = try await evaluate(command, url: expectedURL)
            guard let detail = preview.asObject?["review"]?.asString else { throw LocalToolError.invalidResponse }
            let approval = LocalApproval(
                click ? "Activate on \(origin)?" : "Fill on \(origin)?",
                click
                    ? detail + "\n\nThis action can submit the form or change your account. Review the page before continuing."
                    : detail + "\n\nSites may receive or save data as it’s entered. Sloppy won’t press Submit during this step.",
                action: click ? "Activate once" : "Fill fields"
            )
            guard await approve(approval) else {
                _ = try? await evaluate(["token": token, "operation": .string("cancel")], url: expectedURL)
                throw LocalToolError.denied
            }
            command = ["token": token, "operation": .string("apply")]
        default: throw LocalToolError.unavailable
        }
        return try await evaluate(command, url: expectedURL)
    }
}
