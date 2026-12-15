import SwiftUI
import SloppyClientCore
import SloppyClientUI

/// The companion owns the session. This view only presents its current turn.
struct DesktopLiveView: View {
    @Bindable var model: DesktopCompanionModel
    let close: () -> Void
    let resize: (CGSize) -> Void
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var answerHeight: CGFloat = 40

    private var needsInput: Bool { model.pendingApproval != nil || model.pendingInput != nil }
    private var selectedAgent: APIAgentRecord? { model.agents.first { $0.id == model.selectedAgentID } }
    private var agent: String { selectedAgent?.displayName ?? "Sloppy" }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button { model.onLiveSettingsRequested?() } label: {
                    AgentBotAvatar(agentID: selectedAgent?.id ?? "sloppy-live", size: 32,
                                   paletteID: selectedAgent == nil ? "amber" : selectedAgent?.pet?.visual?.paletteId,
                                   emotion: needsInput ? .needsInput : model.canStop ? .working : .idle,
                                   isAnimated: model.canStop)
                }
                .buttonStyle(.plain)
                .help("Live settings · " + agent + " · " + model.liveModels.title)
                .accessibilityLabel("Live settings")
                .accessibilityIdentifier("live.settings")
                if model.canStop || model.isStopping {
                    Text(needsInput ? "Waiting for you" : model.status)
                        .lineLimit(1).font(.system(size: 14, weight: .medium))
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    TextField(model.liveVoice.enabled ? "Listening · Type instead…" : "Ask " + agent + "…", text: $model.draft)
                        .font(.system(size: 15))
                        .textFieldStyle(.plain)
                        .focused($focused)
                        .accessibilityLabel("Live message")
                        .accessibilityIdentifier("live.composer")
                        .onSubmit { submit() }
                    if !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        control("Send", "arrow.up.circle.fill", "live.send", action: submit)
                            .disabled(!model.canPerformComposerAction)
                    }
                }
                if model.isConnecting {
                    ProgressView().controlSize(.small)
                } else if !model.isConnected {
                    control("Reconnect", "arrow.clockwise", "live.reconnect") { Task { await model.connect() } }
                } else if !needsInput && !model.isStopping {
                    LiveWindowPicker(model: model)
                    microphone
                        .disabled(model.liveSetup.running || model.needsLiveModel)
                }
                if model.canStop || model.isStopping {
                    control("Stop agent", "stop.fill", "live.stop") { Task { await model.stop() } }
                        .disabled(model.isStopping)
                }
                Divider().frame(height: 17)
                control("Close Live", "xmark", "live.close", action: close)
            }
            .padding(.leading, 8).padding(.trailing, 6)
            .frame(width: model.canStop && !needsInput ? 366 : 436, height: 48)
            .background {
                Capsule().fill(Color(white: 0.095))
                if (model.isSending || model.isWorking) && !needsInput && !model.isStopping {
                    LiveWorkingGlow(color: AgentBotIdentity.palette(
                        for: selectedAgent?.id ?? "sloppy-live",
                        paletteID: selectedAgent == nil ? "amber" : selectedAgent?.pet?.visual?.paletteId
                    ).bodyColor)
                }
            }
            .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 1))
            .clipShape(Capsule())
            .foregroundStyle(.white)

            if let window = model.liveWindow {
                Button { model.liveWindow = nil } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "macwindow")
                        Text("Sharing " + window.sharingLabel).lineLimit(1).truncationMode(.middle)
                        Image(systemName: "xmark")
                    }
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Color(white: 0.13), in: Capsule())
                    .frame(maxWidth: 412)
                }
                .buttonStyle(.plain).help("Stop sharing " + window.sharingLabel)
                .accessibilityLabel("Stop sharing " + window.sharingLabel)
            }
            if let text = model.liveVoice.transcript, !needsInput {
                LiveTranscriptView(text: text)
            }
            if needsInput {
                DesktopResponseView(model: model, requestsOnly: true)
            } else if model.needsLiveModel {
                LiveModelPicker(model: model, onboarding: true)
                    .padding(18)
                    .frame(width: 436, alignment: .leading)
                    .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 22))
                    .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.15)))
                    .foregroundStyle(.white)
            } else if model.offersLiveSetup || model.liveSetup.running {
                LiveSetupView(model: model, compact: true)
                    .padding(18)
                    .frame(width: 436, alignment: .leading)
                    .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 22))
                    .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.15)))
                    .foregroundStyle(.white)
            } else if let error = model.liveVoice.error ?? model.error {
                response(error, warning: true)
            } else if let answer = model.liveAnswer {
                response(answer, warning: false)
            }
        }
        .padding(8)
        .fixedSize()
        .onGeometryChange(for: CGSize.self) { $0.size } action: { resize($0) }
        .environment(\.colorScheme, .dark)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: model.canStop)
        .onChange(of: model.liveFocusID) { _, _ in focused = !model.canStop }
        .onAppear { focused = !model.canStop }
        .onChange(of: model.canStop) { _, working in if working { focused = false } }
        .onExitCommand(perform: close)
        .accessibilityIdentifier("live.panel")
    }

    private var microphone: some View {
        let voice = model.liveVoice
        let title = voice.enabled ? "Mute Live · " + model.liveSpeechEngine.title
            : "Listen and send automatically"
        return Button(action: model.toggleLiveMicrophone) {
            HStack(spacing: 5) {
                Image(systemName: voice.enabled ? "mic.fill" : "mic.slash")
                    .font(.system(size: 14, weight: .semibold))
                if voice.enabled {
                    if voice.phase == .starting || voice.transcribing {
                        ProgressView().controlSize(.mini).tint(.black)
                    } else if voice.pauseProgress > 0 {
                        ZStack {
                            Circle().stroke(.black.opacity(0.16), lineWidth: 2)
                            Circle().trim(from: 0, to: voice.pauseProgress)
                                .stroke(.black, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        }
                        .frame(width: 16, height: 16)
                        .frame(width: 18, height: 22)
                    } else {
                        HStack(spacing: 2) {
                            ForEach(0..<5, id: \.self) { i in
                                let amplitude = [7.0, 12.0, 17.0, 11.0, 6.0][i]
                                Capsule().frame(width: 2, height: 3 + amplitude * (reduceMotion ? 0.45 : voice.level))
                            }
                        }
                        .frame(width: 18, height: 22)
                        .animation(reduceMotion ? nil : .linear(duration: 0.075), value: voice.level)
                    }
                }
            }
            .padding(.horizontal, voice.enabled ? 9 : 6)
            .frame(minWidth: 30, minHeight: 30)
            .foregroundStyle(voice.enabled ? Color.black : Color.white)
            .background(voice.enabled ? Color.white : Color.clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityValue(voice.pauseProgress > 0 ? "Waiting for more speech" : (voice.enabled ? "Listening" : "Muted"))
        .accessibilityIdentifier("live.microphone")
    }

    private func submit() {
        guard model.canPerformComposerAction, model.composerAction == .send else { return }
        focused = false
        Task { await model.send() }
    }

    private func response(_ text: String, warning: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(warning ? "Sloppy Live" : agent, systemImage: warning ? "exclamationmark.circle" : "text.bubble")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            ScrollView {
                Text(verbatim: text).textSelection(.enabled)
                    .font(.system(size: 16)).lineSpacing(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { answerHeight = ceil($0) }
                    .accessibilityIdentifier("live.answer")
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(230, max(22, answerHeight)))
            if warning, model.liveVoice.error != nil {
                HStack {
                    if let link = model.liveVoice.issue?.settingsLink {
                        Link(link.label, destination: link.url)
                            .accessibilityIdentifier("live.system-settings")
                    }
                    Button("Voice settings") { model.onLiveSettingsRequested?() }
                        .accessibilityIdentifier("live.voice-settings")
                    Spacer()
                    Button("Try again") { model.startLiveMicrophone() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.isConnected || model.isStopping)
                        .accessibilityIdentifier("live.retry")
                }
                .padding(.top, 6)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .frame(width: 436, alignment: .leading)
        .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.15)))
        .foregroundStyle(.white)
    }

    private func control(_ title: String, _ symbol: String, _ id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15, weight: .semibold))
                .frame(width: 30, height: 30).contentShape(Circle())
        }
        .buttonStyle(.plain).help(title).accessibilityLabel(title).accessibilityIdentifier(id)
    }
}

private struct LiveWorkingGlow: View {
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: reduceMotion)) { context in
            let pulse = reduceMotion ? 0 : sin(context.date.timeIntervalSinceReferenceDate * 2.4)
            Capsule().fill(RadialGradient(
                colors: [color.opacity(0.35 + pulse * 0.08), color.opacity(0.14), color.opacity(0.0)],
                center: UnitPoint(x: 0.13 + pulse * 0.035, y: 0.5),
                startRadius: 3, endRadius: 133 + pulse * 12
            ))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct LiveTranscriptView: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "waveform").padding(.top, 1).accessibilityHidden(true)
            ViewThatFits(in: .vertical) {
                contents
                ScrollView {
                    contents
                }
                .id(text)
                .scrollIndicators(.visible)
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: 144)
            }
            .frame(maxHeight: 144)
        }
        .font(.system(size: 13, weight: .medium))
        .padding(.horizontal, 14).padding(.vertical, 8)
        // The parent uses its ideal size. Give wrapping a definite width
        // before reporting the measured height to the floating panel.
        .frame(width: 412, alignment: .leading)
        .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 16))
        .foregroundStyle(.white)
        .accessibilityIdentifier("live.transcript")
    }

    private var contents: some View {
        Text(verbatim: text)
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
    }
}
