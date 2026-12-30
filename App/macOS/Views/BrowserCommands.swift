import SwiftUI

/// What the menu bar can ask of the browser window in front; none while the player is.
struct BrowserMenu {
    let tabs: [String]
    let canGoBack: Bool
    let canQuickLook: Bool
    /// S asks for a surprise on Home; elsewhere it starts a search.
    let onHome: Bool
    let selectTab: (Int) -> Void
    let back: () -> Void
    let find: () -> Void
    let quickLook: () -> Void
    let surprise: () -> Void
}

extension FocusedValues {
    @Entry var browserMenu: BrowserMenu?
}

struct BrowserCommands: Commands {
    @FocusedValue(\.browserMenu) private var menu

    var body: some Commands {
        CommandGroup(after: .textEditing) {
            Button("Find") { menu?.find() }
                .keyboardShortcut("f")
                .disabled(menu == nil)
        }
        CommandGroup(before: .toolbar) {
            Button("Back") { menu?.back() }
                .keyboardShortcut("[")
                .disabled(menu?.canGoBack != true)
            Divider()
            ForEach(Array((menu?.tabs ?? ["Home"]).enumerated()), id: \.offset) { index, title in
                Button(title) { menu?.selectTab(index + 1) }
                    .keyboardShortcut(index < 9 ? KeyboardShortcut(KeyEquivalent(Character(String(index + 1)))) : nil)
                    .disabled(menu == nil)
            }
            Divider()
            // Bare keys, so only while the browser is in front: in the player they are its own.
            Button("Quick Look") { menu?.quickLook() }
                .keyboardShortcut(menu == nil ? nil : KeyboardShortcut(.space, modifiers: []))
                .disabled(menu?.canQuickLook != true)
            Button("Surprise Me") { menu?.surprise() }
                .keyboardShortcut(menu?.onHome == true ? KeyboardShortcut("s", modifiers: []) : nil)
                .disabled(menu == nil)
            Divider()
        }
    }
}
