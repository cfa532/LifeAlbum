import SwiftUI

extension View {
    /// Files, synced folders and network drives share the system's adaptive
    /// foreground, canvas and accent colors in light and dark appearance.
    func fileBrowserAppearance() -> some View {
        foregroundStyle(.primary)
            .background(Color(uiColor: .systemBackground))
            .tint(.accentColor)
    }
}
