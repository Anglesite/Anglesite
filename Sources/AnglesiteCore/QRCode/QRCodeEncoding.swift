import Foundation
#if canImport(CoreImage) && canImport(CoreGraphics)
import CoreGraphics
import CoreImage
#endif

/// How much of a QR code can be damaged or covered and still scan (#2556). A logo in the middle
/// of the code covers modules on purpose, so a branded code with a logo needs ``QRErrorCorrection/high``.
public enum QRErrorCorrection: String, Sendable, Codable, CaseIterable {
    /// About 7% of the code can be lost.
    case low = "L"
    /// About 15% of the code can be lost.
    case medium = "M"
    /// About 25% of the code can be lost.
    case quartile = "Q"
    /// About 30% of the code can be lost.
    case high = "H"

    /// The approximate share of the code's modules that can be lost and still recovered.
    public var recoverableFraction: Double {
        switch self {
        case .low: return 0.07
        case .medium: return 0.15
        case .quartile: return 0.25
        case .high: return 0.30
        }
    }
}

/// Why a ``QRCodeEncoding`` could not make a matrix.
public enum QRCodeEncodingError: Error, Equatable, Sendable {
    /// There is no text to encode.
    case emptyPayload
    /// This platform has no QR encoder.
    case unavailable
    /// The encoder ran but gave no usable symbol, for example because the text is too long for
    /// the largest QR version at the chosen error correction.
    case generationFailed
}

/// Turns text into a ``QRCodeMatrix``. The seam keeps the branded layout and exports independent
/// of the encoder, so a pure-Swift encoder can replace Core Image on Linux and Windows (#571)
/// without changing anything else.
public protocol QRCodeEncoding: Sendable {
    /// Encodes `text` as a QR code.
    ///
    /// - Parameters:
    ///   - text: The payload, usually a URL.
    ///   - correction: The error correction level to encode with.
    /// - Returns: The symbol's modules, top row first, in standard orientation.
    /// - Throws: A ``QRCodeEncodingError``.
    func matrix(for text: String, correction: QRErrorCorrection) throws -> QRCodeMatrix
}

#if canImport(CoreImage) && canImport(CoreGraphics)
/// Encodes with Core Image's built-in `CIQRCodeGenerator` filter, so branded QR codes need no
/// third-party package (#2556 open choice 1). Device pairing uses the same filter.
public struct CoreImageQRCodeEncoder: QRCodeEncoding {
    /// Makes an encoder.
    public init() {}

    /// Encodes `text` with `CIQRCodeGenerator`, then reads the filter's output back one pixel per
    /// module.
    ///
    /// - Parameters:
    ///   - text: The payload, encoded as UTF-8 bytes.
    ///   - correction: The error correction level to encode with.
    /// - Returns: The symbol's modules in standard orientation, without Core Image's border.
    /// - Throws: ``QRCodeEncodingError/emptyPayload`` for empty text,
    ///   ``QRCodeEncodingError/unavailable`` when the filter is missing, and
    ///   ``QRCodeEncodingError/generationFailed`` when the filter gives no readable symbol.
    public func matrix(for text: String, correction: QRErrorCorrection) throws -> QRCodeMatrix {
        guard !text.isEmpty else { throw QRCodeEncodingError.emptyPayload }
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else {
            throw QRCodeEncodingError.unavailable
        }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue(correction.rawValue, forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { throw QRCodeEncodingError.generationFailed }

        let extent = output.extent.integral
        let width = Int(extent.width)
        let height = Int(extent.height)
        guard width > 0, height > 0,
              let cgImage = CIContext().createCGImage(output, from: extent)
        else { throw QRCodeEncodingError.generationFailed }

        // Draw into an 8-bit gray bitmap. A bitmap context's memory starts at the image's top
        // row, so row 0 below is the top of the symbol.
        var pixels = [UInt8](repeating: 255, count: width * height)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .none
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { throw QRCodeEncodingError.generationFailed }

        let rows = (0..<height).map { y in (0..<width).map { x in pixels[y * width + x] < 128 } }
        guard let matrix = QRCodeMatrix.trimmingLightBorder(rows) else {
            throw QRCodeEncodingError.generationFailed
        }
        // Belt and braces: if a platform ever hands the rows back bottom-up, the finder patterns
        // land in the wrong corners. Turn the grid over rather than export a mirrored code.
        if matrix.hasStandardOrientation { return matrix }
        let flipped = matrix.flippedVertically()
        guard flipped.hasStandardOrientation else { throw QRCodeEncodingError.generationFailed }
        return flipped
    }
}
#endif

/// The encoder this platform provides, or `nil` where there is none yet (Linux and Windows,
/// until the cross-platform port adds a pure-Swift encoder).
public enum QRCodeEncoders {
    /// The platform's default encoder.
    public static var platformDefault: (any QRCodeEncoding)? {
        #if canImport(CoreImage) && canImport(CoreGraphics)
        return CoreImageQRCodeEncoder()
        #else
        return nil
        #endif
    }
}
