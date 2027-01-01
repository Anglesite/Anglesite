import SwiftUI

/// The Page menu (menu-bar spec §2.5): page-scoped creation and chrome. New Page owns ⌘N —
/// the everyday create action gets the fast key (Xcode convention); New Site is ⇧⌘N in File.
/// Edit Header/Footer and Styles are editor-gated placeholders; typed collections and the
/// feed directory are app/subsystem-gated (spec §2.5, §4.6).
struct PageCommands: Commands {
    @FocusedValue(\.newContentActions) private var actions
    /// The focused site window, for page actions that need the whole site (#2556).
    @FocusedValue(\.siteWindowModel) private var model

    var body: some Commands {
        CommandMenu("Page") {
            Button("New Page…") {
                actions?.newPage()
            }
            .keyboardShortcut("n")
            .disabled(actions == nil)

            Button("New Post…") {
                actions?.newPost?()
            }
            .disabled(actions?.newPost == nil)

            Button("New Link Post…") {
                actions?.newLinkPost?()
            }
            .disabled(actions?.newLinkPost == nil)

            // A product, a dish, a service or a plan, with its price.
            Button("New Item…") {
                actions?.newItem?()
            }
            .disabled(actions?.newItem == nil)

            Divider()

            // #2556: a branded QR code for the page in the preview, pointing at its public URL.
            Button("QR Code for This Page…") { model?.openQRCodeForCurrentPage() }
                .disabled(model?.canMakeQRCode != true)
            // #2947: the page in the inspector and the same page in another language.
            Button("Add Translation…") { model?.addTranslation() }
                .disabled(model?.translatablePage == nil)
            Button("Draft a Translation…") { model?.draftTranslation() }
                .disabled(model?.canDraftTranslation != true)

            Divider()

            PlannedItem("Edit Header")
            PlannedItem("Edit Footer")

            Divider()

            PlannedItem("Styles…")

            Menu("Collections") {
                Button("New Collection…") {
                    actions?.newCollection?()
                }
                .disabled(actions?.newCollection == nil)

                // Typed collections (content-type registry, #335) replace the generic
                // sheet when they land — spec §2.5.
                PlannedItem("New Blog…")
                PlannedItem("New Podcast…")

                Divider()

                PlannedItem("Add RSS Feed to Directory")
                PlannedItem("Remove RSS Feed")
            }
        }
    }
}
