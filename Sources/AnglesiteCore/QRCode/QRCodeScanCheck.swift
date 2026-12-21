import Foundation
#if canImport(Vision) && canImport(CoreGraphics) && canImport(ImageIO) && canImport(CoreText)
import CoreGraphics
import Vision
#endif

/// The result of reading a rendered QR code back before export (#2556).
public struct QRCodeScanResult: Sendable, Equatable {
    /// Whether the code read back as the expected URL at its smallest print size, rendered at
    /// 300 dpi (see ``QRCodeDesign/smallestPrintCentimeters``).
    public var smallPrintReads: Bool
    /// Whether the code read back as the expected URL at full export size.
    public var fullSizeReads: Bool

    /// Makes a result.
    ///
    /// - Parameters:
    ///   - smallPrintReads: Whether the small print render read back correctly.
    ///   - fullSizeReads: Whether the full-size render read back correctly.
    public init(smallPrintReads: Bool, fullSizeReads: Bool) {
        self.smallPrintReads = smallPrintReads
        self.fullSizeReads = fullSizeReads
    }

    /// Whether export may go ahead: both sizes must read back.
    public var passes: Bool { smallPrintReads && fullSizeReads }
}

/// A complete branded QR code: what it opens, how it looks, and the problems found (#2556).
public struct QRCodeDesign: Sendable, Equatable {
    /// The text the code holds, usually a URL.
    public let payload: String
    /// The look.
    public let style: QRCodeStyle
    /// The encoded symbol.
    public let matrix: QRCodeMatrix
    /// The shapes to draw.
    public let layout: QRCodeLayout
    /// The rule problems found in the style.
    public let problems: [QRCodeProblem]

    /// Encodes a payload and lays it out.
    ///
    /// - Parameters:
    ///   - payload: The text to encode.
    ///   - style: The look.
    ///   - hasLogoImage: Whether a logo image is available to fill the logo area.
    ///   - encoder: The QR encoder.
    /// - Returns: The design.
    /// - Throws: A ``QRCodeEncodingError`` from the encoder.
    public static func make(
        payload: String,
        style: QRCodeStyle,
        hasLogoImage: Bool,
        encoder: any QRCodeEncoding
    ) throws -> QRCodeDesign {
        // Without an image there is no hole, so the code can use the lighter error correction.
        var effective = style
        effective.showsLogo = style.showsLogo && hasLogoImage
        let matrix = try encoder.matrix(for: payload, correction: effective.errorCorrection)
        let layout = QRCodeLayout.make(matrix: matrix, style: effective, hasLogoImage: hasLogoImage)
        return QRCodeDesign(payload: payload, style: effective, matrix: matrix, layout: layout,
                            problems: QRCodeLint.problems(for: effective))
    }

    /// The side of the code area (symbol plus quiet zone) in modules, used to size exports so the
    /// printed code, not the frame, gets the target size.
    public var codeSideInModules: Double {
        Double(matrix.size + 2 * max(style.quietZone, 0))
    }

    /// The smallest module a phone camera reads reliably at arm's length, in millimeters.
    public static let minimumModuleMillimeters = 0.4
    /// The smallest print size advised for any code, in centimeters.
    public static let minimumPrintCentimeters = 2.0

    /// The smallest size to print this code at, measured across the code area: 2 cm, or more for
    /// a dense code so each module stays at least 0.4 mm wide. Long URLs and level H make denser
    /// codes, so they need a larger print.
    public var smallestPrintCentimeters: Double {
        max(Self.minimumPrintCentimeters, codeSideInModules * Self.minimumModuleMillimeters / 10)
    }
}

#if canImport(Vision) && canImport(CoreGraphics) && canImport(ImageIO) && canImport(CoreText)
/// Reads rendered QR codes back with Vision, so the app refuses to export a code that does not
/// open the right URL (#2556).
public enum QRCodeScanCheck {
    /// The resolution the smallest print size is rendered at.
    public static let smallPrintDotsPerInch = 300.0
    /// The full export size checked, in pixels across the code area.
    public static let fullSizePixels = 1024.0

    /// Decodes every QR code Vision finds in an image.
    ///
    /// - Parameter image: The image to read.
    /// - Returns: The payload of each code found.
    /// - Throws: A Vision error.
    public static func payloads(in image: CGImage) throws -> [String] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])
        return (request.results ?? []).compactMap(\.payloadStringValue)
    }

    /// Whether a rendered image reads back as exactly `expected`.
    ///
    /// - Parameters:
    ///   - image: The rendered code.
    ///   - expected: The payload it must hold.
    /// - Returns: `false` when Vision fails or reads anything else.
    public static func reads(_ image: CGImage, as expected: String) -> Bool {
        guard let found = try? payloads(in: image) else { return false }
        return found.contains(expected)
    }

    /// Renders a design at its smallest print size and at full size and reads both back.
    ///
    /// - Parameters:
    ///   - design: The design to check.
    ///   - logo: The logo image the export will use, or `nil`.
    /// - Returns: The result for both sizes.
    public static func check(_ design: QRCodeDesign, logo: CGImage?) -> QRCodeScanResult {
        let side = design.codeSideInModules
        let smallPixels = design.smallestPrintCentimeters / 2.54 * smallPrintDotsPerInch
        func readsAt(pixelsAcrossCode: Double) -> Bool {
            guard let image = QRCodeRasterRenderer.image(
                layout: design.layout, style: design.style, logo: logo,
                pixelsPerModule: pixelsAcrossCode / side)
            else { return false }
            return reads(image, as: design.payload)
        }
        return QRCodeScanResult(smallPrintReads: readsAt(pixelsAcrossCode: smallPixels),
                                fullSizeReads: readsAt(pixelsAcrossCode: fullSizePixels))
    }
}
#endif
