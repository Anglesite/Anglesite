import SwiftUI
import WebKit
import AnglesiteCore

/// Inline editor for a navigator-selected file. `EditorKind.resolve` picks the editor per file:
/// plain text for most files, a dedicated `PlistEditorView`-backed case for `.plist`, and the
/// two-pane `ComponentEditorView` (outline + canvas) for `.astro` components when
/// `componentEditor` is available. State lives in `FileEditorModel` (owned by `SiteWindow`) so
/// navigating away can auto-save and the buffer survives the Preview/Editor toggle. All IO is
/// async/off-main in the model.
struct MainPaneEditorView: View {
    @Bindable var model: FileEditorModel
    /// The window-owned Component Editor model (#714 slice 3); non-nil once
    /// `SiteWindowModel.ensureComponentEditorLoaded()` has run for this file. `nil` falls back to
    /// the plain text editor (first frame before activation, or no site window wiring, e.g.
    /// previews).
    var componentEditor: ComponentEditorModel? = nil
    /// Bubbles the component harness canvas's webview up to the window (for the inspector's
    /// scrub preview). nil when unused (previews/tests).
    var onCanvasWebView: ((WKWebView?) -> Void)? = nil
    /// Returns the main pane to the canvas (#714 v2 slice 2's Done chrome).
    var onDone: () -> Void = {}
    @Environment(\.controlActiveState) private var controlActiveState
    @FocusState private var isPlainTextEditorFocused: Bool
    /// The raw text editor is a developer tool (#1964, D1); with it off, a `.text` file shows
    /// `managedFilePlaceholder` instead. The plist, markdown and component editors are owner
    /// surfaces and never consult this.
    @AppStorage(AppSettings.Key.developerToolsEnabled) private var developerToolsEnabled: Bool = false

    private var developerTools: DeveloperToolsVisibility {
        DeveloperToolsVisibility(settingEnabled: developerToolsEnabled)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let saveError = model.saveError {
                saveFailureNotice(saveError)
                Divider()
            }
            Group {
                if let loadError = model.loadError {
                    ContentUnavailableView {
                        Label("Can't open \(model.file.name)", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(loadError)
                        if let detail = model.loadErrorDetail { FailureDetailsView(detail: detail) }
                    } actions: {
                        Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([model.file.url]) }
                    }
                } else if model.isLoading {
                    ProgressView().controlSize(.small)
                } else {
                    switch EditorKind.resolve(for: model.file) {
                    case .plist:
                        plainTextEditor
                    case .text:
                        if developerTools.showsEditor(.text) {
                            plainTextEditor
                        } else {
                            managedFilePlaceholder
                        }
                    case .markdown:
                        MarkdownTextView(
                            text: $model.text,
                            controller: model.markdownController,
                            documentId: model.file.id
                        )
                    case .component:
                        if let componentEditor {
                            ComponentEditorView(
                                model: componentEditor, fileEditor: model,
                                onWebView: onCanvasWebView)
                        } else if developerTools.showsCodeEditors {
                            // Brief loading-state fallback before `componentEditor` finishes
                            // activating (#1285) — reuses the same wiring and `isFindPresented`
                            // flag as the `.text`/`.plist` case above rather than its own state,
                            // since it's the same file and the real Source pane takes over once
                            // loaded.
                            plainTextEditor
                        } else {
                            // Same brief state without developer tools: the raw source must not
                            // flash past an owner who can't otherwise see it (#1964).
                            ProgressView().controlSize(.small)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // Load off-main when the file changes; re-fires for a new file id.
        .task(id: model.file.id) { await model.load() }
        // Announce every failed save, a repeat included: a leave attempt (Done, a Navigator click)
        // that fails again otherwise changes nothing on screen (#2292 review).
        .onChange(of: model.saveFailureCount) {
            if let saveError = model.saveError {
                AccessibilityNotification.Announcement(saveError).post()
            }
        }
        // Re-check the file when the window regains focus — chat/canvas/CLI may have written it.
        .onChange(of: controlActiveState) { _, new in
            if new == .key { Task { await model.checkExternalChange() } }
        }
        // ⌘S is File ▸ Save (SaveCommands), which saves via SiteWindowModel.saveAllEdits() — no
        // per-view hidden shortcut button (it double-registered ⌘S alongside the inspector's, #509).
        .alert("\(model.file.name) changed on disk", isPresented: conflictBinding) {
            // Each button is solely responsible for resolving the conflict; the binding's setter has
            // NO side effect, so a system-initiated dismissal can't silently pick "Keep" (or race the
            // "Reload" action and clear the disk contents before it reads them).
            Button("Keep My Changes", role: .cancel) { model.keepMyChanges() }
            Button("Reload from Disk") { Task { await model.reloadFromDisk() } }
        } message: {
            Text("Another tool edited this file while you had unsaved changes.")
        }
    }

    /// The plain-text `TextEditor` with `.findNavigator`/`EditorFocusRegistry` wiring, shared by
    /// the `.text`/`.plist` case and the `.component` case's pre-load fallback (#1285) — both show
    /// the same file's text, so ⌘F should work identically in either.
    private var plainTextEditor: some View {
        TextEditor(text: $model.text)
            .font(.system(.body, design: .monospaced))
            .scrollContentBackground(.hidden)
            .findNavigator(isPresented: $model.isFindPresented)
            .focused($isPlainTextEditorFocused)
            .id(model.file.id)
            .onChange(of: isPlainTextEditorFocused) { _, focused in
                if focused {
                    EditorFocusRegistry.shared.activate(
                        .plainText(isPresented: $model.isFindPresented), token: ObjectIdentifier(model))
                } else {
                    EditorFocusRegistry.shared.resign(token: ObjectIdentifier(model))
                }
            }
    }

    /// What an owner sees when a raw build/config file is opened with developer tools off: the
    /// file is Anglesite's to manage, and hand-editing it is a developer tool with one place to
    /// turn it on. The header above still names the file, so this copy doesn't repeat the path.
    private var managedFilePlaceholder: some View {
        ContentUnavailableView {
            Label("Managed by Anglesite", systemImage: "wrench.and.screwdriver")
        } description: {
            Text("This file is part of how your site is built, and Anglesite takes care of it for you. Editing it by hand is a developer tool — turn on Show Developer Tools in Settings ▸ Advanced to open it.")
        } actions: {
            SettingsLink { Text("Open Settings…") }
        }
    }

    /// A failed save keeps the editor (and the unsaved text) on screen, so the failure shows as a
    /// notice above it rather than replacing it (#2292). It clears on the next successful save,
    /// and Discard Changes is the way out when the save keeps failing. Same "Couldn't Save
    /// Changes" headline as the inspector's `SaveFailureBanner` (#2317).
    private func saveFailureNotice(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Couldn't Save Changes").bold()
                    Text(message)
                }
                // One VoiceOver item: "Couldn't Save Changes. <message>".
                .accessibilityElement(children: .combine)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            }
            .font(.callout)
            HStack {
                Button("Discard Changes") { model.discardUnsavedChanges() }
                    .controlSize(.small)
                if let detail = model.saveErrorDetail { FailureDetailsView(detail: detail) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
    }

    private var header: some View {
        MainPaneTakeoverHeader(systemImage: "doc.text", onDone: onDone) {
            Text(verbatim: model.file.name)
        } accessory: {
            // Whether the edits are saved shows in the toolbar's save status (#2289), not a
            // color-only dot here.
            Button("Save") { Task { await model.save() } }
                .disabled(!model.isDirty)
        }
    }

    /// Read-only presentation: the get reflects model state, the set is a no-op. Conflict resolution
    /// happens exclusively in the two alert button actions — never as a binding side effect.
    private var conflictBinding: Binding<Bool> {
        Binding(get: { model.conflictDiskContents != nil }, set: { _ in })
    }
}
