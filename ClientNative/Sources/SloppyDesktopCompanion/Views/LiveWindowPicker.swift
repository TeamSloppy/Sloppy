import SwiftUI

struct LiveWindowPicker: View {
    @Bindable var model: DesktopCompanionModel
    @State private var choosing = false
    @State private var windows: [LiveWindow]?
    @State private var failure: String?

    var body: some View {
        let title = model.liveWindow.map { "Stop sharing " + $0.name } ?? "Attach a window to voice requests"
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
            VStack(alignment: .leading, spacing: 10) {
                Text("Share a window").font(.headline)
                Text("Live attaches a snapshot to spoken requests when this window changes. Agent tools keep their own permissions.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let failure {
                    Text(failure).foregroundStyle(.orange)
                } else if let windows {
                    if windows.isEmpty { Text("No windows available") }
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(windows) { window in
                                Button {
                                    model.liveWindow = window
                                    choosing = false
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: window.name).fontWeight(.medium)
                                        Text(verbatim: window.title).font(.caption).foregroundStyle(.secondary)
                                    }
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(6).contentShape(Rectangle())
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                    .frame(maxHeight: 240)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(16).frame(width: 320)
            .task {
                failure = nil
                windows = nil
                do { windows = try await model.capture.liveWindows() }
                catch { failure = error.localizedDescription }
            }
        }
    }
}
