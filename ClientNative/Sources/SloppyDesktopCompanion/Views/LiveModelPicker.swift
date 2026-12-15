import SwiftUI
import SloppyClientCore

/// Shared between Live's first-run panel and the menu bar settings.
struct LiveModelPicker: View {
    @Bindable var model: DesktopCompanionModel
    var onboarding = false

    private var preferences: LiveModelPreferences { model.liveModels }
    private var locked: Bool { model.liveVoice.enabled || model.isSending || model.isStopping || model.isConnecting }
    private var groups: [String: [ChatModelOption]] {
        Dictionary(grouping: preferences.options) { LiveModelPreferences.provider($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if onboarding {
                Label("Choose a model for Live", systemImage: "waveform")
                    .font(.headline)
                Text("Choose how Live handles your requests. Your other chats keep their settings.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !model.isConnected {
                Text("Connect to your local Sloppy instance to choose a model.")
                    .foregroundStyle(.secondary)
            } else if !onboarding && model.connectedAgentID != model.selectedAgentID {
                Text("Reconnect to configure Live for the selected agent.")
                    .foregroundStyle(.secondary)
            } else if preferences.loading {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Loading models…").foregroundStyle(.secondary)
                }
            } else if let error = preferences.loadError {
                Text("Couldn’t load models. " + error).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Try again") { model.refreshLiveModels() }
            } else {
                if preferences.missingSelection {
                    Text("Your previous model is unavailable. Choose a model before continuing.")
                        .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                if preferences.options.isEmpty {
                    Text("No models found. Connect a provider in Sloppy, then refresh.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Open Sloppy") { model.openDesktop() }
                }
                LabeledContent("Live model") {
                    Menu {
                        option(ChatModelSelection.automaticJEVId, title: "Use agent settings")
                        ForEach(groups.keys.sorted(), id: \.self) { provider in
                            Section(provider) {
                                ForEach(groups[provider] ?? []) { item in
                                    option(item.id, title: item.title)
                                }
                            }
                        }
                    } label: {
                        Text(preferences.title).lineLimit(1).truncationMode(.middle)
                    }
                    .frame(maxWidth: 250)
                    .accessibilityIdentifier("live.model")
                    Button { model.refreshLiveModels() } label: {
                        Image(systemName: "arrow.clockwise")
                    }.buttonStyle(.borderless)
                        .accessibilityLabel("Refresh models")
                        .help("Refresh models")
                }.disabled(locked)
                if preferences.supportsEffort {
                    LabeledContent("Reasoning") {
                        Picker("Reasoning", selection: Binding(
                            get: { preferences.reasoning },
                            set: { preferences.reasoning = $0 }
                        )) {
                            ForEach([ChatReasoningEffort.default, .low, .medium, .high]) { effort in
                                Text(effort == .low ? "Low" : effort.title).tag(effort)
                            }
                        }.labelsHidden().pickerStyle(.menu).disabled(locked)
                            .frame(maxWidth: 250)
                            .accessibilityIdentifier("live.reasoning")
                    }
                }
                if let selected = preferences.selected {
                    Text(LiveModelPreferences.provider(selected.id) + (preferences.reasoning == .low ? " · Low reasoning" : ""))
                        .font(.caption).foregroundStyle(.secondary)
                } else if preferences.followsAgent {
                    Text("Your agent can choose a model for each request.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !preferences.ready {
                    Button(onboarding ? (model.offersLiveSetup ? "Continue" : "Start listening") : "Save for Live") {
                        model.confirmLiveModel(startListening: onboarding)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(locked || !preferences.canSave)
                    .accessibilityIdentifier("live.model.confirm")
                } else if model.liveVoice.enabled {
                    Text("Mute Live to change the model.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func option(_ id: String, title: String) -> some View {
        Button {
            preferences.select(id)
        } label: {
            if preferences.selectedID == id { Label(title, systemImage: "checkmark") }
            else { Text(title) }
        }
    }
}
