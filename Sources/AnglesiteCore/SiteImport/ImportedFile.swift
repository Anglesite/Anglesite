import Foundation

/// The files of the old site that its text has links to, such as a menu in a PDF (#1615). They come into
/// the new site, because the old host takes them away when its plan ends.
public enum ImportedFile {
    /// The largest file that Cloudflare publishes.
    public static let maximumBytes = WYSIWYGMediaAssetImporter.maximumFileSize

    /// The first bytes of each kind of file that can come over, by its extension. A file with other bytes
    /// is often a page that says that the file is gone.
    private static let signatures: [String: [[UInt8]]] = {
        let zip: [[UInt8]] = [[0x50, 0x4B, 0x03, 0x04]]
        let office: [[UInt8]] = [[0xD0, 0xCF, 0x11, 0xE0]]
        let audio: [[UInt8]] = [Array("ID3".utf8), [0xFF, 0xFB], [0xFF, 0xF3], [0xFF, 0xF2], [0xFF, 0xFA]]
        return Dictionary(uniqueKeysWithValues: [(["pdf"], [Array("%PDF-".utf8)]), (["doc", "xls", "ppt"], office), (["mp3"], audio)]
            .flatMap { names, bytes in names.map { ($0, bytes) } }
            + ["docx", "xlsx", "pptx", "odt", "ods", "odp", "epub", "zip"].map { ($0, zip) })
    }()

    /// Files that a page can also have a link to, which don't come over. The report names them.
    private static let others: Set<String> = [
        "mov", "mp4", "m4v", "avi", "wmv", "webm", "wav", "m4a", "ogg", "txt", "csv", "rtf", "svg", "ics", "key", "pages", "numbers",
    ]
    private static let pictures: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "avif", "heic", "tif", "tiff", "bmp"]

    /// Where the hosts keep the files of a site. All sites of a host share these addresses.
    private static let hosts = ["files.wordpress.com", "static1.squarespace.com", "images.squarespace-cdn.com"]

    /// Whether the kind of a file, by its extension, can be in the new site. Nothing else needs a download.
    public static func canComeOver(_ address: String) -> Bool {
        URL(string: address).map { signatures[$0.pathExtension.lowercased()] != nil } ?? false
    }

    /// The text of an entry with one way to write each address of a picture or a file, and those of the
    /// old site.
    ///
    /// - Parameters:
    ///   - text: The Markdown of a post or a page.
    ///   - images: The pictures in the text.
    ///   - siteURL: The address of the old site. Without it, only the shared addresses of the hosts count.
    /// - Returns: The text; the pictures, with each one that a link opens, such as the large one behind
    ///   a small one; and the other files. Each address is in its list once.
    static func links(in text: String, images: [String], siteURL: String?) -> (text: String, images: [String], files: [String]) {
        var found: [String] = images.map { complete($0, siteURL: siteURL)?.absoluteString ?? $0 }
        var files: [String] = []
        // Turndown writes a parenthesis in an address with a backslash.
        let result = text.replacing(#/\]\(((?:\\.|[^()\s\\])+)(?=[\s)])/#) { link -> String in
            let address = String(link.output.1).replacing(#/\\(.)/#) { String($0.output.1) }
            guard let complete = complete(address, siteURL: siteURL), var parts = URLComponents(url: complete, resolvingAgainstBaseURL: false)
            else { return String(link.output.0) }
            // A place in the file, such as `#page=3`, stays in the text only.
            let place = parts.percentEncodedFragment.map { "#" + $0 } ?? ""
            parts.fragment = nil
            guard let url = parts.url else { return String(link.output.0) }
            let kind = url.pathExtension.lowercased()
            if pictures.contains(kind) {
                if isOnOldSite(url, siteURL: siteURL) { found.append(url.absoluteString) }
            } else if signatures[kind] != nil || others.contains(kind), isOnOldSite(url, siteURL: siteURL) {
                // A picture that the import can't show, such as an SVG, is in the list of pictures already.
                if !found.contains(url.absoluteString) { files.append(url.absoluteString) }
            } else {
                return String(link.output.0)
            }
            return "](\(url.absoluteString)\(place)"
        }
        func once(_ addresses: [String]) -> [String] {
            var seen: Set<String> = []
            return addresses.filter { seen.insert($0).inserted }
        }
        return (result, once(found), once(files))
    }

    /// Writes a file into the new site. It keeps its address when it was on the old site's own domain, so
    /// that links on other websites continue to work. A name that starts with a full stop or `_`, or has a sign
    /// that no file can have, gets a new address, and so does one that the new site has for another file.
    ///
    /// - Parameters:
    ///   - bytes: The file.
    ///   - address: Its complete address on the old site.
    ///   - siteURL: The address of the old site.
    ///   - siteDirectory: The new site's `Source/`.
    /// - Returns: The path of the file in `siteDirectory`, and its address on the new site.
    /// - Throws: ``Refusal`` for a file that can't be in the new site, or an error of the disk.
    static func install(
        _ bytes: Data, from address: String, siteURL: String?, siteDirectory: URL
    ) throws -> (path: String, address: String) {
        guard let url = URL(string: address) else { throw Refusal(reason: "the address can't be read") }
        let kind = url.pathExtension.lowercased()
        guard let starts = signatures[kind] else { throw Refusal.kind }
        guard bytes.count <= maximumBytes else { throw Refusal(reason: "the file is larger than 25 MB") }
        guard starts.contains(where: { bytes.starts(with: $0) }) else { throw Refusal(reason: "the file isn't of the kind that its name says") }

        let manager = FileManager.default
        let publicFolder = siteDirectory.appendingPathComponent("public", isDirectory: true)
        func write(to path: String) throws -> Bool {
            let file = publicFolder.appendingPathComponent(path)
            if manager.fileExists(atPath: file.path) { return (try? Data(contentsOf: file)) == bytes }
            try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: file, options: .atomic)
            return true
        }

        let segments = url.pathComponents.filter { $0 != "/" }
        if host(of: url) == siteURL.flatMap(URL.init(string:)).flatMap(host(of:)), host(of: url) != nil,
           segments.allSatisfy({ $0.wholeMatch(of: #/[^._\/\\:*?"<>|#%\p{Cc}][^\/\\:*?"<>|#%\p{Cc}]*/#) != nil }),
           try write(to: segments.joined(separator: "/")) {
            return ("public/" + segments.joined(separator: "/"), url.path(percentEncoded: true))
        }
        let (base, _) = WYSIWYGMediaAssetImporter.tidiedName(url.lastPathComponent, fallback: "file")
        var number = 1
        while true {
            let name = "files/\(base)\(number == 1 ? "" : "-\(number)").\(kind)"
            if try write(to: name) { return ("public/\(name)", "/\(name)") }
            number += 1
        }
    }

    /// Why a file isn't in the new site.
    struct Refusal: LocalizedError {
        static let kind = Refusal(reason: "files of this kind don't come over")
        let reason: String
        var errorDescription: String? { reason }
    }

    /// The complete address, in the one way that the import writes it.
    private static func complete(_ address: String, siteURL: String?) -> URL? {
        let base = siteURL.flatMap { URL(string: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        guard let url = URL(string: address, relativeTo: base)?.absoluteURL, url.scheme?.hasPrefix("http") == true, url.host != nil
        else { return nil }
        return URL(string: url.absoluteString.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29"))
    }

    private static func isOnOldSite(_ url: URL, siteURL: String?) -> Bool {
        guard let host = host(of: url) else { return false }
        if hosts.contains(where: { host == $0 || host.hasSuffix(".\($0)") }) { return true }
        return host == siteURL.flatMap(URL.init(string:)).flatMap(self.host(of:))
    }

    private static func host(of url: URL) -> String? {
        url.host?.lowercased().replacing(#/^www\./#, with: "")
    }
}
