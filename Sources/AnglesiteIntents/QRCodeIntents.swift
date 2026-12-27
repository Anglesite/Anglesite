import AppIntents
import AnglesiteCore
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Shortcuts action "Make QR Code" (#2556): a PNG QR code in the site's brand that opens one of
/// its public pages. It uses the page's saved code from `qr-codes.json` when there is one, so a
/// Shortcut and the app's QR Codes sheet make the same code.
///
/// The action only reads the site; it writes nothing, so it needs no confirmation.
public struct MakeQRCodeIntent: AppIntent {
    /// The verb Siri and Shortcuts show.
    public static let title: LocalizedStringResource = "Make QR Code"
    /// One-line explanation in the Shortcuts action gallery.
    public static let description = IntentDescription(
        "Make a QR code in your site's colors that opens one of its pages.")

    /// The site the code is for.
    @Parameter(title: "Site", description: "The site that the code opens.") public var site: SiteEntity
    /// The page's path. A missing leading slash is added.
    @Parameter(title: "Page", description: "The page's address on your site, for example /menu.", default: "/")
    public var page: String
    /// Optional text under the code; replaces the saved code's text for this run.
    @Parameter(title: "Text Under the Code", description: "Optional, for example Scan for the menu.")
    public var callToAction: String?

    /// Required by `AppIntent`: the runtime makes the intent, then fills the parameters.
    public init() {}

    /// Shortcuts editor sentence: "Make a QR code for *page* on *site*".
    public static var parameterSummary: some ParameterSummary {
        Summary("Make a QR code for \(\.$page) on \(\.$site)") {
            \.$callToAction
        }
    }

    /// Makes the code and returns it as a PNG file.
    public func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> & ProvidesDialog {
        let made = try makePNG()
        return .result(
            value: IntentFile(data: made.data, filename: made.fileName, type: .png),
            dialog: IntentDialog(stringLiteral: "Here's the QR code for \(made.url)."))
    }

    /// The PNG, its file name and the URL it opens. Split out from `perform()` so tests can run
    /// it without the AppIntents runtime.
    func makePNG() throws -> (data: Data, fileName: String, url: String) {
        #if canImport(CoreGraphics)
        guard let packageURL = site.directory else {
            throw MakeQRCodeIntentError("I couldn't find \(site.displayName)'s location.")
        }
        let source = AnglesitePackage(url: packageURL).sourceURL
        let route = Self.normalizedRoute(page)
        var entry = ((try? QRCodesStore(sourceDirectory: source).load()) ?? []).first { $0.route == route }
            ?? QRCodesStore.Entry(name: route == "/" ? "Home page" : route, route: route)
        if let callToAction {
            let trimmed = callToAction.trimmingCharacters(in: .whitespacesAndNewlines)
            entry.callToAction = trimmed.isEmpty ? nil : trimmed
        }

        let brand = BrandedQRCodeMaker.brandStyle(sourceDirectory: source)
        // ImageIO reads bitmap logos; an SVG logo is left out of the PNG rather than guessed at.
        let logo = QRCodeLogoLocator.logoURL(sourceDirectory: source).flatMap(QRCodeLogoLoader.cgImage(contentsOf:))
        let design: QRCodeDesign
        do {
            design = try BrandedQRCodeMaker.design(
                siteURL: DeployCoordinator.resolveSiteURL(siteDirectory: source),
                entry: entry, brand: brand, hasLogoImage: logo != nil)
        } catch BrandedQRCodeError.notPublished {
            throw MakeQRCodeIntentError("Publish \(site.displayName) first. A QR code must open your public website.")
        } catch BrandedQRCodeError.invalidURL {
            throw MakeQRCodeIntentError("That page's address isn't valid.")
        } catch {
            throw MakeQRCodeIntentError("I couldn't make a QR code for that page.")
        }

        let usedLogo = design.layout.logoRect == nil ? nil : logo
        guard design.problems.isEmpty, QRCodeScanCheck.check(design, logo: usedLogo).passes,
              let data = QRCodeRasterRenderer.pngData(
                layout: design.layout, style: design.style, logo: usedLogo,
                pixelsPerModule: QRCodeScanCheck.fullSizePixels / design.codeSideInModules)
        else {
            throw MakeQRCodeIntentError("The QR code didn't pass the scan check. Open it in Anglesite to adjust it.")
        }
        return (data, BrandedQRCodeMaker.fileStem(for: entry) + ".png", design.payload)
        #else
        throw MakeQRCodeIntentError("QR codes aren't available on this device yet.")
        #endif
    }

    /// `menu` → `/menu`; empty → `/`.
    static func normalizedRoute(_ page: String) -> String {
        let trimmed = page.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "/" }
        return trimmed.hasPrefix("/") ? trimmed : "/" + trimmed
    }
}

/// An owner-facing failure from ``MakeQRCodeIntent``, shown by Shortcuts as the action's error.
struct MakeQRCodeIntentError: Error, CustomLocalizedStringResourceConvertible {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var localizedStringResource: LocalizedStringResource {
        LocalizedStringResource(stringLiteral: message)
    }
}
