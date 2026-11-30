import Foundation
import SwiftUI
import SloppyClientUI

struct DictationComposerBar: View {
    let phase: ChatComposerDictationPhase
    let levels: [CGFloat]
    let elapsed: TimeInterval
    let height: CGFloat
    let stop: @MainActor () -> Void

    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: theme.spacing.s) {
            switch phase {
            case .idle:
                EmptyView()
            case .starting:
                progress("Starting microphone…")
            case .transcribing:
                progress("Transcribing…")
            case .recording:
                Image(systemName: "mic.fill")
                    .foregroundStyle(.red)
                    .accessibilityLabel("Recording dictation")
                waveform
                Text(Duration.seconds(max(0, Int(elapsed))).formatted(.time(pattern: .minuteSecond)))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(theme.colors.textPrimary)
                    .fixedSize()
                Button(action: stop) {
                    Image(systemName: "stop.fill")
                        .font(.subheadline)
                        .foregroundStyle(theme.colors.textPrimary)
                        .frame(width: 34, height: 34)
                        .background(theme.colors.textPrimary.opacity(0.12), in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Stop recording and transcribe")
                .accessibilityIdentifier("chat.dictation.stop")
            }
        }
        .padding(.leading, theme.spacing.m)
        .padding(.trailing, theme.spacing.s)
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
        .background(theme.colors.surfaceRaised.opacity(0.65), in: Capsule())
        .backportGlassEffect(.regular, in: .capsule)
        .accessibilityIdentifier("chat.dictation")
    }

    private func progress(_ title: LocalizedStringKey) -> some View {
        HStack(spacing: theme.spacing.s) {
            ProgressView().controlSize(.small)
            Text(title).font(.subheadline)
        }
        .foregroundStyle(theme.colors.textPrimary)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var waveform: some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .overlay(alignment: .trailing) {
                HStack(spacing: 3) {
                    ForEach(levels.indices, id: \.self) { index in
                        Capsule()
                            .fill(.red.opacity(0.85))
                            .frame(width: 3, height: 4 + levels[index] * 18)
                    }
                }
                .fixedSize()
            }
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

extension BinaryFloatingPoint {
    func clamp(_ minValue: Self, _ maxValue: Self) -> Self {
        max(min(self, maxValue), minValue)
    }
}
