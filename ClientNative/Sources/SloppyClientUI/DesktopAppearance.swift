import SwiftUI

/// Shared desktop surfaces. Mobile and spatial controls keep their native treatment.
public extension View {
    @ViewBuilder
    func appTextField() -> some View {
#if os(macOS)
        modifier(DesktopTextFieldSurface())
#elseif os(iOS)
        textFieldStyle(.plain)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(minHeight: 44)
            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12))
#else
        textFieldStyle(.roundedBorder)
#endif
    }

    @ViewBuilder
    func appSurface<S: InsettableShape>(_ glass: Glass = .regular, in shape: S) -> some View {
#if os(macOS)
        modifier(DesktopPanelSurface(shape: shape))
#else
        backportGlassEffect(glass, in: shape)
#endif
    }

    @ViewBuilder
    func desktopPanel(cornerRadius: CGFloat = 12, isSelected: Bool = false) -> some View {
#if os(macOS)
        modifier(DesktopPanelSurface(shape: RoundedRectangle(cornerRadius: cornerRadius), isSelected: isSelected))
#else
        self
#endif
    }

    @ViewBuilder
    func desktopContentWidth(_ width: CGFloat = 1120) -> some View {
#if os(macOS)
        frame(maxWidth: width, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .top)
#else
        self
#endif
    }

    @ViewBuilder
    func desktopScreenStyle() -> some View {
#if os(macOS)
        modifier(DesktopScreenStyle())
#else
        self
#endif
    }

    @ViewBuilder
    func appPrimaryButton(glass: Bool = false) -> some View {
#if os(macOS)
        buttonStyle(DesktopPrimaryButtonStyle())
#else
        if glass {
            buttonStyle(.glassProminent)
        } else {
            buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
#endif
    }

    @ViewBuilder
    func appSecondaryButton() -> some View {
#if os(macOS)
        buttonStyle(.bordered)
#elseif os(iOS)
        buttonStyle(.bordered)
            .controlSize(.large)
#else
        buttonStyle(.glass)
#endif
    }
}

private struct DesktopTextFieldSurface: ViewModifier {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(colorScheme == .dark ? theme.colors.surfaceGlow : theme.colors.surface,
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(isFocused ? theme.colors.textMuted : theme.colors.border, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .focused($isFocused)
    }
}

private struct DesktopPanelSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    var isSelected = false
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content
            .background(isSelected ? theme.colors.surfaceRaised : theme.colors.surface, in: shape)
            .overlay {
                shape.strokeBorder(isSelected ? theme.colors.borderBold : theme.colors.border, lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

private struct DesktopScreenStyle: ViewModifier {
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content
            .foregroundStyle(theme.colors.textPrimary)
            .tint(theme.colors.accent)
            .accentColor(theme.colors.accent)
            .background(theme.colors.background)
    }
}

private struct DesktopPrimaryButtonStyle: ButtonStyle {
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.medium))
            .foregroundStyle(theme.colors.background)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(
                configuration.role == .destructive ? theme.colors.statusBlocked : theme.colors.textPrimary,
                in: RoundedRectangle(cornerRadius: 8)
            )
            .opacity(isEnabled ? (configuration.isPressed ? 0.78 : 1) : 0.4)
            .contentShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// The compact capsule selector used in the Attention header.
public struct CapsuleSegmentedControl<Value: Hashable>: View {
    private let title: LocalizedStringKey
    private let values: [Value]
    @Binding private var selection: Value
    private let label: (Value) -> Text
    private let identifier: (Value) -> String
    @Environment(\.theme) private var theme

    public init(
        _ title: LocalizedStringKey,
        selection: Binding<Value>,
        values: [Value],
        identifier: @escaping (Value) -> String,
        label: @escaping (Value) -> Text
    ) {
        self.title = title
        self._selection = selection
        self.values = values
        self.identifier = identifier
        self.label = label
    }

    public var body: some View {
        HStack(spacing: theme.spacing.xs) {
            ForEach(values, id: \.self) { value in
                Button { selection = value } label: {
                    label(value)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(selection == value ? theme.colors.textPrimary : theme.colors.textMuted)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, theme.spacing.m)
                        .padding(.vertical, theme.spacing.s)
                        .background(selection == value ? theme.colors.surfaceRaised : .clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == value ? [.isSelected] : [])
                .accessibilityIdentifier(identifier(value))
            }
        }
        .padding(theme.spacing.xs)
        .background(theme.colors.surface, in: Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}
