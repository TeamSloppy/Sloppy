#if os(iOS)
import SwiftUI

extension EnvironmentValues {
    @Entry var mobileWorkBrowseSelection: Binding<Bool>? = nil
}

@MainActor
struct MobileWorkBrowsePicker: View {
    @Binding var isBrowsing: Bool

    var body: some View {
        Button { isBrowsing.toggle() } label: {
            Image(systemName: isBrowsing ? "briefcase" : "globe")
        }
        .accessibilityLabel(isBrowsing ? "Switch to Work" : "Switch to Browser")
        .accessibilityIdentifier("workspace-mode-picker")
    }
}

private struct MobileWorkBrowseNavigationBar: ViewModifier {
    @Environment(\.mobileWorkBrowseSelection) private var selection

    func body(content: Content) -> some View {
        content.toolbar {
            if let selection {
                ToolbarItem(placement: .topBarLeading) {
                    MobileWorkBrowsePicker(isBrowsing: selection)
                }
            }
        }
    }
}

extension View {
    func mobileWorkBrowseNavigationBar() -> some View {
        modifier(MobileWorkBrowseNavigationBar())
    }
}
#endif
