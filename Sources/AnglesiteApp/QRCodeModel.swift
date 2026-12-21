import AppKit
import AnglesiteCore
import SwiftUI
import UniformTypeIdentifiers

/// State for the QR Codes sheet (#2556): the site's saved codes, the code being edited, its
/// preview, and the scan check that gates export.
///
/// Opened from Page ▸ QR Code for This Page… (a code for the page in the preview) and Website ▸
/// QR Codes… (the saved list). Codes always point at the site's public URL, never the preview.
@MainActor
@Observable
final class QRCodeModel {
    /// Export file types.
    enum ExportFormat: String, CaseIterable, Identifiable {
        case svg, pdf, png
        var id: String { rawValue }
        var label: String {
            switch self {
            case .svg: return String(localized: "SVG (web)")
            case .pdf: return String(localized: "PDF (print)")
            case .png: return String(localized: "PNG (image)")
            }
        }
        var contentType: UTType {
            switch self {
            case .svg: return .svg
            case .pdf: return .pdf
            case .png: return .png
            }
        }
    }

    var sheetPresented = false
    /// The saved codes, in the owner's order.
    private(set) var entries: [QRCodesStore.Entry] = []
    /// The code being edited. It joins `entries` on Save. The sheet calls ``refresh()`` when it
    /// changes.
    var draft = QRCodesStore.Entry()
    /// Whether the draft is already in `entries`.
    var draftIsSaved: Bool { entries.contains { $0.id == draft.id } }
    /// The draft as it was last opened, chosen or saved, to tell whether it has unsaved edits.
    private(set) var baseline = QRCodesStore.Entry()
    /// Whether the draft has edits that are not saved.
    var hasUnsavedChanges: Bool { draft != baseline }
    /// The parts of the draft that change the code itself. The name changes only the list and
    /// the file name, so editing it does not re-run the scan check.
    var codeInputs: QRCodesStore.Entry {
        var inputs = draft
        inputs.name = ""
        return inputs
    }
    /// Set when `qr-codes.json` exists but can't be read. Saving would replace it, so Save and
    /// Delete refuse until the sheet is opened again on a readable file. `refresh()` never clears it.
    private(set) var savedCodesUnreadable = false

    /// The site's public URL, or `nil` before the first publish.
    private(set) var siteURL: String?
    private(set) var design: QRCodeDesign?
    private(set) var targetURL: URL?
    private(set) var previewImage: NSImage?
    private(set) var scanResult: QRCodeScanResult?
    /// The site's saved UTM codes (#1092), offered as tags for the code.
    private(set) var utmCampaigns: [UTMCodesStore.Campaign] = []
    private(set) var hasLogo = false
    /// Owner copy for the last failure, or `nil`.
    private(set) var failureMessage: String?
    /// Owner copy for the last action that worked, for example "Added to your website", or `nil`.
    private(set) var noticeMessage: String?

    private var brand = QRCodeStyle()
    private var logoImage: CGImage?
    private var logoFile: (data: Data, mimeType: String)?
    private var currentSite: CurrentSite?
    /// Where brand values come from. A seam so the `DESIGN.md` source (#2555) can replace
    /// `global.css` without touching this model.
    private let tokenSource: (URL) -> any QRBrandTokenSource

    init(tokenSource: @escaping (URL) -> any QRBrandTokenSource = { GlobalCSSBrandTokenSource(sourceDirectory: $0) }) {
        self.tokenSource = tokenSource
    }

    /// Threaded from `SiteWindowModel.loadAndStart`, like the other sheet models.
    func configure(site: CurrentSite) {
        currentSite = site
    }

    var canOpen: Bool { currentSite != nil }

    /// Whether the code is safe to export: it has a public URL, passes the scan rules, and read
    /// back as the right URL at both sizes.
    var canExport: Bool {
        guard let design, let scanResult else { return false }
        return design.problems.isEmpty && scanResult.passes
    }

    /// Opens the sheet. With a route, edits the saved code for that page, or starts a new one;
    /// without, edits the first saved code, or starts one for the home page.
    func open(route: String?) {
        guard let site = currentSite else { return }
        loadSiteState(site)
        if let route {
            draft = entries.first { $0.route == route } ?? newEntry(route: route)
        } else {
            draft = entries.first ?? newEntry(route: "/")
        }
        baseline = draft
        refresh()
        sheetPresented = true
    }

    func newCode() {
        draft = newEntry(route: "/")
        baseline = draft
    }

    func select(_ entry: QRCodesStore.Entry) {
        draft = entry
        baseline = draft
    }

    /// Adds UTM tags to the draft, or removes them. New tags default to `qr` / `print` and the
    /// code's name as the campaign.
    func setTagsScans(_ on: Bool) {
        if on {
            let stem = BrandedQRCodeMaker.fileStem(for: draft)
            draft.utm = draft.utm ?? QRCodeUTMTags(campaign: stem.hasSuffix("-qr") ? String(stem.dropLast(3)) : stem)
        } else {
            draft.utm = nil
        }
    }

    func useCampaign(_ campaign: UTMCodesStore.Campaign) {
        draft.utm = QRCodeUTMTags(campaign)
    }

    /// Makes the draft a code the owner can change after printing, or a plain code that opens the
    /// page directly. A code turned on again gets back the short link it had last; a new one gets a
    /// short link from its name. Saving keeps a short link that was turned off working, for
    /// printed copies.
    func setChangeable(_ on: Bool) {
        if on {
            let taken = Set(entries.filter { $0.id != draft.id }.flatMap(\.allShortPaths))
            draft.shortPath = draft.shortPath
                ?? draft.retiredShortPaths?.last
                ?? QRCodeShortLinks.suggestedPath(for: draft, taken: taken)
        } else {
            draft.shortPath = nil
        }
    }

    /// The part of the draft's short link after `/q/`, for the sheet's field.
    var shortLinkName: String {
        get {
            let path = draft.shortPath ?? ""
            return path.hasPrefix(QRCodeShortLinks.folder) ? String(path.dropFirst(QRCodeShortLinks.folder.count)) : path
        }
        set {
            draft.shortPath = QRCodeShortLinks.folder + newValue.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// Short links the saved code used before, which still go to its page for printed copies.
    var olderShortLinks: [String] {
        (entries.first { $0.id == draft.id }?.allShortPaths ?? []).filter { $0 != draft.shortPath }
    }

    /// What the owner loses by deleting a code, or `nil` when it can go without asking: printed
    /// copies of a changeable code stop working, and its image stays in the website.
    func deleteWarning(for entry: QRCodesStore.Entry) -> String? {
        var lines: [String] = []
        if !entry.allShortPaths.isEmpty {
            lines.append(String(localized: "Printed copies of this code stop working after you publish your site."))
        }
        if let site = currentSite, QRCodeSiteAsset.exists(for: entry, sourceDirectory: site.sourceDirectory) {
            let path = QRCodeSiteAsset.servedPath(for: entry)
            lines.append(String(localized: "Its image stays in your website at \(path), so pages that show it keep working."))
        }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }

    /// Where a changeable code sends a scan now: the page with its tags, for example
    /// `/menu?utm_source=qr`. `nil` for a plain code.
    var redirectDestination: String? {
        guard draft.shortPath != nil else { return nil }
        return QRCodeTarget.sitePath(route: draft.route, tags: draft.utm)
    }

    /// Whether the draft's short link can't be used, so the code can't be made.
    var shortPathIsInvalid: Bool {
        guard let shortPath = draft.shortPath else { return false }
        return QRCodeShortLinks.normalizedPath(shortPath) == nil
    }

    /// Saves the draft into `Source/qr-codes.json`.
    @discardableResult
    func saveDraft() -> Bool {
        guard let site = currentSite, !savedCodesUnreadable else { return false }
        var updated = entries
        if let index = updated.firstIndex(where: { $0.id == draft.id }) {
            updated[index] = draft
        } else {
            updated.append(draft)
        }
        guard write(updated, site: site) else { return false }
        // Keep the trimmed, saved form, so the draft has no unsaved edits now.
        if let saved = entries.first(where: { $0.id == draft.id }) { draft = saved }
        baseline = draft
        // Keep the code's image in the website the same as the code.
        if QRCodeSiteAsset.exists(for: draft, sourceDirectory: site.sourceDirectory) {
            refresh()
            if canExport { addToWebsite() }
        }
        return true
    }

    /// Done: saves edits first, so closing the sheet never drops them.
    ///
    /// - Returns: Whether the sheet may close; `false` when the save failed and its message is
    ///   showing.
    func finish() -> Bool {
        hasUnsavedChanges ? saveDraft() : true
    }

    func delete(_ entry: QRCodesStore.Entry) {
        guard let site = currentSite, !savedCodesUnreadable else { return }
        let updated = entries.filter { $0.id != entry.id }
        guard write(updated, site: site) else { return }
        if draft.id == entry.id {
            draft = updated.first ?? newEntry(route: "/")
            baseline = draft
        }
    }

    /// Re-makes the design, preview and scan check from the draft.
    func refresh() {
        design = nil
        targetURL = nil
        previewImage = nil
        scanResult = nil
        noticeMessage = nil
        guard !shortPathIsInvalid else {
            failureMessage = String(localized: "Type a short link after /q/. Use only letters, numbers, dashes and slashes.")
            return
        }
        // Make the code from the short link as it will be saved, for example `/q/menu`, not `q/menu/`.
        var entry = draft
        entry.shortPath = draft.shortPath.flatMap(QRCodeShortLinks.normalizedPath)
        do {
            let url = try BrandedQRCodeMaker.targetURL(siteURL: siteURL, entry: entry)
            targetURL = url
            let made = try BrandedQRCodeMaker.design(siteURL: siteURL, entry: entry, brand: brand,
                                                     hasLogoImage: logoImage != nil)
            design = made
            if let image = QRCodeRasterRenderer.image(layout: made.layout, style: made.style,
                                                      logo: made.layout.logoRect == nil ? nil : logoImage,
                                                      pixelsPerModule: 6) {
                previewImage = NSImage(cgImage: image, size: NSSize(width: image.width / 2, height: image.height / 2))
            }
            scanResult = QRCodeScanCheck.check(made, logo: made.layout.logoRect == nil ? nil : logoImage)
            failureMessage = nil
        } catch BrandedQRCodeError.notPublished {
            failureMessage = String(localized: "Publish your site first. A QR code must open your public website, not the preview on this Mac.")
        } catch BrandedQRCodeError.invalidURL {
            failureMessage = String(localized: "This page's address isn't valid. Check that it starts with /.")
        } catch QRCodeEncodingError.generationFailed {
            failureMessage = String(localized: "This address is too long for a QR code. Try it without the UTM tags.")
        } catch {
            failureMessage = String(localized: "Couldn't make the QR code.")
        }
    }

    /// The owner-facing problems that block export, in plain words.
    var problemMessages: [String] {
        var messages = (design?.problems ?? []).map(Self.message(for:))
        if let scanResult, !scanResult.fullSizeReads {
            messages.append(String(localized: "The code didn't scan in the check. Try plain squares or turn off the logo."))
        } else if let scanResult, !scanResult.smallPrintReads {
            messages.append(String(localized: "The code didn't scan at its smallest print size. Try plain squares, turn off the logo, or remove the UTM tags."))
        }
        return messages
    }

    static func message(for problem: QRCodeProblem) -> String {
        switch problem {
        case .unreadableColor:
            return String(localized: "One of the colors can't be checked. The code uses black and white instead.")
        case .invertedColors:
            return String(localized: "The code is lighter than its background. Many phones can't scan that.")
        case .lowContrast:
            return String(localized: "The code's color is too close to its background to scan reliably.")
        case .quietZoneTooSmall:
            return String(localized: "The margin around the code is too small to scan reliably.")
        case .logoTooLarge:
            return String(localized: "The logo covers too much of the code to scan reliably.")
        }
    }

    /// The smallest advised print width, for the sheet's hint.
    var smallestPrintWidth: String? {
        guard let design else { return nil }
        let formatter = MeasurementFormatter()
        formatter.unitOptions = .providedUnit
        formatter.numberFormatter.maximumFractionDigits = 1
        return formatter.string(from: Measurement(value: design.smallestPrintCentimeters, unit: UnitLength.centimeters))
    }

    // MARK: - Export

    /// The exported file's bytes. PNG is 1024 px across the code; PDF is 5 cm across the code
    /// (vector, so it prints at any size); SVG is vector too.
    func exportData(_ format: ExportFormat) -> Data? {
        guard canExport, let design else { return nil }
        let logo = design.layout.logoRect == nil ? nil : logoImage
        switch format {
        case .svg:
            let dataURL = logoFile.map { QRCodeSVGRenderer.dataURL(for: $0.data, mimeType: $0.mimeType) }
            return Data(QRCodeSVGRenderer.svg(layout: design.layout, style: design.style, logoDataURL: dataURL,
                                              pixelsPerModule: 10, title: design.payload).utf8)
        case .pdf:
            let points = 5 / 2.54 * 72
            return QRCodeRasterRenderer.pdfData(layout: design.layout, style: design.style, logo: logo,
                                                pointsPerModule: points / design.codeSideInModules)
        case .png:
            return QRCodeRasterRenderer.pngData(layout: design.layout, style: design.style, logo: logo,
                                                pixelsPerModule: QRCodeScanCheck.fullSizePixels / design.codeSideInModules)
        }
    }

    func export(_ format: ExportFormat) {
        guard let data = exportData(format) else { return }
        let panel = NSSavePanel()
        panel.title = String(localized: "Export QR Code")
        panel.nameFieldStringValue = BrandedQRCodeMaker.fileStem(for: draft) + "." + format.rawValue
        panel.allowedContentTypes = [format.contentType]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            failureMessage = String(localized: "Couldn't save the QR code file.")
        }
    }

    /// Saves the code as an SVG into the site, so the owner can put it on a page. The site serves
    /// it at `/qr/<name>.svg` after the next publish.
    func addToWebsite() {
        guard let site = currentSite, let data = exportData(.svg), let svg = String(data: data, encoding: .utf8) else { return }
        do {
            try QRCodeSiteAsset.write(svg: svg, for: draft, sourceDirectory: site.sourceDirectory)
            let path = QRCodeSiteAsset.servedPath(for: draft)
            failureMessage = nil
            noticeMessage = String(localized: "Added to your website at \(path). It appears there after you publish.")
        } catch {
            noticeMessage = nil
            failureMessage = String(localized: "Couldn't add the QR code to your website.")
        }
    }

    func copyToPasteboard() {
        guard let png = exportData(.png), let svg = exportData(.svg) else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        pasteboard.setData(svg, forType: NSPasteboard.PasteboardType(UTType.svg.identifier))
    }

    // MARK: - Private

    private func newEntry(route: String) -> QRCodesStore.Entry {
        let name = route == "/" ? String(localized: "Home page") : route
        return QRCodesStore.Entry(name: name, route: route, showsLogo: hasLogo)
    }

    private func loadSiteState(_ site: CurrentSite) {
        let source = site.sourceDirectory
        siteURL = DeployCoordinator.resolveSiteURL(siteDirectory: source)
        brand = BrandedQRCodeMaker.brandStyle(sourceDirectory: source, tokenSource: tokenSource(source))
        utmCampaigns = (try? UTMCodesStore(sourceDirectory: source).load()) ?? []
        do {
            entries = try QRCodesStore(sourceDirectory: source).load()
            savedCodesUnreadable = false
        } catch {
            entries = []
            savedCodesUnreadable = true
        }
        logoImage = nil
        logoFile = nil
        if let url = QRCodeLogoLocator.logoURL(sourceDirectory: source),
           let mimeType = QRCodeLogoLocator.mimeType(for: url),
           let data = try? Data(contentsOf: url) {
            logoFile = (data, mimeType)
            // AppKit reads SVG as well as bitmaps; ImageIO covers the rest if AppKit can't.
            logoImage = NSImage(data: data)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
                ?? QRCodeLogoLoader.cgImage(contentsOf: url)
        }
        hasLogo = logoImage != nil
    }

    /// Saves the list, and the redirects of codes the owner can change after printing.
    private func write(_ updated: [QRCodesStore.Entry], site: CurrentSite) -> Bool {
        do {
            entries = try QRCodeShortLinks.save(updated, previous: entries, sourceDirectory: site.sourceDirectory)
            failureMessage = nil
            return true
        } catch QRCodesStore.ValidationError.missingName(_) {
            failureMessage = String(localized: "Give the QR code a name before you save it.")
        } catch QRCodesStore.ValidationError.invalidRoute(_), QRCodeShortLinks.ConflictError.invalidDestination(_) {
            failureMessage = String(localized: "This page's address isn't valid. Check that it starts with /.")
        } catch QRCodesStore.ValidationError.invalidShortPath(_) {
            failureMessage = String(localized: "Type a short link after /q/. Use only letters, numbers, dashes and slashes.")
        } catch QRCodesStore.ValidationError.duplicateShortPath(_) {
            failureMessage = String(localized: "Another QR code already uses this short link. Choose a different one.")
        } catch QRCodesStore.ValidationError.shortPathIsRoute(_) {
            failureMessage = String(localized: "The short link can't be the same as the page it opens.")
        } catch QRCodesStore.ValidationError.routeIsShortLink(_) {
            failureMessage = String(localized: "This code's page is the short link of a QR code. Choose the page that short link goes to.")
        } catch QRCodeShortLinks.ConflictError.usedByOtherRedirect(_, _) {
            failureMessage = String(localized: "One of your site's redirects already uses this short link. Choose a different one.")
        } catch QRCodeShortLinks.ConflictError.usedByPage(_, _) {
            failureMessage = String(localized: "A page or file on your site already has this address, or may have it. Choose a different short link.")
        } catch is RedirectsStore.ValidationError {
            failureMessage = String(localized: "Couldn't update your site's redirects. Check them in Website Settings, then try again.")
        } catch is DecodingError {
            failureMessage = String(localized: "Couldn't read your site's redirects, so the QR code wasn't saved. Check them in Website Settings.")
        } catch {
            failureMessage = String(localized: "Couldn't save the QR code.")
        }
        return false
    }
}
