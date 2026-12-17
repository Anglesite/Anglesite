import SwiftUI

/// The View menu's developer items, shown only when the Debug Pane menu item is (see
/// `DebugPaneVisibility`): Show Debug Pane ⌥⌘D, and the 3D DOM exploder toggle ⌃⌥⌘E (#1999).
///
/// The exploder item's title flips between **Explode DOM** and **Collapse DOM** with the focused
/// preview's `isDomExploderOpen`, which the page's own `state` messages keep current — so the
/// title stays right when the exploder closes itself with Escape. It is disabled until that
/// window's preview web view exists, like the preview navigation items above it.
///
/// ⌃⌥⌘E rather than ⌥⌘E (design doc §13): the menu-bar spec reserves ⌥⌘E for Insert ▸
/// Equation… (Pages parity).
struct DebugPaneCommands: Commands {
    /// `AnglesiteApp.debugPaneMenuVisible`, resolved once at launch.
    let menuVisible: Bool
    let openWindow: OpenWindowAction
    @FocusedValue(\.preview) private var focusedPreview

    var body: some Commands {
        CommandGroup(after: .toolbar) {
            if menuVisible {
                Button("Show Debug Pane") {
                    openWindow(id: "debug")
                }
                .keyboardShortcut("d", modifiers: [.command, .option])

                Button(exploderTitle) {
                    focusedPreview?.toggleDomExploder()
                }
                .keyboardShortcut("e", modifiers: [.command, .option, .control])
                .disabled(focusedPreview?.hasWebView != true)
            }
        }
    }

    /// Typed as `LocalizedStringKey` so both titles go through the String Catalog; a bare
    /// ternary of literals would infer `String` and skip localization.
    private var exploderTitle: LocalizedStringKey {
        focusedPreview?.isDomExploderOpen == true ? "Collapse DOM" : "Explode DOM"
    }
}

extension EnvironmentValues {
    /// `AnglesiteApp.debugPaneMenuVisible`, published to each site window. The 3D DOM exploder's
    /// page channel follows it, so a hidden Debug Pane also means no `domExploder` handler (#1999).
    @Entry var debugPaneEnabled: Bool = false
}
