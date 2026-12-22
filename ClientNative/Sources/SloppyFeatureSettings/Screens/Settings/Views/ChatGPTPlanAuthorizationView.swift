import Foundation
import SwiftUI
import SloppyClientCore
import SloppyClientUI

struct ChatGPTPlanAuthorizationView: View {
    private enum Action: Hashable {
        case load, connect(newAccount: Bool), disconnect
    }

    let apiClient: SloppyAPIClient

    @Environment(\.openURL) private var openURL
    @State private var action: Action? = .load
    @State private var status: ChatGPTPlanConnectionStatus?
    @State private var authorizationURL: URL?
    @State private var error: String?

    private var connected: Bool { status?.models.isEmpty == false }

    var body: some View {
        SettingsSectionCard("ChatGPT plan") {
            VStack(alignment: .leading, spacing: 12) {
                Text(connected ? "Using ChatGPT plan for eligible models." : "Use your ChatGPT plan for eligible models in Sloppy.")
                    .foregroundStyle(.secondary)
                if let email = status?.email { Text(email).font(.caption) }
                HStack {
                    Button(connected ? "Reconnect ChatGPT" : "Continue with ChatGPT") {
                        action = .connect(newAccount: false)
                    }
                    .disabled(action != nil || status == nil)
                    if status?.email != nil {
                        Button("Use another account") { action = .connect(newAccount: true) }
                            .disabled(action != nil)
                    }
                    if connected {
                        Button("Disconnect", role: .destructive) { action = .disconnect }
                            .disabled(action != nil)
                    }
                    if let usageURL = status?.usageURL {
                        Link("Manage usage", destination: usageURL)
                    }
                }
                if let authorizationURL {
                    Link("Open sign-in page", destination: authorizationURL)
                }
                if let message = error ?? status?.message {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding()
        }
        .task(id: action) {
            guard let action else { return }
            await perform(action)
        }
    }

    @MainActor
    private func perform(_ action: Action) async {
        defer {
            authorizationURL = nil
            self.action = nil
        }
        error = nil
        do {
            switch action {
            case .load:
                status = try await apiClient.fetchChatGPTPlanStatus()
            case .disconnect:
                status = try await apiClient.disconnectChatGPTPlan()
            case .connect(let newAccount):
                let login = try await apiClient.startChatGPTPlanAuthorization(newAccount: newAccount)
                try Task.checkCancellation()
                guard login.authorizationURL.scheme == "https", login.authorizationURL.host == "auth.openai.com" else {
                    throw URLError(.badURL)
                }
                authorizationURL = login.authorizationURL
                openURL(login.authorizationURL)
                let clock = ContinuousClock()
                let deadline = clock.now.advanced(by: .seconds(login.expiresIn))
                while clock.now < deadline {
                    try await Task.sleep(for: .seconds(2))
                    let result = try await apiClient.fetchChatGPTPlanStatus()
                    try Task.checkCancellation()
                    status = result
                    if result.attemptID == login.id && result.phase != .waiting { return }
                }
                error = "ChatGPT sign-in timed out."
            }
        } catch is CancellationError {
            return
        } catch {
            self.error = error.localizedDescription
        }
    }
}
