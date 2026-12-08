import Foundation
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif

/// The kind of file a media block prop holds (#2366): the Audio Player's sound file, the Video
/// Player's video, its captions, and its poster picture. It decides which files the inspector's
/// **Choose…** panel offers and where ``WYSIWYGMediaAssetImporter`` puts the copy in the site, so
/// the owner picks a file and never types or sees a path.
///
/// Accepted files are matched by extension, not `UTType` conformance, so the rule is the same on
/// every platform (`UniformTypeIdentifiers` is Darwin-only) and only names formats browsers play:
/// an AIFF file conforms to `public.audio` but no browser plays it on a web page.
public enum WYSIWYGMediaFileKind: String, Codable, Equatable, Sendable, CaseIterable {
    case audio
    case video
    case captions
    case image

    /// Lower-case file extensions this kind accepts.
    public var fileExtensions: [String] {
        switch self {
        case .audio: ["mp3", "m4a", "aac", "wav", "ogg", "oga", "opus", "flac"]
        case .video: ["mp4", "m4v", "mov", "webm", "ogv"]
        case .captions: ["vtt"]
        case .image: ["jpg", "jpeg", "png", "gif", "webp", "avif", "heic", "tif", "tiff", "bmp"]
        }
    }

    /// The folder under the site's `public/` the copy goes into. Captions sit beside the videos
    /// they belong to; pictures go where a dropped picture goes (`WYSIWYGImageAssetIngestor`).
    public var publicSubdirectory: String {
        switch self {
        case .audio: "audio"
        case .video, .captions: "video"
        case .image: "images"
        }
    }

    /// Whether a file with this name is one this kind accepts.
    public func accepts(fileNamed name: String) -> Bool {
        fileExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    /// The player block a dropped file starts (#2366 drag and drop): `.audio` or `.video`, or
    /// `nil` for anything else (a picture keeps its own drop path; captions need a video first).
    public static func player(forFileNamed name: String) -> WYSIWYGMediaFileKind? {
        [.audio, .video].first { $0.accepts(fileNamed: name) }
    }

    #if canImport(UniformTypeIdentifiers)
    /// The types an open panel filters on. Built from ``fileExtensions`` so the panel and the
    /// importer never disagree about what is allowed.
    public var contentTypes: [UTType] {
        var seen = Set<String>()
        return fileExtensions.compactMap { UTType(filenameExtension: $0) }.filter { seen.insert($0.identifier).inserted }
    }
    #endif
}

/// What the inspector says about a media prop's current value (#2366). The owner-facing wording
/// lives in the app; this only classifies.
public enum WYSIWYGMediaFileStatus: Equatable, Sendable {
    /// No file chosen yet.
    case none
    /// A file on the site; `fileName` is its name, for display.
    case onSite(fileName: String)
    /// The value names a file on the site that isn't there.
    case missing(fileName: String)
    /// The value is something the published page refuses: another site's address, a `data:` URL,
    /// or a path that leaves `public/`.
    case notOnSite

    /// Classifies `value` against the site at `siteDirectory`. With no site directory the file
    /// can't be checked, so any site path reads as on the site.
    public static func check(value: String, siteDirectory: URL?, fileManager: FileManager = .default) -> Self {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .none }
        guard let siteDirectory else {
            guard trimmed.hasPrefix("/"), !trimmed.hasPrefix("//") else { return .notOnSite }
            return .onSite(fileName: (trimmed as NSString).lastPathComponent)
        }
        guard let fileURL = WYSIWYGAssetLocator.resolve(src: trimmed, siteDirectory: siteDirectory) else { return .notOnSite }
        let name = fileURL.lastPathComponent
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: fileURL.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return .missing(fileName: name)
        }
        return .onSite(fileName: name)
    }
}

/// Copies a file the owner chose (or dropped) into the site for a media block prop (#2366), and
/// returns the root-relative path the prop stores (`/audio/episode-1.mp3`). The rule is the same
/// every time: `public/<kind folder>/<tidied file name>`.
///
/// - The name keeps the owner's own words, tidied to lower-case letters, digits and dashes, so the
///   address is safe on every host and in the template's `sitePath` check.
/// - A name already in use by the **same** file is reused (choosing the same file twice makes one
///   copy); one in use by a **different** file gets `-2`, `-3`, … and is never overwritten.
/// - A picture (the Video Player's poster) goes through ``WYSIWYGImageAssetIngestor`` instead, so
///   it gets the same conversion, size cap and location removal as a dropped picture.
public enum WYSIWYGMediaAssetImporter {
    /// `LogCenter` source string — shared with the drop pipeline so a media drop reads as one run
    /// in the debug pane.
    public static let logSource = WYSIWYGImageAssetIngestor.logSource

    public enum ImportError: Error, Equatable {
        /// The file's type isn't one `kind` accepts.
        case unsupportedFile(kind: WYSIWYGMediaFileKind, fileName: String)
        /// The picture was refused by the image pipeline (a format browsers can't show that
        /// couldn't be converted, or location data that couldn't be removed). Already logged.
        case imageRefused(fileName: String)
    }

    /// Longest tidied base name, so a long file name doesn't make an unwieldy address.
    static let maximumBaseNameLength = 80

    /// Copies `sourceURL` into the site and returns its root-relative path.
    ///
    /// - Important: Synchronous and potentially slow (a video can be gigabytes, a picture is
    ///   re-encoded). Call it off the main actor.
    /// - Throws: ``ImportError`` for a file `kind` doesn't accept or a refused picture, and
    ///   whatever `FileManager` throws when the copy fails.
    public static func importFile(
        at sourceURL: URL, kind: WYSIWYGMediaFileKind, siteDirectory: URL,
        fileManager: FileManager = .default, logCenter: LogCenter = .shared
    ) throws -> String {
        let originalName = sourceURL.lastPathComponent
        guard kind.accepts(fileNamed: originalName) else {
            log("\(originalName) isn't a \(kind.rawValue) file this block can use — not added", to: logCenter)
            throw ImportError.unsupportedFile(kind: kind, fileName: originalName)
        }
        if kind == .image {
            let bytes = try Data(contentsOf: sourceURL)
            guard let path = try WYSIWYGImageAssetIngestor.ingest(
                bytes: bytes, siteDirectory: siteDirectory, fileManager: fileManager, logCenter: logCenter)
            else { throw ImportError.imageRefused(fileName: originalName) }
            return path
        }

        let directory = siteDirectory
            .appendingPathComponent("public", isDirectory: true)
            .appendingPathComponent(kind.publicSubdirectory, isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

        let (base, fileExtension) = tidiedName(originalName, fallback: kind.rawValue)
        var counter = 1
        while true {
            let name = counter == 1 ? "\(base).\(fileExtension)" : "\(base)-\(counter).\(fileExtension)"
            let destination = directory.appendingPathComponent(name)
            let path = "/\(kind.publicSubdirectory)/\(name)"
            if fileManager.fileExists(atPath: destination.path) {
                if fileManager.contentsEqual(atPath: destination.path, andPath: sourceURL.path) {
                    log("\(originalName) is already on the site as \(path) — reusing it", stream: .stdout, to: logCenter)
                    return path
                }
                counter += 1
                continue
            }
            try fileManager.copyItem(at: sourceURL, to: destination)
            log("added \(originalName) to the site as \(path)", stream: .stdout, to: logCenter)
            return path
        }
    }

    /// `"My Episode #1.MP3"` → `("my-episode-1", "mp3")`. A name with nothing left after tidying
    /// uses `fallback`.
    static func tidiedName(_ fileName: String, fallback: String) -> (base: String, fileExtension: String) {
        let fileExtension = (fileName as NSString).pathExtension.lowercased()
        let stem = (fileName as NSString).deletingPathExtension
        let folded = stem.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil).lowercased()
        var base = ""
        var lastWasDash = false
        for scalar in folded.unicodeScalars {
            if ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) {
                base.unicodeScalars.append(scalar)
                lastWasDash = false
            } else if !lastWasDash, !base.isEmpty {
                base.append("-")
                lastWasDash = true
            }
        }
        while base.hasSuffix("-") { base.removeLast() }
        if base.count > maximumBaseNameLength {
            base = String(base.prefix(maximumBaseNameLength))
            while base.hasSuffix("-") { base.removeLast() }
        }
        return (base.isEmpty ? fallback : base, fileExtension)
    }

    private static func log(_ text: String, stream: LogCenter.Stream = .stderr, to logCenter: LogCenter) {
        Task { await logCenter.append(source: logSource, stream: stream, text: text) }
    }
}
