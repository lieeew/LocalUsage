import SwiftUI
import LocalUsageCore

/// Picks the provider of a data directory to track, then the directory itself.
struct AddDirectoryMenu: View {
    /// Cursor has a single fixed location, so there is nothing to add for it.
    private static let providers: [ProviderKind] = [.claude, .codex, .opencode, .antigravity]

    let store: UsageStore

    var body: some View {
        Menu {
            ForEach(Self.providers) { provider in
                Button(provider.displayName) { store.addCustomSource(provider: provider) }
            }
        } label: {
            Label(store.l10n.addDirectoryMenu, systemImage: "plus")
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .fixedSize()
    }
}
