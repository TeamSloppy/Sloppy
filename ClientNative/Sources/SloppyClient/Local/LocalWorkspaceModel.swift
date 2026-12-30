#if os(iOS)
import Foundation
import Observation
import SloppyClientCore
import SloppyLocalAgent

@MainActor
@Observable
final class LocalWorkspaceModel {
    let console = ConsoleAccountClient.shared
    let plan = LocalPlanConnection()
    var planStatus: LocalPlanStatus?
    var modelID = ""
    var login: LocalPlanLogin?
    var authenticating = false
    var showPlanNotice = false

    var library: LocalLibrary?
    var catalog = LocalCatalog()
    var selectedID: UUID?
    var profile: LocalProfile? { catalog.profiles.first { $0.id == selectedID } }
    var conversations: [LocalConversation] = []
    var chat: LocalConversation?
    var messages: [LocalMessage] = []
    var draft = ""
    var outgoing: String?
    var response = ""
    var working = false
    var error: String?
    var turnError: String?
    var sheet: LocalSheet?
    var showsDetail = false
    let browser = LocalBrowserSession()
    let approvals = LocalApprovalQueue()
    var permissions = LocalToolPermissions()
    var selectedSkill: String?
    var activities: [LocalToolActivity] = []
    var skills: [LocalSkill] {
        guard let selectedID else { return [] }
        return LocalSkill.available(in: catalog, for: selectedID)
    }
    var sync: LocalSync?
    var syncMessage: String?
    var syncing = false
    var paused = UserDefaults.standard.bool(forKey: "local.memory.paused") {
        didSet { UserDefaults.standard.set(paused, forKey: "local.memory.paused") }
    }

    @ObservationIgnored private var submission: Task<Void, Never>?
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var draftTask: Task<Void, Never>?
    @ObservationIgnored private var selection = UUID()
    var canSend: Bool { planStatus?.connected == true && profile != nil && !modelID.isEmpty && !working }

    func start() async {
        guard library == nil else { return }
        await refreshPlan()
        do {
            try await openLibrary(accountID: await console.memoryOwner)
        } catch {
            self.error = error.localizedDescription
        }
    }

    func openLibrary(accountID: UUID?) async throws {
        guard !working else { throw LocalFailure.busy }
        let next = try LocalLibrary(accountID: accountID)
        if accountID == nil, try await next.catalog().profiles.isEmpty {
            try await next.save(LocalProfile(name: "Sloppy"))
        }
        let newSync = try accountID == nil ? nil : makeSync(for: next)
        try await activate(next, sync: newSync)
    }

    func activate(_ next: LocalLibrary, sync: LocalSync?) async throws {
        let catalog = try await next.catalog()
        syncTask?.cancel()
        syncTask = nil
        syncing = false
        syncMessage = nil
        persistDraft()
        library = next
        self.sync = sync
        self.catalog = catalog
        draft = ""
        selectedID = nil
        chat = nil
        conversations = []
        messages = []
        await select(catalog.profiles.first?.id)
        requestSync()
    }

    func reload() async throws {
        guard let current = library else { return }
        let next = try await current.catalog()
        guard library === current else { return }
        catalog = next
        if profile == nil, let first = next.profiles.first { await select(first.id) }
    }

    func select(_ id: UUID?, conversation: LocalConversation? = nil) async {
        guard !working, let current = library else { return }
        let token = UUID()
        selection = token
        persistDraft()
        browser.reset()
        activities = []
        selectedSkill = nil
        selectedID = id
        chat = conversation
        draft = ""
        turnError = nil
        messages = []
        guard let id else { conversations = []; return }
        permissions = LocalToolPermissions.load(agent: id, account: current.accountID)
        do {
            let saved = try await current.draft(for: id, chat: conversation)
            guard token == selection, current === library else { return }
            if draft.isEmpty { draft = saved }
            let list = try await current.conversations(for: id)
            guard token == selection, current === library else { return }
            conversations = list
            if let conversation {
                let history = try await current.messages(in: conversation)
                guard token == selection, current === library else { return }
                messages = history
            }
        } catch { self.error = error.localizedDescription }
    }

    func editDraft(_ value: String) {
        draft = value
        persistDraft(debounce: true)
    }

    func persistDraft(debounce: Bool = false) {
        guard let library, let selectedID else { return }
        draftTask?.cancel()
        draftTask = Task { [draft, chat] in
            do {
                if debounce { try await Task.sleep(for: .milliseconds(300)) }
                try Task.checkCancellation()
                try await library.setDraft(draft, for: selectedID, chat: chat)
            } catch is CancellationError {
            } catch { self.error = error.localizedDescription }
        }
    }

    func save(_ item: LocalItem) async throws {
        guard let library else { throw LocalFailure.storage }
        switch item {
        case .profile(let profile):
            try await library.save(profile)
            try await reload()
            if selectedID != profile.id { await select(profile.id) }
        case .note(let note):
            try await library.save(note)
            try await reload()
        case .skill(let skill):
            try await library.install(skill)
            try await reload()
        }
        requestSync()
    }

    func forget(_ note: LocalNote) async {
        do {
            try await library?.forget(note.id)
            try await reload()
            requestSync()
        } catch { self.error = error.localizedDescription }
    }

    func delete(_ conversation: LocalConversation) async {
        guard !working else { return }
        do {
            try await library?.delete(conversation)
            conversations.removeAll { $0.id == conversation.id }
            if chat?.id == conversation.id {
                draft = ""
                await select(selectedID)
            }
        } catch { self.error = error.localizedDescription }
    }

    func submit(retry: Bool = false) {
        guard canSend, let profile, let library else { return }
        let content = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard retry ? messages.last?.isUser == true : !content.isEmpty else { return }
        if !retry {
            draftTask?.cancel()
            draft = ""
            outgoing = content
        }
        turnError = nil
        response = ""
        working = true
        activities = []
        browser.beginTurn()
        let environment = toolEnvironment()
        let model = modelID
        let draftChat = chat
        submission = Task {
            defer {
                working = false
                outgoing = nil
                response = ""
                submission = nil
            }
            do {
                await checkForUpdatesBeforeTurn()
                try Task.checkCancellation()
                if chat == nil { chat = try await library.newConversation(for: profile.id) }
                guard let chat else { throw LocalFailure.missingChat }
                try await library.send(retry ? nil : content, in: chat, modelID: model, connection: plan,
                                       environment: environment) { [weak self] text in
                    await self?.receive(text)
                }
                selectedSkill = nil
            } catch {
                if !Task.isCancelled { turnError = error.localizedDescription }
            }
            do {
                if let chat { messages = try await library.messages(in: chat) }
                if !retry {
                    if messages.last?.isUser != true, response.isEmpty, draft.isEmpty,
                       (turnError != nil || Task.isCancelled) {
                        draft = content
                    }
                    if draftChat == nil, chat != nil {
                        try await library.setDraft("", for: profile.id, chat: nil)
                    }
                    persistDraft()
                }
                conversations = try await library.conversations(for: profile.id)
            } catch { self.error = error.localizedDescription }
        }
    }

    private func receive(_ text: String) {
        guard !Task.isCancelled, working else { return }
        response = text
    }

    func stop() {
        submission?.cancel()
        approvals.resolve(false)
    }

    func close() {
        persistDraft()
        stop()
        syncTask?.cancel()
        if let login { Task { await plan.cancel(login) } }
    }

    func refreshPlan() async {
        let status = await plan.status()
        planStatus = status
        let saved = UserDefaults.standard.string(forKey: "local.chat.model")
        if !status.models.contains(where: { $0.id == modelID }) {
            modelID = status.models.first { $0.id == saved }?.id ?? status.models.first?.id ?? ""
        }
    }

    func chooseModel(_ id: String) {
        modelID = id
        UserDefaults.standard.set(id, forKey: "local.chat.model")
    }

    func startLogin(newAccount: Bool = false) async {
        guard !working, !authenticating else { return }
        authenticating = true
        defer { authenticating = false }
        do {
            login = try await plan.signIn(newAccount: newAccount)
        } catch { self.error = error.localizedDescription }
    }

    func track(_ attempt: LocalPlanLogin) async {
        defer { Task { await plan.cancel(attempt) } }
        while !Task.isCancelled {
            let status = await plan.status()
            guard status.waiting else {
                await refreshPlan()
                login = nil
                if let message = status.message {
                    error = message
                } else if status.connected && !UserDefaults.standard.bool(forKey: "local.chat.plan-notice") {
                    showPlanNotice = true
                }
                return
            }
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
        }
    }

    func signOutOfPlan() async {
        do {
            try await plan.signOut()
            await refreshPlan()
            error = planStatus?.message
        } catch { self.error = error.localizedDescription }
    }

    func makeSync(for library: LocalLibrary) throws -> LocalSync {
        try LocalSync(library: library) { [console] request, signature in
            do {
                return try await console.syncMemory(request, vaultSignature: signature)
            } catch ConsoleAccountError.signInRequired {
                throw LocalFailure.denied
            } catch ConsoleAccountError.accessDenied {
                throw LocalFailure.denied
            } catch ConsoleMemoryAccessError.changed {
                throw LocalFailure.remoteReset
            } catch ConsoleMemoryAccessError.limited {
                throw LocalFailure.syncLimited
            } catch {
                throw LocalFailure.syncUnavailable
            }
        }
    }

    func requestSync() {
        guard !paused, let sync, let library, !syncing, catalog.attached else { return }
        syncing = true
        syncTask = Task {
            do {
                guard await console.memoryOwner == library.accountID else { throw LocalFailure.wrongAccount }
                try await sync.synchronize()
                if self.library === library { syncMessage = nil }
            } catch {
                if self.library === library, !Task.isCancelled {
                    syncMessage = error.localizedDescription
                    if let failure = error as? LocalFailure, [.remoteReset, .denied, .wrongAccount].contains(failure) {
                        paused = true
                    }
                }
            }
            guard self.library === library else { return }
            do { try await reload() } catch { self.error = error.localizedDescription }
            syncing = false
            syncTask = nil
        }
    }

    func pause(_ value: Bool) {
        paused = value
        if value { syncTask?.cancel() } else { requestSync() }
    }

    func syncWhileActive() async {
        while !Task.isCancelled {
            requestSync()
            do { try await Task.sleep(for: .seconds(7)) } catch { return }
        }
    }

    private func checkForUpdatesBeforeTurn() async {
        guard sync != nil, !paused else { return }
        requestSync()
        // A slow or offline Console must not prevent a direct request to ChatGPT.
        for _ in 0..<12 where syncing && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }
}

enum LocalSheet: Identifiable {
    case settings
    case tools
    case skills
    case files
    case profile(LocalProfile)
    case note(LocalNote)
    case memory(UUID)
    case sync

    var id: String {
        switch self {
        case .settings: "settings"
        case .tools: "tools"
        case .skills: "skills"
        case .files: "files"
        case .profile(let value): "profile-\(value.id)"
        case .note(let value): "note-\(value.id)"
        case .memory(let id): "memory-\(id)"
        case .sync: "sync"
        }
    }
}
#endif
