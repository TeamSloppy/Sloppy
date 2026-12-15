import SwiftUI

struct LiveSetupView: View {
    @Bindable var model: DesktopCompanionModel
    var compact = false

    private var setup: LiveSetup { model.liveSetup }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if setup.running {
                HStack {
                    Text(setup.step ?? "Preparing…").font(.headline)
                    Spacer()
                    Button("Cancel") { setup.cancel() }
                        .accessibilityIdentifier("live.setup.cancel")
                }
                ProgressView(value: setup.fraction)
                    .accessibilityLabel(setup.step ?? "Preparing Live")
            } else if !setup.unavailable.isEmpty {
                Label("Live engines missing", systemImage: "exclamationmark.triangle")
                    .font(.headline)
                Text("Install the full Sloppy Live package to restore " + setup.unavailable.joined(separator: " and ") + ".")
                    .font(.callout).foregroundStyle(.secondary)
                if let url = URL(string: "https://github.com/TeamSloppy/Sloppy/releases/latest") {
                    Link("Open downloads", destination: url)
                }
            } else {
                if compact {
                    Label(setup.ready ? "Local models ready" : "Run Live on this Mac",
                          systemImage: setup.ready ? "checkmark.circle.fill" : "waveform")
                        .font(.headline)
                }
                if !compact || !setup.ready {
                    row(.whisper, description: "Voice recognition")
                    row(.qwen, description: "Quick app launches")
                }
                if let error = setup.error {
                    Text(error).font(.callout).foregroundStyle(.orange).textSelection(.enabled)
                } else if setup.paused {
                    Text("Paused. Completed downloads are saved.").font(.caption).foregroundStyle(.secondary)
                } else if !setup.ready {
                    Text("Downloads from Hugging Face. Local recognition works with Dictation off. Other tasks still use your agent.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 10) {
                    if setup.ready {
                        if compact {
                            Button("Start listening") { model.startLiveMicrophone() }
                                .buttonStyle(.borderedProminent)
                                .disabled(!model.isConnected || model.isStopping)
                        } else {
                            Button(setup.finished ? "Verified" : setup.action) { model.installLiveModels() }
                                .disabled(setup.finished || model.liveVoice.enabled)
                        }
                    } else {
                        Button(setup.action) { model.installLiveModels() }
                            .buttonStyle(.borderedProminent)
                            .disabled(model.canStop || model.isStopping)
                            .accessibilityIdentifier("live.setup.install")
                        if !setup.missing.isEmpty {
                            Text(setup.downloadSize).foregroundStyle(.secondary).monospacedDigit()
                        }
                        if compact && !model.liveVoice.enabled {
                            Spacer()
                            Button("Skip") { model.skipLiveSetup() }
                                .accessibilityIdentifier("live.setup.skip")
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("live.setup")
    }

    private func row(_ asset: LiveModelAsset, description: String) -> some View {
        let missing = setup.missing.contains(asset)
        return HStack {
            Text(description)
            Spacer()
            Label(asset.title, systemImage: missing ? "arrow.down.circle" : "checkmark.circle.fill")
                .foregroundStyle(.secondary)
                .accessibilityLabel(asset.title + (missing ? " missing" : " installed"))
        }
        .font(.callout)
    }
}
