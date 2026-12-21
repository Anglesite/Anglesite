import Foundation

/// Writes a branded QR code as an SVG document (#2556), the vector format for the web.
///
/// Pure string output, so it builds and tests on every platform. Square modules are merged into
/// one `<path>` to keep the file small; every other shape is its own element.
public enum QRCodeSVGRenderer {
    /// Renders a layout as SVG.
    ///
    /// - Parameters:
    ///   - layout: The shapes to draw.
    ///   - style: The colors and font to draw them in.
    ///   - logoDataURL: The logo as a `data:` URL, or `nil`. It is drawn only when the layout has
    ///     a logo area.
    ///   - pixelsPerModule: The size of one module in the `width` and `height` attributes. The
    ///     `viewBox` stays in module units, so the SVG scales without loss.
    ///   - title: An accessible title, usually the URL the code opens.
    /// - Returns: A complete SVG document.
    public static func svg(
        layout: QRCodeLayout,
        style: QRCodeStyle,
        logoDataURL: String? = nil,
        pixelsPerModule: Double = 10,
        title: String? = nil
    ) -> String {
        func fill(_ paint: QRCodeLayout.Paint) -> String {
            escape(paint == .foreground ? style.foreground : style.background)
        }

        func element(_ shape: QRCodeLayout.Shape) -> String {
            switch shape {
            case let .rect(x, y, width, height, cornerRadius, paint):
                let radius = cornerRadius > 0 ? " rx=\"\(number(cornerRadius))\"" : ""
                return "<rect x=\"\(number(x))\" y=\"\(number(y))\" width=\"\(number(width))\" "
                    + "height=\"\(number(height))\"\(radius) fill=\"\(fill(paint))\"/>"
            case let .circle(centerX, centerY, radius, paint):
                return "<circle cx=\"\(number(centerX))\" cy=\"\(number(centerY))\" "
                    + "r=\"\(number(radius))\" fill=\"\(fill(paint))\"/>"
            }
        }

        var body: [String] = []
        var squarePath = ""
        for shape in layout.shapes {
            if case let .rect(x, y, width, height, cornerRadius, paint) = shape,
               cornerRadius == 0, paint == .foreground, width == 1, height == 1 {
                squarePath += "M\(number(x)) \(number(y))h1v1h-1z"
            } else {
                body.append(element(shape))
            }
        }
        if !squarePath.isEmpty {
            // Written after the finders, which is safe: no data module overlaps a finder, an
            // alignment pattern, the logo area or the frame, so the order does not change the image.
            body.append("<path d=\"\(squarePath)\" fill=\"\(fill(.foreground))\"/>")
        }
        if let rect = layout.logoRect, let logoDataURL {
            body.append("<image href=\"\(escape(logoDataURL))\" x=\"\(number(rect.x))\" y=\"\(number(rect.y))\" "
                + "width=\"\(number(rect.width))\" height=\"\(number(rect.height))\" "
                + "preserveAspectRatio=\"xMidYMid meet\"/>")
        }
        // Alignment patterns inside the logo area go on top of the logo.
        body += layout.overlayShapes.map(element)
        if let line = layout.callToAction {
            let font = escape(style.callToActionFont ?? "system-ui, sans-serif")
            body.append("<text x=\"\(number(line.centerX))\" y=\"\(number(line.baselineY))\" "
                + "font-size=\"\(number(line.fontSize))\" font-family=\"\(font)\" font-weight=\"600\" "
                + "text-anchor=\"middle\" fill=\"\(fill(.background))\">\(escape(line.text))</text>")
        }

        let titleElement = title.map { "<title>\(escape($0))</title>" } ?? ""
        let role = title == nil ? "" : " role=\"img\""
        return "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 \(number(layout.width)) \(number(layout.height))\" "
            + "width=\"\(number(layout.width * pixelsPerModule))\" height=\"\(number(layout.height * pixelsPerModule))\" "
            + "shape-rendering=\"\(style.moduleShape == .square && !style.roundedFinders ? "crispEdges" : "geometricPrecision")\"\(role)>"
            + titleElement
            + body.joined()
            + "</svg>\n"
    }

    /// Makes a `data:` URL for embedding a logo file in the SVG.
    ///
    /// - Parameters:
    ///   - data: The logo file's bytes.
    ///   - mimeType: The logo's MIME type.
    /// - Returns: The base64 `data:` URL.
    public static func dataURL(for data: Data, mimeType: String) -> String {
        "data:\(mimeType);base64,\(data.base64EncodedString())"
    }

    /// Formats a number with at most three decimals and no trailing zeros, in the C locale.
    static func number(_ value: Double) -> String {
        let rounded = (value * 1000).rounded() / 1000
        if rounded == rounded.rounded() { return String(Int(rounded)) }
        var text = String(format: "%.3f", rounded)
        while text.hasSuffix("0") { text.removeLast() }
        return text
    }

    /// Escapes text for an XML attribute or text node.
    static func escape(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        for character in text {
            switch character {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            case "'": result += "&apos;"
            default: result.append(character)
            }
        }
        return result
    }
}
