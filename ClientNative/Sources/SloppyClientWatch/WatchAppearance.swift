import SwiftUI

enum WatchPalette {
    static let canvas = Color.black
    static let surface = Color(white: 0.12)
    static let primary = Color(white: 0.97)
    static let muted = Color(white: 0.68)
    static let rule = Color(white: 0.32)
}

struct WatchWordmark: View {
    @ScaledMetric(relativeTo: .title2) private var size = 28.0

    var body: some View {
        Text(verbatim: "sloppy.")
            .font(.system(size: size, weight: .heavy))
            .tracking(-size * 0.04138)
            .foregroundStyle(WatchPalette.primary)
            .accessibilityLabel("Sloppy")
            .accessibilityAddTraits(.isHeader)
    }
}

struct WatchSectionHeading: View {
    let title: LocalizedStringKey

    var body: some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(WatchPalette.muted)
            .accessibilityAddTraits(.isHeader)
    }
}

struct WatchActionStyle: ButtonStyle {
    var prominent = true
    var circular = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: circular ? 44 : .infinity, minHeight: 44)
            .padding(.horizontal, circular ? 0 : 9)
            .foregroundStyle(prominent && isEnabled ? WatchPalette.canvas : WatchPalette.primary)
            .background(prominent && isEnabled ? WatchPalette.primary : WatchPalette.surface, in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(WatchPalette.rule.opacity(prominent && isEnabled ? 0 : 0.65))
                    .allowsHitTesting(false)
            }
            .opacity(isEnabled ? (configuration.isPressed ? 0.78 : 1) : 0.48)
            .contentShape(Capsule())
    }
}

struct WatchStatusLine: View {
    let title: LocalizedStringKey
    let symbol: String
    var tint = WatchPalette.muted

    var body: some View {
        Label {
            Text(title)
                .foregroundStyle(WatchPalette.muted)
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(tint)
        }
        .font(.caption)
    }
}

struct WatchProgressLine: View {
    let title: LocalizedStringKey

    var body: some View {
        HStack(spacing: 7) {
            ProgressView().controlSize(.small)
                .frame(width: 16, height: 16)
                .accessibilityHidden(true)
            Text(title)
                .font(.caption)
                .foregroundStyle(WatchPalette.muted)
        }
        .accessibilityElement(children: .combine)
    }
}
