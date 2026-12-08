import Foundation

/// One part of a `multipart/form-data` body: what Cloudflare returns for a Worker version's
/// modules (`…/content/v2`), and what a versions upload sends back (#2213).
public struct MultipartPart: Sendable, Equatable {
    /// The form field name (`name=` in `Content-Disposition`).
    public var name: String
    /// The file name (`filename=`), when the part is a file.
    public var filename: String?
    /// The part's `Content-Type`, e.g. `application/javascript+module`.
    public var contentType: String?
    public var data: Data

    public init(name: String, filename: String? = nil, contentType: String? = nil, data: Data) {
        self.name = name
        self.filename = filename
        self.contentType = contentType
        self.data = data
    }
}

/// Reads and writes `multipart/form-data` (RFC 7578), byte for byte: a module is passed from one
/// Worker version to the next untouched.
public enum MultipartFormData {
    /// The `boundary` parameter of a `multipart/form-data` content type, or `nil`.
    public static func boundary(fromContentType contentType: String) -> String? {
        guard contentType.lowercased().hasPrefix("multipart/form-data") else { return nil }
        for parameter in contentType.split(separator: ";").dropFirst() {
            let pair = parameter.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard pair.count == 2, pair[0].lowercased() == "boundary" else { continue }
            let value = pair[1].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            return value.isEmpty ? nil : value
        }
        return nil
    }

    /// The parts of `body`, or `nil` when it isn't a well-formed multipart body for `boundary`.
    public static func parse(_ body: Data, boundary: String) -> [MultipartPart]? {
        let delimiter = Data("--\(boundary)".utf8)
        let crlf = Data("\r\n".utf8)
        let headerEnd = Data("\r\n\r\n".utf8)
        guard var cursor = body.range(of: delimiter)?.upperBound else { return nil }
        var parts: [MultipartPart] = []
        while true {
            // After a delimiter: "--" closes the body, CRLF starts a part.
            let rest = body[cursor...]
            if rest.starts(with: Data("--".utf8)) { return parts }
            guard rest.starts(with: crlf) else { return nil }
            let partStart = cursor + crlf.count
            guard let next = body.range(of: crlf + delimiter, in: partStart..<body.endIndex),
                  let headersEnd = body.range(of: headerEnd, in: partStart..<next.lowerBound)
            else { return nil }
            guard let headerText = String(data: body[partStart..<headersEnd.lowerBound], encoding: .utf8),
                  let part = makePart(headers: headerText, data: Data(body[headersEnd.upperBound..<next.lowerBound]))
            else { return nil }
            parts.append(part)
            cursor = next.upperBound
        }
    }

    /// A `multipart/form-data` body of `parts`, separated by `boundary`.
    public static func build(_ parts: [MultipartPart], boundary: String) -> Data {
        var body = Data()
        for part in parts {
            var disposition = "form-data; name=\"\(escape(part.name))\""
            if let filename = part.filename { disposition += "; filename=\"\(escape(filename))\"" }
            body.append(Data("--\(boundary)\r\nContent-Disposition: \(disposition)\r\n".utf8))
            if let contentType = part.contentType { body.append(Data("Content-Type: \(contentType)\r\n".utf8)) }
            body.append(Data("\r\n".utf8))
            body.append(part.data)
            body.append(Data("\r\n".utf8))
        }
        body.append(Data("--\(boundary)--\r\n".utf8))
        return body
    }

    private static func makePart(headers: String, data: Data) -> MultipartPart? {
        var name: String?
        var filename: String?
        var contentType: String?
        for line in headers.components(separatedBy: "\r\n") {
            let pair = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard pair.count == 2 else { continue }
            switch pair[0].lowercased() {
            case "content-disposition":
                name = parameter("name", in: pair[1])
                filename = parameter("filename", in: pair[1])
            case "content-type":
                contentType = pair[1]
            default:
                continue
            }
        }
        guard let name else { return nil }
        return MultipartPart(name: name, filename: filename, contentType: contentType, data: data)
    }

    /// A quoted or bare `key=value` parameter of a header value.
    private static func parameter(_ key: String, in value: String) -> String? {
        for piece in value.split(separator: ";").dropFirst() {
            let pair = piece.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard pair.count == 2, pair[0].lowercased() == key else { continue }
            var raw = pair[1]
            if raw.hasPrefix("\""), raw.hasSuffix("\""), raw.count >= 2 { raw = String(raw.dropFirst().dropLast()) }
            return raw.replacingOccurrences(of: "\\\"", with: "\"")
        }
        return nil
    }

    private static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
    }
}
