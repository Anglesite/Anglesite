import AppKit
import SwiftUI
import AnglesiteCore

/// Help ▸ Help for This Website, and the command that changes the kind of website it is for.
struct SiteHelpCommands: Commands {
    @FocusedValue(\.siteWindowModel) private var model

    var body: some Commands {
        CommandGroup(after: .help) {
            Button("Help for This Website") {
                guard let model, let site = model.site else { return }
                Task { await model.kindPicker.showHelp(sourceDirectory: site.sourceDirectory) }
            }
            .disabled(model?.site?.isValid != true)

            Button("Kind of Website…") {
                guard let model, let site = model.site else { return }
                Task { await model.kindPicker.changeKind(sourceDirectory: site.sourceDirectory) }
            }
            .disabled(model?.site?.isValid != true)

            Divider()
        }
    }
}

extension SiteKindPickerModel {
    /// The model that a site window uses, with the app's own kinds and help book.
    static func forSiteWindow() -> SiteKindPickerModel {
        SiteKindPickerModel(
            loadCatalog: {
                guard let template = TemplateRuntime.resolve().url else { throw CocoaError(.fileNoSuchFile) }
                return try SiteKindCatalog.load(templateDirectory: template)
            },
            openHelp: { anchor in
                guard let anchor, let book = Bundle.main.object(forInfoDictionaryKey: "CFBundleHelpBookName") as? String
                else { return NSApp.showHelp(nil) }
                NSHelpManager.shared.openHelpAnchor(anchor, inBook: book)
            },
            log: { await LogCenter.shared.append(source: "help", stream: .stderr, text: $0) })
    }
}
