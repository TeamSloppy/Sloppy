import SwiftUI

struct DesktopCompanionSettingsView: View {
    @Bindable var model: DesktopCompanionModel
    var requestAccessibility: () -> Void
    var applyShortcut: () -> Void

    var body: some View {
        Form {
            Section("Sloppy Live") {
                LiveModelPicker(model: model)
                Picker("Pause before sending", selection: $model.liveSendMode) {
                    ForEach(LiveSendMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .disabled(model.liveVoice.enabled)
                .accessibilityIdentifier("live.send-mode")
                Text("The pause starts over when you speak again. Mute Live to change this setting.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                LiveSetupView(model: model)
                if model.liveSetup.ready && model.liveSpeechPreference != .automatic {
                    Button("Use local Whisper") { model.liveSpeechPreference = .automatic }
                        .disabled(model.liveVoice.enabled)
                }
            }
            Section("Local Sloppy") {
                LabeledContent("Instance") { Text(model.coreAddress).textSelection(.enabled) }
                    .accessibilityIdentifier("companion.core-address")
                if !model.agents.isEmpty {
                    Picker("Agent", selection: $model.selectedAgentID) {
                        ForEach(model.agents) { agent in Text(agent.displayName).tag(agent.id) }
                    }
                    .disabled(model.isConnecting || model.canStop || model.isStopping || model.liveVoice.enabled)
                }
                Button(model.isConnecting ? "Connecting…" : "Reconnect") {
                    Task { await model.connect(); applyShortcut() }
                }.disabled(model.isConnecting || model.canStop || model.isStopping)
                    .accessibilityIdentifier("companion.connect")
                Button("Open Sloppy") { model.openDesktop() }
                Text("Uses Sloppy desktop's local instance and saved sign-in. Desktop Companion appears in Sloppy's chat list.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Shortcut") {
                Toggle("Magic Pointer · Left Option ×2", isOn: $model.magicPointerEnabled)
                    .onChange(of: model.magicPointerEnabled) { _, _ in model.saveMagicPointerPreferences(); applyShortcut() }
                    .accessibilityIdentifier("companion.magic-pointer-enabled")
                Text("Double-tap Left Option to start voice and pointer trails across all apps. Repeat to end the conversation; Escape cancels the current turn.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("⌥ Space opens the action ring. Click an action; press Escape to close.")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("Additional shortcuts", selection: $model.shortcutMode) {
                    ForEach(DesktopPointerShortcutMode.allCases) { mode in Text(mode.title).tag(mode) }
                }.onChange(of: model.shortcutMode) { _, _ in applyShortcut() }
                .accessibilityIdentifier("companion.shortcut-mode")
                if model.shortcutMode == .modifier {
                    Picker("Key", selection: $model.optionKeyCode) {
                        Text("Right Option").tag(61)
                        Text("Left Option").tag(58)
                    }.onChange(of: model.optionKeyCode) { _, _ in applyShortcut() }
                    Toggle("Also use Right Command (⌘)", isOn: $model.rightCommandEnabled)
                        .onChange(of: model.rightCommandEnabled) { _, _ in applyShortcut() }
                    Text(model.magicPointerEnabled ? "Left Option is reserved for Magic Pointer. Other enabled modifiers: tap to write, double-tap to hide, hold for the wheel." : "Tap to write. Double-tap to hide. Hold for the action wheel. Other Option and Command shortcuts work as usual.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Either Option key works. The ring is also available from the Actions button below the orb.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button("Enable Accessibility", action: requestAccessibility)
                Text("Accessibility enables modifier key gestures and app control. Screen recording and microphone access are requested when first used.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Voice conversation") {
                Picker("Live transcription", selection: $model.liveSpeechPreference) {
                    Text("Automatic · On this Mac").tag(LiveSpeechPreference.automatic)
                    Text("Apple Speech").tag(LiveSpeechPreference.apple)
                    Text("Sloppy Core").tag(LiveSpeechPreference.core)
                }
                .disabled(model.liveVoice.enabled)
                .accessibilityIdentifier("live.speech-engine")
                Text(engineDescription)
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Magic Pointer · Speak agent replies", isOn: $model.voiceRepliesEnabled)
                    .onChange(of: model.voiceRepliesEnabled) { _, _ in model.saveMagicPointerPreferences() }
                Picker("Voice language", selection: $model.voiceLocaleIdentifier) {
                    Text("Russian").tag("ru-RU")
                    Text("English").tag("en-US")
                    Text("Japanese").tag("ja-JP")
                }.disabled(model.liveVoice.enabled).onChange(of: model.voiceLocaleIdentifier) { _, _ in model.saveMagicPointerPreferences() }
                if let pointer = model.magicPointer {
                    Text(pointer.state.title).foregroundStyle(.secondary)
                    if pointer.canRetry { Button("Retry unsent turn") { pointer.retry() } }
                    if pointer.state == .failed { Button("Discard turn") { pointer.cancel(); model.error = nil } }
                }
            }
            if let error = model.error { Text(error).foregroundStyle(.orange).textSelection(.enabled) }
            if let error = model.shortcutError { Text(error).foregroundStyle(.orange).textSelection(.enabled) }
            Text(model.status).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .onAppear { model.liveSetup.refresh() }
        .frame(width: 460, height: 720)
    }

    private var engineDescription: String {
        switch model.liveSpeechPreference.engine(whisper: LiveLocalWhisper.installed()) {
        case .whisper: "Live uses local Whisper. Siri and Dictation can stay off."
        case .apple: "Live uses Apple Speech. Enable Dictation in System Settings → Keyboard."
        case .core: "Live sends voiced audio to the transcription provider configured in Core. This may use a cloud service."
        }
    }
}
