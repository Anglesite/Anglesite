import SwiftUI
import AnglesiteMobileCore

/// The iPad menu bar, and with it the Command-key shortcuts (#1435, platform spec §3). iPadOS also
/// lists them while the owner holds the Command key. What each command does, and when it can, is in
/// `SiteShellModel` (`SiteShellCommands.swift`, tested under `swift test`); this names the commands and
/// gives them their keys: the same as on the Mac where the Mac has the command.
///
/// Everything here is a second way to do something that a button on screen or a gesture does too.
struct MobileCommands: Commands {
    /// The app's one window, so there is no focused scene to look for.
    let shell: SiteShellModel

    var body: some Commands {
        SidebarCommands()

        // Also takes the place of the system's New Window: the app has a single scene (v2.0 design §7).
        CommandGroup(replacing: .newItem) {
            Button("New Post") { shell.startNewPost() }
                .keyboardShortcut("n")
                .disabled(!shell.canStartNewPost)
            Button("Save Draft") { Task { await shell.saveDraft() } }
                .keyboardShortcut("s")
                .disabled(!shell.canSaveDraft)
        }

        CommandMenu("Site") {
            // One item that names what it will do, the way menus toggle a state.
            Button { shell.toggleEditSession() } label: {
                if shell.editingSite == nil { Text("Edit Site") } else { Text("Show Posts") }
            }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            .disabled(!shell.canToggleEditSession)
            Button("Stop Editing") { Task { await shell.stopEditing() } }
                .disabled(!shell.canStopEditing)

            Divider()

            Button { Task { await shell.publish() } } label: {
                switch shell.publishTarget {
                case .post: Text("Publish Post")
                case .site: Text("Publish Site…")
                }
            }
            .keyboardShortcut("p", modifiers: [.command, .shift])
            .disabled(!shell.canPublish)

            Divider()

            Button("Reload") { Task { await shell.reload() } }
                .keyboardShortcut("r")
                .disabled(!shell.canReload)
            // ⌃⌘←/⌃⌘→, as on the Mac: ⌘[ and ⌘] stay free for the block editor's indent.
            Button("Back") { shell.goBack() }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .control])
                .disabled(!shell.canGoBack)
            Button("Forward") { shell.goForward() }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .control])
                .disabled(!shell.canGoForward)
        }
    }
}
