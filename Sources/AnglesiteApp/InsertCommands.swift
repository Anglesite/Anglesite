import AppKit
import SwiftUI
import UniformTypeIdentifiers
import AnglesiteBridgeCore
import AnglesiteCore

/// The Insert menu (menu-bar spec §2.4). Every item emits semantic HTML/MDX into the page
/// source: the menu is grammar, the editor is the pen. The blocks work in the page editor, and
/// those that Markdown has a mark for in a post too (#2831). The rest are PlannedItems.
struct InsertCommands: Commands {
    @FocusedValue(\.newContentActions) private var actions
    @FocusedValue(\.preview) private var preview

    /// The focused window's WYSIWYG canvas, when edit mode is on — source of `blockPalette` for
    /// the Component submenu below (#1225 Task 12). `nil` (no palette entries shown) whenever
    /// edit mode is off, same as `preview` itself being unfocused.
    private var wysiwygCanvas: WYSIWYGCanvasController? { preview?.wysiwygCanvas }

    /// The Markdown editor, when it has the keyboard: then a block goes in it, and not on the page
    /// beside it.
    private var markdownController: MarkdownEditorController? {
        if case .markdown(let box) = EditorFocusRegistry.shared.active { return box.value }
        return nil
    }

    /// The site's own block for a menu item, such as its video player.
    private func siteBlock(_ componentName: String) -> WYSIWYGSlashMenuItem? {
        wysiwygCanvas?.blockPalette.first { $0.componentName == componentName }?.item
    }

    /// One block of the menu, such as Heading 2. Gray where the editor that has the keyboard can't add it.
    private func block(_ title: LocalizedStringKey, _ item: WYSIWYGSlashMenuItem?) -> some View {
        block(Text(title), item)
    }

    private func block(_ title: Text, _ item: WYSIWYGSlashMenuItem?) -> some View {
        Button {
            guard let item else { return }
            if let markdownController {
                markdownController.insertBlock?(item.id)
            } else if let wysiwygCanvas {
                Task { await wysiwygCanvas.insertBlock(item) }
            }
        } label: {
            title
        }
        .disabled(item == nil || (markdownController == nil ? wysiwygCanvas == nil : !isInPosts(item)))
    }

    /// Whether Markdown has the block: not a block of the site, nor a description list.
    private func isInPosts(_ item: WYSIWYGSlashMenuItem?) -> Bool {
        guard let item, item.block.manifestName == nil else { return false }
        return item.id.hasPrefix("h") || WYSIWYGSlashMenuItems.textItems.contains { $0.id == item.id }
    }

    /// The owner's forms (#2946). Website ▸ Forms… makes them, so with none the item is gray.
    @ViewBuilder
    private var formMenu: some View {
        let forms = wysiwygCanvas?.blockPalette.filter { $0.componentName == WYSIWYGBlockPalette.formComponent } ?? []
        if forms.isEmpty {
            Button("Form") {}.disabled(true)
        } else {
            Menu("Form") {
                ForEach(forms) { entry in
                    Button { Task { await wysiwygCanvas?.insertBlock(entry.item) } } label: { Text(verbatim: entry.displayName) }
                }
            }
        }
    }

    /// One of the blocks that each site has, by its tag.
    private func textBlock(_ title: LocalizedStringKey, _ tag: String) -> some View {
        block(title, WYSIWYGSlashMenuItems.pageItems.first { $0.id == tag })
    }

    /// An element that comes with what it needs, such as a section with its heading. Gray where the page
    /// can't have it, and in a post, because Markdown has no mark for it.
    private func element(_ title: LocalizedStringKey, _ element: WYSIWYGPageElement) -> some View {
        Button(title) {
            guard let wysiwygCanvas else { return }
            Task { await wysiwygCanvas.add(element) }
        }
        .disabled(markdownController != nil || wysiwygCanvas?.canAdd(element) != true)
    }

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

        let descriptionFields = InsertImageDescriptionFields()
        panel.accessoryView = descriptionFields.view
        panel.isAccessoryViewDisclosed = true

        var licenseCheckbox: NSButton?
        var licensePopup: NSPopUpButton?
        var initialChoice = InsertImageLicenseChoice(isEnabled: false, catalogID: LicenseCatalog.entries[0].id)
        if !suppressesEmbedding {
            initialChoice = InsertImageLicenseChoice.initial(
                resolvedDefault: policy.resolvedLicense(for: collection),
                lastUsed: AppSettings.shared.lastUsedFileLicenseSelection)
            let (accessory, checkbox, popup) = makeLicenseAccessory(initial: initialChoice)
            panel.accessoryView = InsertImageDescriptionFields.stack(descriptionFields.view, above: accessory)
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

        let claimedType = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType
        guard let mimeType = SniffedFileType.imageType(of: bytes, claimed: claimedType) else {
            presentFailure(WYSIWYGDropFailure.notUsableImage)
            return
        }

        // While the page is edited, an SVG goes in as a drawing. The way below makes a pixel copy of it.
        if mimeType == UTType.svg.preferredMIMEType, let canvas = preview.wysiwygCanvas, let siteDirectory = preview.openSiteDirectory {
            if await !insertChosenDrawing(bytes, canvas: canvas, siteDirectory: siteDirectory) {
                presentFailure(WYSIWYGDropFailure.notUsableImage)
            }
            return
        }

        if !suppressesEmbedding, let checkbox = licenseCheckbox, let popup = licensePopup {
            let choice = InsertImageLicenseChoice(
                isEnabled: checkbox.state == .on,
                catalogID: popup.selectedItem?.representedObject as? String ?? initialChoice.catalogID)
            AppSettings.shared.lastUsedFileLicenseSelection = choice.persisted
            if let license = choice.resolvedLicense(),
               let type = UTType(mimeType: mimeType) {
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

        let dataURL = InsertImageEditBuilder.dataURL(bytes: bytes, mimeType: mimeType)
        let message = InsertImageEditBuilder.message(
            path: preview.activeRoute ?? "/",
            filename: fileName(of: url, claimedType: claimedType, type: mimeType),
            mimeType: mimeType,
            dataURL: dataURL,
            description: descriptionFields.answer
        )

        let reply = await preview.editRouter.apply(message)
        if reply.status != .applied {
            presentFailure(InsertImageFailure.notApplied(reply))
        }
    }

    /// The name to send with an image. The site keeps the original under this name, so an image with the
    /// extension of another kind gets its own: a JPEG with the name `photo.png` becomes `photo.jpeg`.
    nonisolated static func fileName(of url: URL, claimedType: String?, type: String) -> String {
        guard type != claimedType, let fileExtension = UTType(mimeType: type)?.preferredFilenameExtension else {
            return url.lastPathComponent
        }
        return url.deletingPathExtension().appendingPathExtension(fileExtension).lastPathComponent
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
                    WYSIWYGBlockMenuItems(canvas: canvas, groups: [.block, .effect])
                }
            }

            Divider()

            Menu("Sections") {
                element("Article", .article)
                element("Section", .section)
                element("Navigation", .nav)
                element("Sidebar", .aside)
                Divider()
                element("Header", .header)
                element("Footer", .footer)
                element("Heading Group", .hgroup)
                Divider()
                element("Search", .search)
            }
            element("Figure", .figure)

            Menu("Heading") {
                block("Heading 1", WYSIWYGSlashMenuItems.heading(1))
                block("Heading 2", WYSIWYGSlashMenuItems.heading(2))
                block("Heading 3", WYSIWYGSlashMenuItems.heading(3))
                block("Heading 4", WYSIWYGSlashMenuItems.heading(4))
                block("Heading 5", WYSIWYGSlashMenuItems.heading(5))
                block("Heading 6", WYSIWYGSlashMenuItems.heading(6))
            }

            textBlock("Paragraph", "p")
            textBlock("Horizontal Rule", "hr")
            textBlock("Preformatted Text", "pre")
            textBlock("Blockquote", "blockquote")
            block(
                Text(verbatim: WYSIWYGSlashMenuItems.title(of: "address")),
                WYSIWYGSlashMenuItems.pageItems.first { $0.id == "address" })

            Menu("List") {
                textBlock("Ordered", "ol")
                textBlock("Unordered", "ul")
                textBlock("Description", "dl")
                Divider()
                PlannedItem("List Item")
            }

            Divider()

            textBlock("Table", "table")
            Button("Image…") {
                guard let preview else { return }
                Task { await InsertCommands.insertImage(into: preview) }
            }
            .disabled(preview == nil)
            Button("Drawing…") { Task { await wysiwygCanvas?.addDrawing() } }
                .disabled(markdownController != nil || wysiwygCanvas == nil)
            block("Video", siteBlock("VideoPlayer"))
            block("Audio", siteBlock("AudioPlayer"))
            block("Image Gallery", siteBlock("Gallery"))
            formMenu

            Divider()

            Button("Line Break") { wysiwygCanvas?.insertLineBreak() }
                .disabled(markdownController != nil || wysiwygCanvas?.isEditingText != true)
            Button("Line Break Opportunity") { wysiwygCanvas?.insertWordBreak() }
                .disabled(markdownController != nil || wysiwygCanvas?.isEditingText != true)
                .help("A place where a long word can go on in the next line, only when the line is full.")
            PlannedItem("Highlight")
            PlannedItem("Comment", shortcut: "k", modifiers: [.command, .shift])

            Divider()

            PlannedItem("Image Playground…")
            PlannedItem("Web Video…")
            PlannedItem("Import from Phone")
            PlannedItem("Record Audio…")

            Divider()

            Button("Equation…") {
                if let markdownController {
                    markdownController.presentEquation?()
                } else {
                    Task { await wysiwygCanvas?.editEquation() }
                }
            }
            .keyboardShortcut("e", modifiers: [.command, .option])
            .disabled(markdownController.map { $0.presentEquation == nil } ?? (wysiwygCanvas == nil))

            Menu("Advanced") {
                block("Embed", siteBlock("Embed"))
                element("Details & Summary", .details)
                element("Dialog", .dialog)
                element("Progress Bar", .progress)
                element("Meter", .meter)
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
