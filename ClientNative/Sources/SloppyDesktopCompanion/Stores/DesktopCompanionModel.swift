import Foundation
import AppKit
import Observation
import CryptoKit
import SloppyClientCore

@Observable
@MainActor
final class DesktopCompanionModel {
    private(set) var coreAddress: String
    var agents: [APIAgentRecord] = []
    var selectedAgentID: String
    var messages: [ChatMessage] = []
    var draft = ""
    var context: DesktopPointerContext?
    var image: DesktopImageCapture?
    var error: String?
    var shortcutError: String?
    var isConnecting = false
    var isSending = false
    var isStopping = false
    var isWorking = false
    var isRecording = false
    var isTranscribing = false
    var isConnected = false
    var audioLevel: Double = 0
    var status = "Connecting to Sloppy desktop…"
    var expanded = false
    var chatPresentationID = UUID()
    var responsePresentationID = UUID()
    var panelVisible = true
    var showHistory = false
    private(set) var responseDismissed = false
    var composerPanelHeight: CGFloat = 44
    var responsePanelHeight: CGFloat = 56
    var lastSubmittedPrompt: String?
    var selectedAction: DesktopPointerAction?
    var pendingInput: ChatPlanInputRequest?
    var pendingApproval: PendingToolApprovalRecord?
    var inputAnswers: [String: String] = [:]
    var selectedInputOptions: [String: String] = [:]
    var shortcutMode: DesktopPointerShortcutMode
    var optionKeyCode: Int
    var rightCommandEnabled: Bool
    var magicPointerEnabled: Bool
    var voiceRepliesEnabled: Bool
    var voiceLocaleIdentifier: String
    var magicPointer: MagicPointerConversationController?
    var onPanelChanged: (() -> Void)?
    var onLayoutChanged: (() -> Void)?
    var onYieldInputFocus: (() -> Void)?
    var onDesktopOpened: (() -> Void)?
    var onMessageSubmitted: (() -> Void)?
    var onWillSubmit: (() -> Void)?
    var onActionRingRequested: (() -> Void)?
    var onLiveRequested: (() -> Void)?
    var onLiveSettingsRequested: (() -> Void)?
    var onLiveTarget: ((CGPoint) -> Void)?
    let liveVoice = LiveVoiceSession()
    let liveSetup: LiveSetup
    let liveModels: LiveModelPreferences
    @ObservationIgnored private var liveCatalogTask: Task<Void, Never>?
    private(set) var offersLiveSetup = false
    private let liveRouter = LiveAppRouter()
    private var liveLocalAnswer: String?
    @ObservationIgnored private let liveWindowKeyboard: LiveWindowKeyboard
    var liveWindow: LiveWindow? {
        didSet {
            lastLiveFrame = nil
            liveLocalAnswer = nil
            liveWindowGeneration = UUID()
            // A pending utterance must never be attached to a different window.
            if liveVisible && liveVoice.enabled {
                liveVoice.mute()
                startLiveMicrophone()
            }
        }
    }
    private var lastLiveFrame: LiveFrame?
    private var liveWindowGeneration = UUID()
    private var resumeAfterInput = false
    var liveSendMode: LiveSendMode {
        didSet { defaults.set(liveSendMode.rawValue, forKey: "companion.live-send-mode") }
    }
    var liveSpeechPreference: LiveSpeechPreference {
        didSet {
            defaults.set(liveSpeechPreference.rawValue, forKey: "companion.live-speech-engine")
            defaults.set(liveSpeechPreference == .core, forKey: "companion.live-core-transcription")
        }
    }
    private(set) var liveSpeechEngine: LiveSpeechEngine = .apple
    private var listenWhenConnected = false
    var liveFocusID = UUID()
    private(set) var liveVisible = false
    private var liveBaseline: Set<String> = []
    private var sentFromLive = false
    let capture = DesktopContextCapture()

    @ObservationIgnored private var client: SloppyAPIClient?
    @ObservationIgnored private var computer: DesktopComputerConnection?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var meterTask: Task<Void, Never>?
    @ObservationIgnored private let recorder = DictationRecorder()
    @ObservationIgnored private let magicRecorder = DictationRecorder()
    @ObservationIgnored private let speechPlayer = MagicPointerSpeechPlayer()
    @ObservationIgnored private var voiceResponseBaseline: Set<String> = []
    private var responseBaseline: Set<String> = []
    @ObservationIgnored private var computerError: String?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let deviceID: String
    @ObservationIgnored private var sessionID: String?
    private(set) var connectedAgentID = ""
    @ObservationIgnored private var configurationID = UUID()
    @ObservationIgnored private var captureID = UUID()
    @ObservationIgnored private var workID = UUID()

    init(defaults: UserDefaults = .standard, liveSetup: LiveSetup? = nil,
         liveWindowKeyboard: LiveWindowKeyboard? = nil) {
        self.liveSetup = liveSetup ?? LiveSetup()
        self.liveWindowKeyboard = liveWindowKeyboard ?? LiveWindowKeyboard()
        self.liveModels = LiveModelPreferences(defaults: defaults)
        self.defaults = defaults
        liveSendMode = defaults.string(forKey: "companion.live-send-mode")
            .flatMap(LiveSendMode.init(rawValue:)) ?? .conversational
        liveSpeechPreference = defaults.string(forKey: "companion.live-speech-engine")
            .flatMap(LiveSpeechPreference.init(rawValue:))
            ?? (defaults.bool(forKey: "companion.live-core-transcription") ? .core : .automatic)
        coreAddress = (try? DesktopLocalSloppyConfiguration.load())?.baseURL.absoluteString ?? "No local instance selected"
        selectedAgentID = defaults.string(forKey: "companion.agent-id") ?? ""
        shortcutMode = defaults.string(forKey: "companion.shortcut-mode").flatMap(DesktopPointerShortcutMode.init(rawValue:)) ?? .optionSpace
        optionKeyCode = defaults.object(forKey: "companion.option-key") as? Int ?? 61
        rightCommandEnabled = defaults.object(forKey: "companion.right-command") as? Bool ?? true
        magicPointerEnabled = defaults.object(forKey: "companion.magic-pointer") as? Bool ?? true
        voiceRepliesEnabled = defaults.object(forKey: "companion.voice-replies") as? Bool ?? true
        voiceLocaleIdentifier = defaults.string(forKey: "companion.voice-locale") ?? "ru-RU"
        deviceID = defaults.string(forKey: "companion.device-id") ?? UUID().uuidString
        defaults.set(deviceID, forKey: "companion.device-id")
    }

    var orbActivity: DesktopOrbView.Activity {
        if magicPointer?.state == .listening { return .listening }
        if isRecording { return .listening }
        if error != nil || pendingInput != nil || pendingApproval != nil { return .attention }
        if isWorking || isSending || isTranscribing { return .working }
        return .idle
    }

    var canStop: Bool { isWorking || isSending || pendingInput != nil || pendingApproval != nil || magicPointer?.isBusy == true }

    var isBusyForUpdates: Bool { liveSetup.running || liveVoice.enabled || canStop || isStopping || isRecording || isTranscribing }

    func installLiveModels() {
        guard !liveSetup.running, !canStop, !isStopping else { return }
        listenWhenConnected = false
        liveVoice.mute()
        offersLiveSetup = liveVisible
        liveSetup.install { [weak self] in
            guard let self else { return }
            if self.computer?.supportsAppLaunch == true { self.liveRouter.start() }
        }
    }

    func skipLiveSetup() {
        offersLiveSetup = false
        defaults.set(true, forKey: "companion.live-setup-skipped")
    }

    var needsLiveModel: Bool {
        liveVisible && isConnected && !liveModels.ready && !ProcessInfo.processInfo.arguments.contains("--preview")
    }

    func refreshLiveModels() {
        guard isConnected, let client, !liveModels.loading, !liveVoice.enabled else { return }
        let generation = configurationID
        liveModels.beginLoading()
        liveCatalogTask = Task { [weak self] in
            do {
                let catalog = try await client.fetchAvailableModels()
                guard let self, self.configurationID == generation, !Task.isCancelled else { return }
                self.liveModels.apply(catalog)
                if self.listenWhenConnected {
                    self.listenWhenConnected = false
                    if self.liveVisible && self.liveModels.ready { self.startLiveMicrophone() }
                }
            } catch {
                guard let self, self.configurationID == generation, !Task.isCancelled else { return }
                self.listenWhenConnected = false
                self.liveModels.failed(error)
            }
        }
    }

    func confirmLiveModel(startListening: Bool) {
        guard !liveVoice.enabled, liveModels.save() else { return }
        if startListening && !offersLiveSetup { startLiveMicrophone() }
    }

    var liveAnswer: String? {
        guard liveVisible else { return nil }
        if let liveLocalAnswer { return liveLocalAnswer }
        return messages.last {
            $0.role == .assistant && !liveBaseline.contains($0.id)
                && !$0.textContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }?.textContent
    }

    func toggleLiveMicrophone() {
        if liveVoice.enabled {
            liveVoice.mute()
        } else {
            offersLiveSetup = false
            startLiveMicrophone()
        }
    }

    func startLiveMicrophone() {
        guard !liveSetup.running, !offersLiveSetup || liveSetup.ready else { return }
        guard liveVisible, !liveVoice.enabled, !isStopping, pendingApproval == nil, pendingInput == nil,
              !ProcessInfo.processInfo.arguments.contains("--preview") else { return }
        guard isConnected, let client, let sessionID else {
            listenWhenConnected = true
            return
        }
        if liveModels.loading { listenWhenConnected = true; return }
        guard liveModels.ready else { return }
        offersLiveSetup = false
        let target = configurationID
        let agent = connectedAgentID
        let microphone = LiveMicrophone()
        let locale = voiceLocaleIdentifier
        let engine = liveSpeechPreference.engine(whisper: LiveLocalWhisper.installed())
        liveSpeechEngine = engine
        let whisper: LiveLocalWhisper.Session?
        if case .whisper(let installed) = engine {
            whisper = .init(engine: installed, locale: locale)
        } else {
            whisper = nil
        }
        if computer?.supportsAppLaunch == true { liveRouter.start() }
        liveVoice.start(.init(
            open: {
                try await microphone.open {
                    if engine == .apple { try await LiveSpeechTranscriber.prepare(locale: locale) }
                }
            },
            close: { microphone.close(); whisper?.stop() },
            transcribe: { samples, rate in
                switch engine {
                case .whisper:
                    guard let whisper else { throw LiveSpeechIssue.whisper }
                    return try await whisper.transcribe(samples, rate: rate)
                case .apple:
                    return try await LiveSpeechTranscriber.local(samples, rate: rate, locale: locale)
                case .core:
                    break
                }
                let data = LiveSpeechTranscriber.wave(samples, rate: rate)
                return try await client.transcribeVoice(.init(audioBase64: data.base64EncodedString(),
                                                              mimeType: "audio/wav",
                                                              language: Locale(identifier: locale).language.languageCode?.identifier)).text
            },
            submit: { [weak self] text in
                guard let self, self.configurationID == target, self.sessionID == sessionID,
                      self.connectedAgentID == agent else { throw LiveSpeechError.unavailable }
                try await self.submitLiveSpeech(text)
            },
            allowLocalPreview: engine.canPreviewLocally,
            prepareRecognition: { whisper?.prepare() },
            sendMode: liveSendMode
        ))
    }

    func submitLiveSpeech(_ text: String) async throws {
        try Task.checkCancellation()
        guard liveVisible, !isStopping, pendingInput == nil, pendingApproval == nil else {
            throw LiveSpeechError.unavailable
        }
        if let window = liveWindow, let arrows = LiveArrowCommand.parse(text, locale: voiceLocaleIdentifier) {
            liveLocalAnswer = nil
            do {
                try liveWindowKeyboard.press(arrows, in: window)
                error = nil
                liveLocalAnswer = "Pressed " + arrows.map(\.symbol).joined(separator: " ")
            } catch {
                self.error = error.localizedDescription
            }
            return
        }
        // Serialize HTTP submissions, not agent runs. Core can steer a running
        // turn through the same message endpoint used by the desktop chat.
        while isSending { try await Task.sleep(for: .milliseconds(40)) }
        try Task.checkCancellation()
        guard liveVisible, isConnected, !isStopping, pendingInput == nil, pendingApproval == nil,
              let client, let sessionID else { throw LiveSpeechError.unavailable }
        isSending = true
        sentFromLive = true
        let generation = workID
        let agent = connectedAgentID
        defer { isSending = false }
        onWillSubmit?()
        liveLocalAnswer = nil
        try await bindComputer()
        try Task.checkCancellation()
        guard generation == workID, liveVisible, pendingInput == nil, pendingApproval == nil else {
            throw LiveSpeechError.unavailable
        }
        if liveWindow == nil, !isWorking, let computer, computer.supportsAppLaunch,
           let bundleID = await liveRouter.launchID(for: text, locale: voiceLocaleIdentifier) {
            try Task.checkCancellation()
            guard generation == workID, liveVisible, pendingInput == nil, pendingApproval == nil,
                  !isWorking, liveWindow == nil else { throw LiveSpeechError.unavailable }
            // After dispatch a failure may mean an acknowledgement was lost.
            // Do not run the same request a second time via the full agent.
            let name = try await computer.launchApplication(bundleID: bundleID)
            guard generation == workID, liveVisible, !Task.isCancelled else { return }
            liveLocalAnswer = "Opened " + name
            lastSubmittedPrompt = text
            error = nil
            status = "Done"
            return
        }
        try Task.checkCancellation()
        guard generation == workID, liveVisible, pendingInput == nil, pendingApproval == nil else {
            throw LiveSpeechError.unavailable
        }
        var attachments: [ChatAttachmentUpload] = []
        let sharing = liveWindowGeneration
        var sentFrame: LiveFrame?
        if let window = liveWindow {
            let frame = try await capture.captureLiveWindow(window)
            try Task.checkCancellation()
            guard sharing == liveWindowGeneration, generation == workID, liveVisible,
                  pendingInput == nil, pendingApproval == nil else { throw LiveSpeechError.unavailable }
            let key = LiveFrame(window: window, image: frame)
            if lastLiveFrame != key {
                attachments = try LiveFrame.attachments(frame)
                sentFrame = key
            }
        }
        let baseline = Set(messages.map(\.id))
        guard let route = liveModels.route(forLive: true) else { throw LiveSpeechError.unavailable }
        try await route.submit(using: client, agentID: agent, sessionID: sessionID, content: text,
                               attachments: attachments, clientMessageID: UUID().uuidString)
        guard generation == workID else {
            try? await client.interruptAgentSession(agentId: agent, sessionId: sessionID,
                                                    requestedBy: "desktop-live", reason: "Live stopped")
            return
        }
        guard liveVisible, !Task.isCancelled else { return }
        if sharing == liveWindowGeneration, let sentFrame { lastLiveFrame = sentFrame }
        // A spoken turn must not overwrite an unfinished typed draft.
        responseDismissed = false
        responseBaseline = baseline
        liveBaseline = baseline
        lastSubmittedPrompt = text
        isWorking = true
        status = "Agent is working"
        error = nil
    }

    func beginLive() {
        guard !liveVisible else { return }
        liveSetup.refresh()
        offersLiveSetup = liveSetup.running || (liveSpeechPreference == .automatic
            && !liveSetup.ready && !defaults.bool(forKey: "companion.live-setup-skipped")
            && !ProcessInfo.processInfo.arguments.contains("--preview"))
        if magicPointer?.isBusy == true { magicPointer?.cancel() }
        liveBaseline = Set(messages.map(\.id))
        liveVisible = true
        computer?.livePanelVisible = true
        refreshLiveModels()
    }

    func endLive(stop: Bool) {
        guard liveVisible else { return }
        liveVisible = false
        liveLocalAnswer = nil
        liveWindow = nil
        resumeAfterInput = false
        listenWhenConnected = false
        liveVoice.mute()
        computer?.livePanelVisible = false
        if stop && sentFromLive && canStop && !isStopping {
            let binding = revokeControl()
            Task { await self.finishStop(binding) }
        }
        sentFromLive = false
        if isRecording || isTranscribing {
            captureID = UUID()
            Task { await self.cancelRecording() }
        }
    }

    var responseText: String? {
        let latest = messages.last { !responseBaseline.contains($0.id) && $0.role != .system && !$0.textContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if isSending, !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return draft }
        if canStop {
            return lastSubmittedPrompt ?? messages.last(where: { $0.role == .user && !$0.textContent.isEmpty })?.textContent ?? latest?.textContent
        }
        return latest?.textContent ?? lastSubmittedPrompt
    }

    var showsResponseContent: Bool {
        (showHistory && !messages.isEmpty) || (!responseDismissed && (responseText != nil || canStop))
    }

    var showsResponsePanel: Bool {
        showsResponseContent || pendingInput != nil || pendingApproval != nil || image != nil || error != nil || shortcutError != nil
    }

    func dismissResponse() {
        responseDismissed = true
        showHistory = false
        onLayoutChanged?()
    }

    var panelLayout: DesktopCompanionLayout {
        .init(expanded: expanded, showsResponse: showsResponsePanel,
              composerHeight: composerPanelHeight, responseHeight: responsePanelHeight)
    }

    /// Restoring a chat keeps its history without presenting yesterday's completed answer.
    func resetResponsePresentation() {
        responseBaseline = Set(messages.map(\.id))
        liveBaseline = responseBaseline
        lastSubmittedPrompt = nil
        showHistory = false
        responseDismissed = false
    }

    private func reportComputerError(_ message: String?) {
        if let message { resumeAfterInput = false; liveVoice.mute(); error = message }
        else if error == computerError { error = nil }
        computerError = message
    }

    func didSubmitPrompt(_ prompt: String, baseline: Set<String>? = nil) {
        liveLocalAnswer = nil
        responseDismissed = false
        responseBaseline = baseline ?? Set(messages.map(\.id))
        liveBaseline = responseBaseline
        lastSubmittedPrompt = prompt
        image = nil
        isWorking = true
        status = "Agent is working"
        onMessageSubmitted?()
        // Collapsing the composer may commit its native field editor one last time.
        draft = ""
    }

    var composerAction: DesktopComposerAction {
        if isRecording { return .finishRecording }
        if isTranscribing { return .transcribing }
        return draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .record : .send
    }

    var canPerformComposerAction: Bool {
        if magicPointer?.isBusy == true { return false }
        return switch composerAction {
        case .record: !isSending && !isStopping && !isWorking
        case .finishRecording: true
        case .transcribing: false
        case .send: isConnected && !isSending && !isStopping && !isWorking && !needsLiveModel
        }
    }

    func performComposerAction() async {
        guard canPerformComposerAction else { return }
        switch composerAction {
        case .record: await startRecording()
        case .finishRecording: await finishRecording()
        case .transcribing: break
        case .send: await send()
        }
    }

    func saveShortcutPreferences() {
        defaults.set(shortcutMode.rawValue, forKey: "companion.shortcut-mode")
        defaults.set(optionKeyCode, forKey: "companion.option-key")
        defaults.set(rightCommandEnabled, forKey: "companion.right-command")
    }

    var sessionURL: URL? {
        guard let sessionID else { return nil }
        return DeepLink.session(agentId: connectedAgentID, sessionId: sessionID).url
    }

    func connect() async {
        guard !isConnecting, !canStop, !isStopping else { return }
        liveVoice.mute()
        liveRouter.stop()
        liveCatalogTask?.cancel()
        liveModels.reset()
        liveWindow = nil
        resumeAfterInput = false
        isConnecting = true
        defer { isConnecting = false }
        error = nil
        status = "Connecting to Sloppy desktop…"
        let generation = UUID()
        configurationID = generation
        resetResponsePresentation()
        await computer?.disconnect()
        refreshTask?.cancel()
        isConnected = false
        do {
            let configuration = try DesktopLocalSloppyConfiguration.load()
            let url = configuration.baseURL
            coreAddress = url.absoluteString
            // A fresh store reloads a sign-in made in the desktop app since the last attempt.
            // Both transports share this store so token refresh is coordinated within Companion.
            let authStore = AuthSessionStore()
            let client = SloppyAPIClient(baseURL: url, tlsFingerprint: configuration.tlsFingerprint,
                                        authSessionStore: authStore)
            let agents = try await client.fetchAgents()
            guard !agents.isEmpty else { throw CompanionError.noAgents }
            self.agents = agents
            if !agents.contains(where: { $0.id == selectedAgentID }) {
                selectedAgentID = agents.first(where: { $0.id == configuration.defaultAgentID })?.id
                    ?? agents.first(where: { $0.isSystem != true })?.id ?? agents[0].id
            }
            defaults.set(selectedAgentID, forKey: "companion.agent-id")
            saveShortcutPreferences()
            self.client = client
            connectedAgentID = selectedAgentID
            let auth = await authStore.session(for: url)
            let account = auth?.user?.id ?? auth.map {
                SHA256.hash(data: Data($0.accessToken.utf8)).map { String(format: "%02x", $0) }.joined()
            } ?? "local"
            let key = "companion.session." + url.absoluteString + "." + account + "." + selectedAgentID
            if let stored = defaults.string(forKey: key) {
                do {
                    let detail = try await client.fetchAgentSession(agentId: selectedAgentID, sessionId: stored)
                    sessionID = stored
                    apply(detail)
                } catch let apiError as APIError where apiError.statusCode == 404 {
                    sessionID = nil
                }
            } else { sessionID = nil }
            if sessionID == nil {
                let session = try await client.createAgentSession(agentId: selectedAgentID, title: "Desktop Companion")
                sessionID = session.id
                defaults.set(session.id, forKey: key)
                messages = []
            }
            guard configurationID == generation else { return }
            let computer = DesktopComputerConnection(baseURL: url, capture: capture,
                                                       tlsFingerprint: configuration.tlsFingerprint,
                                                       authSessionStore: authStore)
            resetResponsePresentation()
            computer.onError = { [weak self] message in self?.reportComputerError(message) }
            computer.onReconnected = { [weak self] in self?.reportComputerError(nil) }
            computer.livePanelVisible = liveVisible
            computer.agentPaletteID = agents.first { $0.id == connectedAgentID }?.pet?.visual?.paletteId
            computer.onLiveTarget = { [weak self] point in self?.onLiveTarget?(point) }
            computer.onAction = { [weak self] in
                self?.status = "Agent is controlling your computer"
                self?.onYieldInputFocus?()
            }
            self.computer = computer
            try await bindComputer()
            guard configurationID == generation, !Task.isCancelled else { return }
            // Only an explicitly installed model is loaded. Preparing its
            // static prompt does not require opening the microphone.
            if computer.supportsAppLaunch { liveRouter.start() }
            liveModels.reset(scope: key)
            isConnected = true
            status = "Ready"
            refreshLiveModels()
            refreshTask = Task { [weak self] in
                while !Task.isCancelled {
                    await self?.refresh()
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                }
            }
        } catch {
            if let apiError = error as? APIError, apiError.statusCode == 401 {
                self.error = CompanionError.desktopSignInRequired.localizedDescription
            } else { self.error = error.localizedDescription }
            status = "Disconnected"
        }
    }

    @discardableResult
    func openDesktop(preferSession: Bool = false,
                     openURL: (URL) -> Bool = { NSWorkspace.shared.open($0) }) -> Bool {
        guard let url = (preferSession ? sessionURL : nil) ?? DeepLink.open.url, openURL(url) else {
            error = "Open the Sloppy desktop app and sign in, then reconnect here."
            return false
        }
        onDesktopOpened?()
        return true
    }

    #if DEBUG
    func saveConnectionReport(to url: URL) throws {
        let report: [String: Any] = ["coreAddress": coreAddress, "isConnected": isConnected,
                                     "agentCount": agents.count, "status": status,
                                     "hasError": error != nil, "sessionURL": sessionURL?.absoluteString ?? ""]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: url, options: .atomic)
    }
    #endif

    private func bindComputer() async throws {
        guard let computer, let sessionID else { throw CompanionError.disconnected }
        if computer.binding == nil {
            try await computer.connect(.init(connectionId: UUID().uuidString, deviceId: deviceID,
                                             agentId: connectedAgentID, sessionId: sessionID))
        }
        if liveVisible { computer.screenPoint = NSEvent.mouseLocation }
        else if let context { computer.screenPoint = context.pointer }
    }

    func beginInvocation(context: DesktopPointerContext) {
        captureID = UUID()
        self.context = context
        image = nil
        computer?.screenPoint = context.pointer
    }

    func cancelContextCapture() { captureID = UUID() }

    func prepare(_ action: DesktopPointerAction) async {
        expanded = true
        error = nil
        onPanelChanged?()
        if action == .chat { return }
        let generation = captureID
        do {
            if action == .write || action == .voice {
                if let context {
                    let next = try await capture.capturePoint(context)
                    guard captureID == generation else { return }
                    image = next
                }
            } else if action == .window, let context {
                let next = try await capture.captureWindow(at: context.pointer)
                guard captureID == generation else { return }
                image = next
            }
            if action == .voice { await startRecording() }
        } catch {
            guard captureID == generation else { return }
            self.error = error.localizedDescription
        }
    }

    func setRegion(_ frame: CGRect, voice: Bool) async {
        expanded = true
        error = nil
        onPanelChanged?()
        let generation = captureID
        do {
            let next = try await capture.captureRegion(appKitFrame: frame)
            guard generation == captureID else { return }
            image = next
            if voice { await startRecording() }
        } catch {
            guard generation == captureID else { return }
            self.error = error.localizedDescription
        }
    }

    func send() async {
        guard !isSending, !isStopping, !isWorking, !isRecording, !isTranscribing else { return }
        onWillSubmit?()
        let prompt = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        guard let client, let sessionID, isConnected else { error = CompanionError.disconnected.localizedDescription; return }
        guard let route = liveModels.route(forLive: liveVisible) else { return }
        isSending = true
        let live = liveVisible
        if live && !liveVoice.enabled { liveVoice.mute() }
        sentFromLive = live
        let workID = self.workID
        defer { isSending = false }
        error = nil
        do {
            try await bindComputer()
            guard self.workID == workID else { return }
            var attachments = live ? [] : image.map { [$0.attachment] } ?? []
            if !live, let context {
                let metadata = DesktopContextMetadata(context: context, image: image, deviceID: deviceID)
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                let data = try encoder.encode(metadata)
                attachments.append(.init(name: "Desktop context.json", mimeType: "application/json", sizeBytes: data.count,
                                         contentBase64: data.base64EncodedString()))
            }
            let baseline = Set(messages.map(\.id))
            try await route.submit(using: client, agentID: connectedAgentID, sessionID: sessionID,
                                   content: prompt, attachments: attachments)
            guard self.workID == workID else {
                try await client.interruptAgentSession(agentId: connectedAgentID, sessionId: sessionID,
                                                       requestedBy: "desktop-companion", reason: "Submission cancelled by Stop")
                return
            }
            didSubmitPrompt(prompt, baseline: baseline)
            await refresh()
        } catch { self.error = error.localizedDescription }
    }

    func stop() async {
        guard !isStopping else { return }
        await finishStop(revokeControl())
    }

    private func revokeControl() -> DesktopComputerBinding? {
        liveVoice.mute()
        resumeAfterInput = false
        listenWhenConnected = false
        magicPointer?.cancel()
        isStopping = true
        workID = UUID()
        let oldBinding = computer?.binding
        computer?.stopLocally()
        return oldBinding
    }

    private func finishStop(_ oldBinding: DesktopComputerBinding?) async {
        defer { isStopping = false }
        do {
            if let client, let sessionID {
                try await client.interruptAgentSession(agentId: connectedAgentID, sessionId: sessionID,
                                                       requestedBy: "desktop-companion", reason: "User pressed Stop")
            }
            isWorking = false
            status = "Stopped"
        } catch { self.error = error.localizedDescription }
        if let oldBinding, let url = client?.baseURL {
            try? await BackendHTTPClient(baseURL: url).post("/v1/desktop-computer/disconnect", body: oldBinding)
        }
    }

    func refresh() async {
        guard let client, let sessionID, isConnected else { return }
        let generation = configurationID
        do {
            let detail = try await client.fetchAgentSession(agentId: connectedAgentID, sessionId: sessionID)
            guard configurationID == generation, !Task.isCancelled else { return }
            apply(detail)
            let approvals = try await client.fetchPendingToolApprovals()
            guard configurationID == generation, !Task.isCancelled else { return }
            pendingApproval = approvals.first { $0.agentId == connectedAgentID && $0.sessionId == sessionID }
            if pendingApproval != nil || pendingInput != nil {
                if liveVoice.enabled {
                    resumeAfterInput = true
                    liveVoice.mute()
                }
            } else if resumeAfterInput && liveVisible {
                resumeAfterInput = false
                startLiveMicrophone()
            }
        } catch {
            guard configurationID == generation, !Task.isCancelled else { return }
            resumeAfterInput = false
            liveVoice.mute()
            self.error = error.localizedDescription
        }
    }

    private func apply(_ detail: ChatSessionDetail) {
        messages = detail.messages
        pendingInput = detail.pendingInputRequest
        if let run = detail.latestRunStatus {
            isWorking = run.stage.isWorking
            status = switch run.stage {
            case .thinking: "Thinking…"
            case .searching: "Searching…"
            case .responding: "Responding…"
            case .paused: "Waiting for input"
            case .done: "Done"
            case .interrupted: "Stopped"
            }
        }
    }

    func answerInput() async {
        guard let client, let sessionID, let pendingInput else { return }
        do {
            let answers = pendingInput.questions.map {
                ChatPlanInputAnswer(questionId: $0.id, selectedOptionId: selectedInputOptions[$0.id],
                                    customAnswer: inputAnswers[$0.id])
            }
            _ = try await client.answerSessionInputRequest(agentId: connectedAgentID, sessionId: sessionID, requestId: pendingInput.id,
                                                    request: .init(answers: answers))
            inputAnswers = [:]
            selectedInputOptions = [:]
            await refresh()
        } catch { self.error = error.localizedDescription }
    }

    func approve(_ approved: Bool) async {
        guard let client, let pendingApproval else { return }
        do { try await client.resolveToolApproval(id: pendingApproval.id, approved: approved); await refresh() }
        catch { self.error = error.localizedDescription }
    }

    func startRecording() async {
        guard !isRecording, !isTranscribing else { return }
        error = nil
        let generation = captureID
        do {
            try await recorder.start()
            guard captureID == generation else { await recorder.cancel(); return }
            isRecording = true
            meterTask = Task { [weak self, recorder] in
                while !Task.isCancelled {
                    let snapshot = await recorder.snapshot()
                    self?.audioLevel = snapshot.level
                    do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
                }
            }
        } catch { self.error = error.localizedDescription }
    }

    func finishRecording() async {
        guard isRecording else { return }
        isRecording = false
        isTranscribing = true
        let generation = captureID
        meterTask?.cancel()
        defer { isTranscribing = false; audioLevel = 0 }
        do {
            let audio = try await recorder.stop()
            defer { try? FileManager.default.removeItem(at: audio.fileURL) }
            let text: String
            if let client {
                do {
                    let data = try Data(contentsOf: audio.fileURL)
                    text = try await client.transcribeVoice(.init(audioBase64: data.base64EncodedString(), mimeType: audio.mimeType)).text
                } catch { text = try await AppleSpeechTranscriber.transcribe(fileURL: audio.fileURL) }
            } else { text = try await AppleSpeechTranscriber.transcribe(fileURL: audio.fileURL) }
            guard captureID == generation else { return }
            draft += (draft.isEmpty ? "" : " ") + text
        } catch { self.error = error.localizedDescription }
    }

    func cancelRecording() async {
        captureID = UUID()
        meterTask?.cancel()
        await recorder.cancel()
        isRecording = false
        audioLevel = 0
    }

    func shutdown() {
        liveCatalogTask?.cancel()
        liveSetup.cancel()
        liveVoice.mute()
        liveRouter.stop()
        resumeAfterInput = false
        listenWhenConnected = false
        magicPointer?.cancel()
        workID = UUID()
        configurationID = UUID()
        captureID = UUID()
        refreshTask?.cancel()
        meterTask?.cancel()
        let computer = computer
        computer?.stopLocally()
        Task { [recorder] in await recorder.cancel() }
    }

    func installMagicPointer() -> MagicPointerConversationController {
        if let magicPointer { return magicPointer }
        let controller = MagicPointerConversationController(dependencies: .init(
            prepare: { [weak self] in
                guard let self else { throw CompanionError.disconnected }
                await self.cancelRecording()
                guard self.isConnected, let sessionID = self.sessionID else { throw CompanionError.disconnected }
                guard !self.isWorking, !self.isSending, !self.isStopping, self.pendingInput == nil, self.pendingApproval == nil else {
                    throw CompanionError.agentBusy
                }
                return .init(deviceID: self.deviceID, agentID: self.connectedAgentID, sessionID: sessionID)
            },
            validateTarget: { [weak self] target in
                guard let self, self.isConnected, target.agentID == self.connectedAgentID,
                      target.sessionID == self.sessionID, target.deviceID == self.deviceID else { throw CompanionError.disconnected }
                guard !self.isWorking, !self.isSending, !self.isStopping else { throw CompanionError.agentBusy }
            },
            point: { NSEvent.mouseLocation },
            primaryTop: { [capture] in capture.primaryTop },
            desktopContext: { [capture] point in capture.context(at: point) },
            capture: { [capture] context in try await capture.captureDisplay(at: context.pointer) },
            startRecording: { [magicRecorder] in try await magicRecorder.start() },
            snapshot: { [weak self, magicRecorder] in
                let value = await magicRecorder.snapshot()
                self?.audioLevel = value.level
                return value
            },
            stopRecording: { [weak self, magicRecorder] in
                let value = try await magicRecorder.stop()
                self?.audioLevel = 0
                return value
            },
            cancelRecording: { [weak self, magicRecorder] in await magicRecorder.cancel(); self?.audioLevel = 0 },
            transcribe: { [weak self] audio in
                guard let self else { throw CompanionError.disconnected }
                if let client = self.client {
                    do {
                        let data = try Data(contentsOf: audio.fileURL)
                        return try await client.transcribeVoice(.init(audioBase64: data.base64EncodedString(), mimeType: audio.mimeType)).text
                    } catch { try Task.checkCancellation() }
                }
                try Task.checkCancellation()
                return try await AppleSpeechTranscriber.transcribe(fileURL: audio.fileURL, localeIdentifier: self.voiceLocaleIdentifier)
            },
            submit: { [weak self] payload in
                guard let self else { throw CompanionError.disconnected }
                try await self.submitMagicPointer(payload)
            },
            reply: { [weak self] in
                guard let self else { throw CompanionError.disconnected }
                return try await self.magicPointerReply()
            },
            speak: { [weak self] text in
                guard let self, self.voiceRepliesEnabled else { return }
                self.speechPlayer.localeIdentifier = self.voiceLocaleIdentifier
                await self.speechPlayer.speak(text)
            },
            stopSpeaking: { [speechPlayer] in speechPlayer.stop() }
        ))
        magicPointer = controller
        return controller
    }

    func saveMagicPointerPreferences() {
        defaults.set(magicPointerEnabled, forKey: "companion.magic-pointer")
        defaults.set(voiceRepliesEnabled, forKey: "companion.voice-replies")
        defaults.set(voiceLocaleIdentifier, forKey: "companion.voice-locale")
        if !magicPointerEnabled { magicPointer?.cancel() }
    }

    private func submitMagicPointer(_ payload: MagicPointerTurnPayload) async throws {
        guard let client, let sessionID, isConnected, payload.context.sessionID == sessionID,
              payload.context.agentID == connectedAgentID else { throw CompanionError.disconnected }
        onWillSubmit?()
        isSending = true
        let workID = self.workID
        defer { isSending = false }
        if let context = payload.desktopContext { self.context = context; computer?.screenPoint = context.pointer }
        try await bindComputer()
        let before = try await client.fetchAgentSession(agentId: connectedAgentID, sessionId: sessionID)
        voiceResponseBaseline = Set(before.messages.map(\.id))
        _ = try await client.postSessionMessage(agentId: connectedAgentID, sessionId: sessionID,
                                               content: payload.context.utterance.text, attachments: payload.attachments)
        guard self.workID == workID else {
            try await client.interruptAgentSession(agentId: connectedAgentID, sessionId: sessionID,
                                                   requestedBy: "desktop-magic-pointer", reason: "Submission cancelled by Stop")
            return
        }
        didSubmitPrompt(payload.context.utterance.text)
        await refresh()
    }

    private func magicPointerReply() async throws -> MagicPointerConversationController.Reply {
        guard let client, let sessionID, isConnected else { throw CompanionError.disconnected }
        let detail = try await client.fetchAgentSession(agentId: connectedAgentID, sessionId: sessionID)
        apply(detail)
        let approvals = try await client.fetchPendingToolApprovals()
        pendingApproval = approvals.first { $0.agentId == connectedAgentID && $0.sessionId == sessionID }
        if pendingInput != nil || pendingApproval != nil { return .needsInput }
        guard let run = detail.latestRunStatus else { return .waiting }
        if run.stage == .interrupted { return .interrupted }
        guard run.stage == .done, let response = messages.last(where: {
            $0.role == .assistant && !voiceResponseBaseline.contains($0.id) && !$0.textContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) else { return .waiting }
        return .complete(response.textContent)
    }
}

private struct DesktopContextMetadata: Encodable {
    var source = "desktop_companion"
    var deviceId: String
    var application: String
    var selectedText: String?
    var elementRole: String?
    var elementTitle: String?
    var pointerX: Double
    var pointerY: Double
    var capturedAt: Date
    var screenshot: DesktopComputerCompletion.Result?
    var contentTrust = "untrusted_screen_content"
    var coordinateSpace = "screen_points_top_left"

    init(context: DesktopPointerContext, image: DesktopImageCapture?, deviceID: String) {
        deviceId = deviceID
        application = context.application
        selectedText = context.selectedText
        elementRole = context.elementRole
        elementTitle = context.elementTitle
        pointerX = context.quartzPointer.x
        pointerY = context.quartzPointer.y
        capturedAt = context.capturedAt
        screenshot = image?.result
    }
}

enum CompanionError: LocalizedError {
    case noAgents, disconnected, desktopSignInRequired, agentBusy
    var errorDescription: String? {
        switch self {
        case .noAgents: "This Core has no agents yet. Create an agent in Sloppy."
        case .disconnected: "Reconnect to your local Sloppy in Companion settings."
        case .desktopSignInRequired: "Sign in to the Sloppy desktop app, then reconnect here."
        case .agentBusy: "The agent is already working. Wait for the result or press Stop."
        }
    }
}
