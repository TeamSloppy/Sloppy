#if os(iOS)
import AuthenticationServices
import SwiftUI
import SloppyClientCore
import SloppyFeatureSettings
import SloppyLocalAgent

struct LocalSyncView: View {
    let model: LocalWorkspaceModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            LocalSyncContent(model: model)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

struct LocalSyncIndicator: View {
    let model: LocalWorkspaceModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let detail = model.syncMessage { Text(detail) }
            if !model.catalog.attached { Text("Only on this device") }
            else if model.paused { Text("Sync paused") }
            else if model.syncing { ProgressView("Syncing…").controlSize(.small) }
            else if let date = model.catalog.lastSync {
                Text("Last synced \(date.formatted(date: .abbreviated, time: .shortened))")
            }
            if model.catalog.pending > 0 { Text("Pending changes: \(model.catalog.pending)") }
            if !model.catalog.conflicts.isEmpty { Text("Conflicts: \(model.catalog.conflicts.count)") }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
    }
}

struct LocalSyncContent: View {
    let model: LocalWorkspaceModel
    @State private var email: String?
    @State private var signedIn = false
    @State private var setup: LocalSyncSetup?
    @State private var candidate: LocalLibrary?
    @State private var candidateSync: LocalSync?
    @State private var code = ""
    @State private var recovery: RecoveryCode?
    @State private var selected = Set<UUID>()
    @State private var busy = false
    @State private var error: String?
    @State private var confirmation: Removal?
    @State private var otherProfiles: [LocalProfile] = []

    private struct RecoveryCode: Identifiable {
        let value: String
        let id = UUID()
    }

    private enum Removal: String, Identifiable {
        case local = "Remove synced data from this device"
        case remote = "Delete cloud copy"
        case signOut = "Sign out of Sloppy"
        var id: String { rawValue }
    }

    var body: some View {
        Form {
            Section {
                if let email { LabeledContent("Account", value: email) }
                if !signedIn {
                    Button("Sign in to Sloppy") {
                        perform {
                            try await ConsoleAccountSignIn.authenticate()
                            signedIn = true
                            try await prepare()
                        }
                    }
                    .accessibilityIdentifier("local-console-login")
                } else if model.sync == nil, setup == nil {
                    Button("Set up sync") { perform { try await prepare() } }
                }
            } header: {
                Text("Sloppy account")
            } footer: {
                Text("Profiles, memories and personal skills are encrypted on this device before syncing. Chats, agent files, permissions and ChatGPT sign-in stay here. Each new device needs your recovery code.")
            }
            if model.sync != nil {
                active
            } else if let setup {
                enrollment(setup)
            }
            if busy { ProgressView("Please wait…") }
            if let error { Section { Text(error).foregroundStyle(.red) } }
            if signedIn {
                Section {
                    Button("Sign out of Sloppy", role: .destructive) { confirmation = .signOut }
                }
            }
        }
        .navigationTitle("Sloppy sync")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(busy || model.working)
        .task {
            signedIn = await model.console.isSignedIn()
            selected = Set([model.selectedID].compactMap { $0 })
            if model.sync != nil {
                try? await refreshLocalProfiles()
                email = try? await model.console.snapshot().account.email
            }
        }
        .sheet(item: $recovery) { item in RecoveryView(code: item.value) }
        .confirmationDialog(confirmation?.rawValue ?? "Confirm", isPresented: Binding(
            get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
        ), presenting: confirmation) { action in
            Button(action.rawValue, role: .destructive) { perform { try await remove(action) } }
        } message: { action in
            switch action {
            case .local: Text("This removes synced profiles, memories, their local chats and any pending edits here. The cloud copy remains.")
            case .remote: Text("This removes the encrypted cloud copy for all devices. Existing device copies remain local. You’ll need a new recovery code to start syncing again.")
            case .signOut: Text("Other Sloppy connections on this device also sign out. Pending edits stay on this device until you reconnect.")
            }
        }
    }

    @ViewBuilder private var active: some View {
        Section("Status") {
            LocalSyncIndicator(model: model)
            if model.catalog.attached {
                Toggle("Sync automatically", isOn: Binding(get: { !model.paused }, set: { model.pause(!$0) }))
                Button("Sync now") { model.pause(false) }.disabled(model.syncing)
                Button("Show recovery code") {
                    perform {
                        if let sync = model.sync { recovery = .init(value: try await sync.recoveryCode()) }
                    }
                }
            } else {
                Button("Create new encrypted copy from this device") {
                    perform {
                        guard let sync = model.sync else { return }
                        try await sync.create()
                        recovery = .init(value: try await sync.recoveryCode())
                        try await model.reload()
                        model.pause(false)
                    }
                }
            }
        }
        if !otherProfiles.isEmpty {
            Section {
                ForEach(otherProfiles) { profile in
                    Button("Copy \(profile.name) to Sloppy") {
                        perform {
                            try await model.library?.copyFromDevice(LocalLibrary(), agentID: profile.id)
                            try await model.reload()
                            try await refreshLocalProfiles()
                            model.requestSync()
                        }
                    }
                }
            } header: { Text("Other agents on this device") }
            footer: { Text("The profile, saved memories and personal skills are copied. The original stays in your device library.") }
        }
        ForEach(model.catalog.conflicts) { conflict in
            Section("Conflicting edits") {
                Text(conflict.local.description)
                Button("Use my edit") { resolve(conflict, local: true) }
                Text(conflict.remote.description)
                Button("Use synced edit") { resolve(conflict, local: false) }
            }
        }
        Section {
            Button("Switch to device library") {
                perform {
                    try await model.console.selectMemoryOwner(nil)
                    try await model.openLibrary(accountID: nil)
                    resetSetup()
                }
            }
            Button("Remove synced data from this device", role: .destructive) { confirmation = .local }
            if model.catalog.attached {
                Button("Delete cloud copy", role: .destructive) { confirmation = .remote }
            }
        }
        .disabled(model.syncing)
    }

    @ViewBuilder private func enrollment(_ state: LocalSyncSetup) -> some View {
        if state == .create {
            Section {
                ForEach(model.catalog.profiles) { profile in
                    Toggle(profile.name, isOn: Binding(get: { selected.contains(profile.id) }, set: {
                        if $0 { selected.insert(profile.id) } else { selected.remove(profile.id) }
                    }))
                }
            } header: { Text("Copy to your Sloppy account") }
            footer: { Text("You keep the original agents and chats in your device library.") }
        }
        Section {
            if state == .needsCode {
                SecureField("Recovery code", text: $code)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
            }
            Button(state == .create ? "Create encrypted library" : "Connect this device") {
                perform { try await enable(state) }
            }
            .disabled(state == .needsCode && code.isEmpty)
        } footer: {
            if state == .needsCode {
                Text("Open Sloppy sync on a connected device and choose Show recovery code.")
            } else if state == .create {
                Text("Save the recovery code shown next. Sloppy cannot recover it for you.")
            }
        }
    }

    private func prepare() async throws {
        let account = try await model.console.snapshot().account
        email = account.email
        let library = try LocalLibrary(accountID: account.id)
        let sync = try model.makeSync(for: library)
        candidate = library
        candidateSync = sync
        setup = try await sync.setup()
    }

    private func enable(_ state: LocalSyncSetup) async throws {
        guard let candidate, let candidateSync else { throw LocalFailure.syncUnavailable }
        if state == .create {
            try await candidateSync.create()
            recovery = .init(value: try await candidateSync.recoveryCode())
            if let original = model.library {
                let existing = Set(try await candidate.catalog().profiles.map(\.id))
                for id in selected.subtracting(existing) {
                    try await candidate.copyFromDevice(original, agentID: id)
                }
            }
        } else {
            try await candidateSync.connect(code: state == .needsCode ? code : nil)
        }
        try await model.console.selectMemoryOwner(candidate.accountID)
        model.pause(false)
        try await model.activate(candidate, sync: candidateSync)
        try await refreshLocalProfiles()
        resetSetup()
    }

    private func refreshLocalProfiles() async throws {
        let copied = Set(model.catalog.profiles.map(\.id))
        otherProfiles = try await LocalLibrary().catalog().profiles.filter { !copied.contains($0.id) }
    }

    private func resetSetup() {
        setup = nil
        candidate = nil
        candidateSync = nil
        code = ""
    }

    private func resolve(_ conflict: LocalConflict, local: Bool) {
        perform {
            try await model.library?.resolve(conflict, useLocal: local)
            try await model.reload()
            model.requestSync()
        }
    }

    private func remove(_ action: Removal) async throws {
        switch action {
        case .signOut:
            model.pause(true)
            try await model.console.signOut()
            email = nil
            signedIn = false
        case .local:
            try await model.sync?.removeDeviceCopy()
            try await model.console.selectMemoryOwner(nil)
        case .remote:
            try await model.sync?.eraseCloudCopy()
            model.pause(true)
            model.syncMessage = nil
            try await model.reload()
        }
        if action != .remote { try await model.openLibrary(accountID: nil) }
        resetSetup()
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do { try await action() }
            catch {
                if (error as? ASWebAuthenticationSessionError)?.code != .canceledLogin {
                    self.error = error.localizedDescription
                }
            }
        }
    }
}

private struct RecoveryView: View {
    let code: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var copied = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if phase == .active {
                        Text(code).font(.body.monospaced()).privacySensitive()
                        Button(copied ? "Copied" : "Copy for 60 seconds") {
                            UIPasteboard.general.setItems(
                                [["public.utf8-plain-text": code]],
                                options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(60)]
                            )
                            copied = true
                        }
                    }
                } footer: {
                    Text("Save this code in a password manager. Anyone with the code and access to your Sloppy account can read your synced memory.")
                }
            }
            .navigationTitle("Recovery code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
#endif
