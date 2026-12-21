#if canImport(CoreImage) && canImport(Vision) && canImport(CoreText)
import CoreGraphics
import Foundation
import Testing
@testable import AnglesiteCore

/// #2556: the Apple-only half of branded QR codes — Core Image encoding, Core Graphics rendering
/// and the Vision read-back that gates export. Each test encodes a real URL, renders it, and
/// checks that Vision reads the same URL back.
@Suite("Branded QR code rendering")
struct BrandedQRCodeRenderTests {
    static let url = "https://example.com/menu?utm_source=qr&utm_medium=print&utm_campaign=spring"

    /// A plain 64×64 logo: a dark disc on a light square, the kind of mark a site might use.
    static func logo() -> CGImage? {
        guard let context = CGContext(
            data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.setFillColor(CGColor(red: 1, green: 0.9, blue: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        context.setFillColor(CGColor(red: 0.6, green: 0.1, blue: 0.1, alpha: 1))
        context.fillEllipse(in: CGRect(x: 8, y: 8, width: 48, height: 48))
        return context.makeImage()
    }

    @Test("Core Image gives a square symbol in standard orientation, without its border")
    func encoderMatrix() throws {
        let matrix = try CoreImageQRCodeEncoder().matrix(for: Self.url, correction: .medium)
        #expect(matrix.hasStandardOrientation)
        #expect((matrix.size - 21) % 4 == 0)
    }

    @Test("empty text is refused")
    func emptyPayload() {
        #expect(throws: QRCodeEncodingError.emptyPayload) {
            try CoreImageQRCodeEncoder().matrix(for: "", correction: .medium)
        }
    }

    @Test("higher error correction gives a larger symbol for the same text")
    func correctionGrowsSymbol() throws {
        let encoder = CoreImageQRCodeEncoder()
        let medium = try encoder.matrix(for: Self.url, correction: .medium)
        let high = try encoder.matrix(for: Self.url, correction: .high)
        #expect(high.size > medium.size)
    }

    @Test("Vision reads every branded style back as the same URL", arguments: [
        QRCodeStyle(),
        QRCodeStyle(foreground: "#1d4ed8", background: "#fafafa", moduleShape: .rounded, roundedFinders: true),
        QRCodeStyle(foreground: "#7c2d12", moduleShape: .dots, roundedFinders: true, callToAction: "Scan for the menu"),
        QRCodeStyle(foreground: "#1d4ed8", moduleShape: .rounded, roundedFinders: true, showsLogo: true,
                    callToAction: "Scan for the menu"),
    ])
    func scanCheckPasses(style: QRCodeStyle) throws {
        let logo = Self.logo()
        let design = try QRCodeDesign.make(payload: Self.url, style: style, hasLogoImage: logo != nil,
                                           encoder: CoreImageQRCodeEncoder())
        #expect(design.problems.isEmpty)
        let result = QRCodeScanCheck.check(design, logo: style.showsLogo ? logo : nil)
        #expect(result.fullSizeReads)
        #expect(result.smallPrintReads)
    }

    @Test("a code with too little contrast is caught by lint before any scan")
    func lowContrastIsLinted() throws {
        let design = try QRCodeDesign.make(payload: Self.url,
                                           style: QRCodeStyle(foreground: "#d4d4d4"),
                                           hasLogoImage: false, encoder: CoreImageQRCodeEncoder())
        #expect(!design.problems.isEmpty)
    }

    @Test("the scan check fails when the image holds a different URL")
    func wrongPayloadFails() throws {
        let design = try QRCodeDesign.make(payload: "https://example.com/other", style: QRCodeStyle(),
                                           hasLogoImage: false, encoder: CoreImageQRCodeEncoder())
        let image = try #require(QRCodeRasterRenderer.image(layout: design.layout, style: design.style,
                                                            pixelsPerModule: 10))
        #expect(QRCodeScanCheck.reads(image, as: "https://example.com/other"))
        #expect(!QRCodeScanCheck.reads(image, as: Self.url))
    }

    @Test("PNG and PDF exports are made at the requested size")
    func exports() throws {
        let style = QRCodeStyle(callToAction: "Scan me")
        let design = try QRCodeDesign.make(payload: Self.url, style: style, hasLogoImage: false,
                                           encoder: CoreImageQRCodeEncoder())
        let png = try #require(QRCodeRasterRenderer.pngData(layout: design.layout, style: design.style,
                                                            pixelsPerModule: 8))
        #expect(png.starts(with: [0x89, 0x50, 0x4E, 0x47]))
        let image = try #require(QRCodeRasterRenderer.image(layout: design.layout, style: design.style,
                                                            pixelsPerModule: 8))
        #expect(Double(image.width) == design.layout.width * 8)
        #expect(Double(image.height) == design.layout.height * 8)

        let pdf = try #require(QRCodeRasterRenderer.pdfData(layout: design.layout, style: design.style,
                                                            pointsPerModule: 2))
        #expect(pdf.starts(with: Array("%PDF".utf8)))
    }
}
#endif
