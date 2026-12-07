import Foundation
import SwiftUI

public struct NotificationBannerItem: Sendable, Identifiable, Equatable {
    public var id: String
    public var title: String
    public var message: String
    public var accentColor: Color
    public var symbol: String

    public init(id: String, title: String, message: String, accentColor: Color, symbol: String = "bell") {
        self.id = id
        self.title = title
        self.message = message
        self.accentColor = accentColor
        self.symbol = symbol
    }
}

public struct NotificationBanner: View {
    let item: NotificationBannerItem
    let onOpen: (() -> Void)?
    let onDismiss: (() -> Void)?

    @Environment(\.theme) private var theme

    public init(item: NotificationBannerItem, onOpen: (() -> Void)? = nil, onDismiss: (() -> Void)? = nil) {
        self.item = item
        self.onOpen = onOpen
        self.onDismiss = onDismiss
    }

    @ViewBuilder
    public var body: some View {
        #if os(macOS)
        desktopBanner
        #else
        legacyBanner
        #endif
    }

    #if os(macOS)
    private var desktopBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: item.symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(item.accentColor)
                .frame(width: 32, height: 32)
                .background(theme.colors.surfaceRaised, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(theme.colors.textPrimary)
                    .lineLimit(2)
                if !item.message.isEmpty {
                    Text(item.message)
                        .font(.subheadline)
                        .foregroundStyle(theme.colors.textSecondary)
                        .lineLimit(3)
                }
                if let onOpen {
                    Button(action: onOpen) {
                        Label("Open finding", systemImage: "arrow.up.right")
                            .font(.caption.weight(.medium))
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(theme.colors.textPrimary)
                }
            }
            .padding(.top, 2)
            .frame(maxWidth: .infinity, alignment: .leading)

            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme.colors.textSecondary)
                .help("Dismiss notification")
                .accessibilityLabel("Dismiss notification")
            }
        }
        .padding(12)
        .fixedSize(horizontal: false, vertical: true)
        .desktopPanel(cornerRadius: 14, isSelected: true)
    }
    #else
    private var legacyBanner: some View {
        let c = theme.colors
        let sp = theme.spacing
        let bo = theme.borders
        let ty = theme.typography

        return HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: sp.xs) {
                Text(item.title.uppercased())
                    .font(.system(size: ty.caption))
                    .foregroundColor(item.accentColor)
                Text(item.message)
                    .font(.system(size: ty.body))
                    .foregroundColor(c.textPrimary)
                    .lineLimit(3)
            }
            .padding(sp.m)

            Spacer()
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(c.surface)
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(item.accentColor)
                .frame(width: bo.thick)
        }
        .border(item.accentColor, lineWidth: bo.thin)
    }
    #endif
}
