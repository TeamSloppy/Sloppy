#if os(iOS)
import SafariServices
import SwiftUI
import SloppyLocalAgent

struct LocalSettingsView: View {
    @Bindable var model: LocalWorkspaceModel
    let onConnect: () -> Void
    let onBrowse: () -> Void
    @Environment(RootShellViewModel.self) private var root
    @Environment(\.dismiss) private var dismiss
    @State private var signingOut = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if model.planStatus?.connected == true {
                        LabeledContent("ChatGPT", value: model.planStatus?.email ?? "Connected")
                        Picker("Model", selection: Binding(get: { model.modelID }, set: model.chooseModel)) {
                            ForEach(model.planStatus?.models ?? []) { item in
                                Text(item.title).tag(item.id)
                            }
                        }
                        Link("Manage usage", destination: LocalPlanConnection.usageURL)
                        Button("Reconnect ChatGPT") { Task { await model.startLogin() } }
                        Button("Use another account") { Task { await model.startLogin(newAccount: true) } }
                        Button("Disconnect", role: .destructive) {
                            signingOut = true
                            Task {
                                await model.signOutOfPlan()
                                signingOut = false
                            }
                        }
                    } else {
                        Button("Continue with ChatGPT") { Task { await model.startLogin() } }
                            .accessibilityIdentifier("local-plan-login")
                        if model.authenticating { ProgressView() }
                    }
                } header: {
                    Text("ChatGPT plan")
                } footer: {
                    Text("Eligible requests use your ChatGPT plan or credits. Sloppy sends your message, conversation context and selected memories directly to OpenAI. Your ChatGPT credentials stay on this device.")
                }
                .disabled(model.working || model.authenticating || signingOut)

                Section("Agent") {
                    if let profile = model.profile {
                        NavigationLink("Memory") {
                            LocalMemoryContent(model: model, agentID: profile.id)
                        }
                    }
                    NavigationLink("Sloppy sync") { LocalSyncContent(model: model) }
                    if model.sync != nil { LocalSyncIndicator(model: model) }
                    if root.hasConfiguredInstance {
                        NavigationLink("Copy from Sloppy Core") {
                            CoreMemoryTransferView(model: model, endpoint: root.settings.activeInstanceEndpoint)
                        }
                    }
                }

                Section {
                    Button("Connect to a server", systemImage: "server.rack") { dismiss(); onConnect() }
                    Button("Use as a browser", systemImage: "globe") { dismiss(); onBrowse() }
                } footer: {
                    Text("Switching modes keeps local chats on this device. You can return from Connection settings.")
                }
                .disabled(model.working)
                if let error = model.error {
                    Section {
                        Text(error).foregroundStyle(.secondary)
                        Button("Dismiss") { model.error = nil }
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(item: $model.login) { attempt in
                PlanBrowser(url: attempt.url)
                    .ignoresSafeArea()
                    .task { await model.track(attempt) }
            }
            .alert("Using your ChatGPT plan", isPresented: $model.showPlanNotice) {
                Button("Continue") { UserDefaults.standard.set(true, forKey: "local.chat.plan-notice") }
            } message: {
                Text("Eligible requests use your ChatGPT plan. You can manage usage and limits in ChatGPT settings.")
            }
        }
    }
}

/// Safari owns the web content and cookies. The system browser sheet keeps the app active
/// while OpenAI returns the authorization code to the temporary local callback.
private struct PlanBrowser: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
#endif
