import AppKit
import SwiftUI

struct LiveWindowPicker: View {
    @Bindable var model: DesktopCompanionModel
    @State private var choosing = false

    var body: some View {
        let title = model.liveWindow.map { "Stop sharing " + $0.sharingLabel } ?? "Attach a window to voice requests"
        Button {
            if model.liveWindow == nil {
                choosing = true
            } else {
                model.liveWindow = nil
            }
        } label: {
            Image(systemName: model.liveWindow == nil ? "macwindow.badge.plus" : "rectangle.on.rectangle.slash")
                .font(.system(size: 15, weight: .medium))
                .frame(width: 30, height: 30)
                .foregroundStyle(model.liveWindow == nil ? Color.white : .black)
                .background(model.liveWindow == nil ? Color.clear : .white, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(title).accessibilityLabel(title)
        .accessibilityIdentifier("live.window")
        .popover(isPresented: $choosing, arrowEdge: .bottom) {
            LiveWindowChooser(load: { try await model.capture.liveWindows() }) { window in
                model.liveWindow = window
                choosing = false
            }
        }
    }
}

struct LiveWindowChooser: View {
    let load: @MainActor () async throws -> [LiveWindow]
    let select: (LiveWindow) -> Void
    @State private var windows: [LiveWindow]?
    @State private var failure: String?
    @State private var query = ""
    @State private var refreshID = 0

    var body: some View {
        let matches = windows?.filter { $0.matches(query) } ?? []
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Share a window").font(.headline)
                if windows != nil {
                    Text(matches.count, format: .number).monospacedDigit().foregroundStyle(.secondary)
                }
                Spacer()
                Button { refreshID += 1 } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .disabled(windows == nil && failure == nil)
                    .help("Refresh windows")
                    .accessibilityLabel("Refresh windows")
            }
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search apps and windows", text: $query)
                    .textFieldStyle(.plain)
                    .accessibilityIdentifier("live.window.search")
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background(.primary.opacity(0.075), in: RoundedRectangle(cornerRadius: 8))
            // A popover takes its initial size while the content is still loading.
            // Reserve five complete rows in every state, including the spinner.
            ZStack {
                if let failure {
                    Text(failure).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else if windows == nil {
                    ProgressView().controlSize(.small)
                } else if matches.isEmpty {
                    Text(query.isEmpty ? "No windows available" : "No matching windows")
                        .foregroundStyle(.secondary)
                } else {
                    ScrollView(.vertical) {
                        LazyVStack(spacing: 0) {
                            ForEach(matches) { window in
                                LiveWindowRow(window: window) { select(window) }
                            }
                        }
                    }
                    .id(query)
                    .scrollIndicators(.visible)
                    .scrollBounceBehavior(.basedOnSize)
                    .accessibilityIdentifier("live.window.list")
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: LiveWindowRow.height * 5)
            Divider()
            Text("Live sends a snapshot with your next voice request, then only when the window changes.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .help("Agent tools keep their own permissions.")
        }
        .padding(16)
        .frame(width: 368)
        .fixedSize(horizontal: false, vertical: true)
        .task(id: refreshID) {
            windows = nil
            failure = nil
            do {
                let current = try await load()
                guard !Task.isCancelled else { return }
                windows = LiveWindow.labeled(current)
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}

private struct LiveWindowRow: View {
    static let height: CGFloat = 50
    let window: LiveWindow
    let select: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: select) {
            HStack(spacing: 10) {
                Group {
                    if let icon = NSRunningApplication(processIdentifier: window.pid)?.icon {
                        Image(nsImage: icon).resizable().scaledToFit()
                    } else {
                        Image(systemName: "macwindow").font(.title2).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 30, height: 30)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: window.name).fontWeight(.medium)
                    Text(verbatim: window.displayTitle).font(.callout).foregroundStyle(.secondary)
                }
                .lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, 7).padding(.trailing, 15)
            .frame(height: Self.height)
            .background(.primary.opacity(hovered ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(window.sharingLabel)
        .accessibilityLabel("Share " + window.sharingLabel)
        .accessibilityIdentifier("live.window.row.\(window.id)")
    }
}
