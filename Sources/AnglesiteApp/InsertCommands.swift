import AppKit
import SwiftUI
import UniformTypeIdentifiers
import AnglesiteCore

/// The Insert menu (menu-bar spec §2.4). Every item emits semantic HTML/MDX into the page
/// source through the Component Editor write path (#496) — the menu is grammar, the editor
/// is the pen — so the whole menu enables wholesale when that write path lands. Until then
/// everything but New Component… is a PlannedItem. Rich blocks (Table…Navigation) are flat
/// disabled items here; their variant submenus arrive with the component library.
struct InsertCommands: Commands {
    @FocusedValue(\.newContentActions) private var actions
    @FocusedValue(\.preview) private var preview

    /// The focused window's WYSIWYG canvas, when edit mode is on — source of `blockPalette` for
    /// the Component submenu below (#1225 Task 12). `nil` (no palette entries shown) whenever
    /// edit mode is off, same as `preview` itself being unfocused.
    private var wysiwygCanvas: WYSIWYGCanvasController? { preview?.wysiwygCanvas }

    /// `Insert ▸ Image…`'s action: pick a file, write it through the same `insert-image` op the
    /// preview pane's native `.onDrop` (drop away from any picture, #1588) uses, via the focused
    /// window's real `MCPApplyEditRouter` (`preview.editRouter` — shared with the block editor's
    /// image drop and the Component Editor, per `SiteWindowModel.makeComponentEditorContext`'s
    /// doc comment).
    @MainActor
    private static func insertImage(into preview: PreviewModel) async {
        let route = preview.activeRoute ?? "/"
        let collection = LicensableCollection(routePath: route)

        var policy = LicensingPolicy()
        if let sourceDirectory = preview.openSiteDirectory {
            policy = (try? LicensingStore(sourceDirectory: sourceDirectory).load()) ?? LicensingPolicy()
        }
        let suppressesEmbedding = policy.suppressesFileEmbedding(for: collection)

        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]
        panel.prompt = String(localized: "Insert")
        panel.message = String(localized: "Choose an image to insert into this page.")

        var licenseCheckbox: NSButton?
        var licensePopup: NSPopUpButton?
        var initialChoice = InsertImageLicenseChoice(isEnabled: false, catalogID: LicenseCatalog.entries[0].id)
        if !suppressesEmbedding {
            initialChoice = InsertImageLicenseChoice.initial(
                resolvedDefault: policy.resolvedLicense(for: collection),
                lastUsed: AppSettings.shared.lastUsedFileLicenseSelection)
            let (accessory, checkbox, popup) = makeLicenseAccessory(initial: initialChoice)
            panel.accessoryView = accessory
            licenseCheckbox = checkbox
            licensePopup = popup
        }

        guard panel.runModal() == .OK, let url = panel.url else { return }

        var bytes: Data
        do {
            bytes = try Data(contentsOf: url)
        } catch {
            presentFailure(InsertImageFailure.unreadable(error))
            return
        }

        if !suppressesEmbedding, let checkbox = licenseCheckbox, let popup = licensePopup {
            let choice = InsertImageLicenseChoice(
                isEnabled: checkbox.state == .on,
                catalogID: popup.selectedItem?.representedObject as? String ?? initialChoice.catalogID)
            AppSettings.shared.lastUsedFileLicenseSelection = choice.persisted
            if let license = choice.resolvedLicense(),
               let type = UTType(filenameExtension: url.pathExtension) {
                do {
                    let result = try LicenseMetadataEmbedder.embed(license, into: bytes, type: type)
                    if case .embedded(let embeddedData) = result {
                        bytes = embeddedData
                    }
                } catch {
                    presentFailure(InsertImageFailure.licenseNotEmbedded(error))
                    return
                }
            }
        }

        let mimeType = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        let dataURL = InsertImageEditBuilder.dataURL(bytes: bytes, mimeType: mimeType)
        let message = InsertImageEditBuilder.message(
            path: preview.activeRoute ?? "/",
            filename: url.lastPathComponent,
            mimeType: mimeType,
            dataURL: dataURL
        )

        let reply = await preview.editRouter.apply(message)
        if reply.status != .applied {
            presentFailure(InsertImageFailure.notApplied(reply))
        }
    }

    /// Builds the `NSOpenPanel` accessory view for the attach-time license picker (#999): a
    /// checkbox plus a popup of catalog licenses, following the same plain-`NSView`-with-AppKit-
    /// controls idiom `SiteActions.exportSource(of:)` uses for its "Include Git history"
    /// checkbox — no `NSHostingView`/SwiftUI needed for a control this simple, and it keeps this
    /// file's only new AppKit surface consistent with the one other accessory view in the app.
    @MainActor
    private static func makeLicenseAccessory(
        initial: InsertImageLicenseChoice
    ) -> (view: NSView, checkbox: NSButton, popup: NSPopUpButton) {
        let checkbox = NSButton(
            checkboxWithTitle: String(localized: "Embed a license in this file"), target: nil, action: nil)
        checkbox.state = initial.isEnabled ? .on : .off
        checkbox.frame = NSRect(x: 12, y: 32, width: 280, height: 20)

        let popup = NSPopUpButton(frame: NSRect(x: 12, y: 4, width: 280, height: 24), pullsDown: false)
        for entry in LicenseCatalog.entries {
            let item = NSMenuItem(title: entry.name, action: nil, keyEquivalent: "")
            item.representedObject = entry.id
            popup.menu?.addItem(item)
        }
        if let index = LicenseCatalog.entries.firstIndex(where: { $0.id == initial.catalogID }) {
            popup.selectItem(at: index)
        }

        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 304, height: 60))
        accessory.addSubview(checkbox)
        accessory.addSubview(popup)
        return (accessory, checkbox, popup)
    }

    /// The owner summary as the alert text; the raw reason behind Show Details (#2292).
    @MainActor
    private static func presentFailure(_ failure: OwnerFacingCopy.Failure) {
        FailureAlert.present(title: String(localized: "Couldn't Insert the Image"), failure: failure)
    }

    var body: some Commands {
        CommandMenu("Insert") {
            Menu("Component") {
                PlannedItem("Component Gallery…")

                Button("New Component…") {
                    actions?.newComponent()
                }
                .disabled(actions == nil)

                if let canvas = wysiwygCanvas {
                    Divider()
                    ForEach(canvas.blockPalette) { entry in
                        Button(entry.displayName) {
                            Task { await canvas.insertBlock(entry) }
                        }
                    }
                }
            }

            Divider()

            PlannedItem("Article")
            PlannedItem("Section")
            PlannedItem("Figure")

            Menu("Heading") {
                PlannedItem("Heading 1")
                PlannedItem("Heading 2")
                PlannedItem("Heading 3")
                PlannedItem("Heading 4")
                PlannedItem("Heading 5")
                PlannedItem("Heading 6")
            }

            PlannedItem("Paragraph")
            PlannedItem("Horizontal Rule")
            PlannedItem("Preformatted Text")
            PlannedItem("Blockquote")

            Menu("List") {
                PlannedItem("Ordered")
                PlannedItem("Unordered")
                PlannedItem("Association")
                Divider()
                PlannedItem("List Item")
            }

            Divider()

            PlannedItem("Table")
            Button("Image…") {
                guard let preview else { return }
                Task { await InsertCommands.insertImage(into: preview) }
            }
            .disabled(preview == nil)
            PlannedItem("Video")
            PlannedItem("Audio")
            PlannedItem("Image Gallery")
            PlannedItem("Form")
            PlannedItem("Navigation")

            Divider()

            PlannedItem("Highlight")
            PlannedItem("Comment", shortcut: "k", modifiers: [.command, .shift])

            Divider()

            PlannedItem("Image Playground…")
            PlannedItem("Web Video…")
            PlannedItem("Import from Phone")
            PlannedItem("Record Audio…")

            Divider()

            PlannedItem("Equation…", shortcut: "e", modifiers: [.command, .option])

            Menu("Advanced") {
                PlannedItem("Script")
                PlannedItem("Canvas")
                PlannedItem("Inline Frame")
                PlannedItem("Embed")
                PlannedItem("Details & Summary")
                PlannedItem("Dialog")
                PlannedItem("Custom Element…")
            }

            Divider()

            PlannedItem("Choose…", shortcut: "v", modifiers: [.command, .shift])
        }
    }
}

/// The owner copy for Insert ▸ Image… failures (#2292), kept out of the AppKit modal path so
/// tests can pin it. Each summary says what happened and the next step; the raw reason is only
/// in `detail`, behind the alert's Show Details button.
enum InsertImageFailure {
    /// The chosen file couldn't be read. Nothing was written yet.
    static func unreadable(_ error: any Error) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't open that image file."),
            safe: String(localized: "Your page is unchanged."),
            next: String(localized: "Choose the image again, or pick a different file."),
            error: error)
    }

    /// The license couldn't be embedded in the image's metadata. Nothing was written yet, and
    /// unchecking “Embed a license in this file” skips this step.
    static func licenseNotEmbedded(_ error: any Error) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't add the license to that image."),
            safe: String(localized: "Your page is unchanged."),
            next: String(localized: "Uncheck “Embed a license in this file” and insert the image again, or pick a different image."),
            error: error)
    }

    /// The edit router didn't apply the insert. No "what is safe" sentence: the router may have
    /// copied the image into the site before the page edit failed, so "your page is unchanged"
    /// can't be promised. A retry can then leave a second, unused copy in `public/images`.
    /// #2334 removed that leftover copy for a picture dragged onto the preview
    /// (`insertDroppedImage`); this menu's copy is made by the edit router, which still keeps it.
    static func notApplied(_ reply: EditReply) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.Failure(
            summary: OwnerPhrasing.compose(
                happened: String(localized: "Anglesite couldn't add the image to this page."),
                next: String(localized: "Try again.")),
            detail: "\(reply.status.rawValue): \(reply.message ?? "no reason given")")
    }
}
