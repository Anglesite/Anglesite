import Foundation
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif
#if canImport(AVFoundation)
@preconcurrency import AVFoundation
#endif

/// The kind of file a media block prop holds (#2366): the Audio Player's sound file, the Video
/// Player's video, its captions, and its poster picture. It decides which files the inspector's
/// **Choose…** panel offers and where ``WYSIWYGMediaAssetImporter`` puts the copy in the site, so
/// the owner picks a file and never types or sees a path.
///
/// Accepted files are matched by extension, not `UTType` conformance, so the rule is the same on
/// every platform (`UniformTypeIdentifiers` is Darwin-only) and only names formats browsers play:
/// an AIFF file conforms to `public.audio` but no browser plays it on a web page. What a file really
/// is, its first bytes say (`publishedExtension(of:named:)`).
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
        case .image: ["jpg", "jpeg", "png", "gif", "webp", "avif", "heic", "tif", "tiff", "bmp", "svg"]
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

    /// The extension that the copy of a file gets on the site, from what the file is. A WebM video with
    /// the name `tour.ogv` becomes `tour.webm`, because the host gives a file its type by its extension.
    ///
    /// - Parameters:
    ///   - type: The type that the file's first bytes show.
    ///   - fileExtension: The file's own extension, in lower case.
    /// - Returns: The extension, or `nil` when the file isn't one that this kind can use.
    func publishedExtension(of type: SniffedFileType?, named fileExtension: String) -> String? {
        func own(_ known: [String], or usual: String) -> String { known.contains(fileExtension) ? fileExtension : usual }
        switch (self, type) {
        // A picture has its own checks (``WYSIWYGImageAssetIngestor``), and captions are text.
        case (.image, _), (.captions, _): return fileExtension
        // AAC and FLAC files can also start with an ID3 tag.
        case (.audio, .mp3): return own(["aac", "flac"], or: "mp3")
        case (.audio, .ogg): return own(["ogg", "oga", "opus"], or: "ogg")
        case (.audio, .mp4), (.audio, .m4a): return "m4a"
        case (.audio, .wave): return "wav"
        case (.audio, .flac): return "flac"
        case (.audio, .aac): return "aac"
        case (.video, .webm): return "webm"
        case (.video, .ogg): return "ogv"
        case (.video, .mp4), (.video, .quickTime): return "mp4"
        // AVFoundation reads more of these than there are patterns for, and refuses what isn't a video.
        case (.video, _) where WYSIWYGMediaAssetImporter.reexportedVideoExtensions.contains(fileExtension): return "mp4"
        default: return nil
        }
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
/// - Only a regular file is accepted: an alias or symlink is followed to the file it names, and a
///   folder is refused, so nothing in `public/` ever points outside the site.
/// - Nothing over ``maximumFileSize`` is added: Cloudflare refuses to publish a larger file, and
///   the copy also lands in the site's git history.
/// - The copy's extension is that of what the file is, by its first bytes. A file that isn't a sound or a
///   video at all, such as a web page with the name `song.mp3`, is refused.
/// - A QuickTime-family video (`.mov`, `.mp4`, `.m4v`, or one of these with another name) is
///   re-exported as H.264/AAC `.mp4` with location and other personal metadata removed (`AVMetadataItemFilter.forSharing()`). An
///   iPhone recording is HEVC `.mov` with GPS coordinates in it: as is, it plays in Safari only
///   and publishes where it was filmed. Where AVFoundation isn't available, those videos are
///   refused rather than copied with their location.
/// - A picture (the Video Player's poster) goes through ``WYSIWYGImageAssetIngestor`` instead, so
///   it gets the same conversion, size cap and location removal as a dropped picture.
public enum WYSIWYGMediaAssetImporter {
    /// `LogCenter` source string — shared with the drop pipeline so a media drop reads as one run
    /// in the debug pane.
    public static let logSource = WYSIWYGImageAssetIngestor.logSource

    /// Cloudflare's per-file limit for a published asset (25 MiB) — the same number the template's
    /// pre-deploy check enforces (`MAX_ASSET_SIZE` in `scripts/asset-manifest.ts`).
    public static let maximumFileSize = 26_214_400

    /// Extensions of the videos re-exported through AVFoundation; the others (`.webm`, `.ogv`) are copied
    /// as they are, since AVFoundation can't read them and they rarely carry location.
    static let reexportedVideoExtensions: Set<String> = ["mov", "mp4", "m4v"]

    public enum ImportError: Error, Equatable {
        /// The file's type isn't one `kind` accepts, by its name or by its first bytes.
        case unsupportedFile(kind: WYSIWYGMediaFileKind, fileName: String)
        /// The item isn't a regular file (a folder, or an alias whose file is gone).
        case notAFile(fileName: String)
        /// The file (after conversion, for a video) is larger than ``maximumFileSize``.
        case tooLarge(fileName: String, byteCount: Int)
        /// The video couldn't be read or converted (or, off Apple platforms, can't have its
        /// location removed). Already logged.
        case videoNotConverted(fileName: String)
        /// The picture was refused by the image pipeline (a format browsers can't show that
        /// couldn't be converted, or location data that couldn't be removed). Already logged.
        case imageRefused(fileName: String)
    }

    /// Longest tidied base name, so a long file name doesn't make an unwieldy address.
    static let maximumBaseNameLength = 80

    /// Copies `sourceURL` into the site and returns its root-relative path.
    ///
    /// - Important: Potentially slow (a video is re-encoded, a picture re-compressed). Call it off
    ///   the main actor.
    /// - Throws: ``ImportError`` for a file this block can't use, and whatever `FileManager`
    ///   throws when the copy fails.
    public static func importFile(
        at sourceURL: URL, kind: WYSIWYGMediaFileKind, siteDirectory: URL,
        maximumFileSize: Int = maximumFileSize,
        fileManager: FileManager = .default, logCenter: LogCenter = .shared
    ) async throws -> String {
        let originalName = sourceURL.lastPathComponent
        let resolved = sourceURL.resolvingSymlinksInPath()
        guard kind.accepts(fileNamed: originalName) || kind.accepts(fileNamed: resolved.lastPathComponent) else {
            log("\(originalName) isn't a \(kind.rawValue) file this block can use — not added", to: logCenter)
            throw ImportError.unsupportedFile(kind: kind, fileName: originalName)
        }
        let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true else {
            log("\(originalName) isn't a regular file (a folder, or an alias to a missing file) — not added", to: logCenter)
            throw ImportError.notAFile(fileName: originalName)
        }
        if kind == .image {
            let bytes = try Data(contentsOf: resolved)
            guard let path = try WYSIWYGImageAssetIngestor.ingest(
                bytes: bytes, siteDirectory: siteDirectory, fileManager: fileManager, logCenter: logCenter)
            else { throw ImportError.imageRefused(fileName: originalName) }
            return path
        }

        let (base, nameExtension) = tidiedName(originalName, fallback: kind.rawValue)
        let type = SniffedFileType(contentsOf: resolved)
        guard let fileExtension = kind.publishedExtension(of: type, named: nameExtension) else {
            log("\(originalName) isn't a \(kind.rawValue) file this block can use: its first bytes are those of \(type?.mimeType ?? "no known type") — not added", to: logCenter)
            throw ImportError.unsupportedFile(kind: kind, fileName: originalName)
        }
        if kind == .video, reexportedVideoExtensions.contains(fileExtension) {
            // AVFoundation goes by the extension of a file, unless it is told the type.
            let realType = reexportedVideoExtensions.contains(nameExtension) ? nil : type
            let exported = try await reexportVideo(resolved, type: realType, originalName: originalName, fileManager: fileManager, logCenter: logCenter)
            defer { try? fileManager.removeItem(at: exported.deletingLastPathComponent()) }
            try checkSize(of: exported, originalName: originalName, limit: maximumFileSize, logCenter: logCenter)
            return try place(exported, base: base, fileExtension: "mp4", kind: kind, originalName: originalName,
                             siteDirectory: siteDirectory, fileManager: fileManager, logCenter: logCenter)
        }
        try checkSize(of: resolved, originalName: originalName, limit: maximumFileSize, logCenter: logCenter)
        return try place(resolved, base: base, fileExtension: fileExtension, kind: kind, originalName: originalName,
                         siteDirectory: siteDirectory, fileManager: fileManager, logCenter: logCenter)
    }

    private static func checkSize(of url: URL, originalName: String, limit: Int, logCenter: LogCenter) throws {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= limit else {
            log("\(originalName) is \(size) bytes, over the \(limit)-byte limit for a published file — not added", to: logCenter)
            throw ImportError.tooLarge(fileName: originalName, byteCount: size)
        }
    }

    /// Copies `file` to `public/<folder>/<base>.<ext>`, reusing an identical file already there
    /// and numbering past a different one.
    private static func place(
        _ file: URL, base: String, fileExtension: String, kind: WYSIWYGMediaFileKind, originalName: String,
        siteDirectory: URL, fileManager: FileManager, logCenter: LogCenter
    ) throws -> String {
        let directory = siteDirectory
            .appendingPathComponent("public", isDirectory: true)
            .appendingPathComponent(kind.publicSubdirectory, isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        var counter = 1
        while true {
            let name = counter == 1 ? "\(base).\(fileExtension)" : "\(base)-\(counter).\(fileExtension)"
            let destination = directory.appendingPathComponent(name)
            let path = "/\(kind.publicSubdirectory)/\(name)"
            if fileManager.fileExists(atPath: destination.path) {
                if fileManager.contentsEqual(atPath: destination.path, andPath: file.path) {
                    log("\(originalName) is already on the site as \(path) — reusing it", stream: .stdout, to: logCenter)
                    return path
                }
                counter += 1
                continue
            }
            try fileManager.copyItem(at: file, to: destination)
            log("added \(originalName) to the site as \(path)", stream: .stdout, to: logCenter)
            return path
        }
    }

    /// Re-exports `source` as H.264/AAC `.mp4` with personal metadata (location, device, owner)
    /// removed, into a fresh temporary directory the caller deletes. `type` is what the file is, when
    /// its name says something else. Throws
    /// ``ImportError/videoNotConverted(fileName:)`` (logged) when that can't be done.
    private static func reexportVideo(
        _ source: URL, type: SniffedFileType?, originalName: String, fileManager: FileManager, logCenter: LogCenter
    ) async throws -> URL {
        #if canImport(AVFoundation)
        let directory = fileManager.temporaryDirectory.appendingPathComponent("anglesite-media-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let output = directory.appendingPathComponent("video.mp4")
        let asset = AVURLAsset(url: source, options: type.map { [AVURLAssetOverrideMIMETypeKey: $0.mimeType] })
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            try? fileManager.removeItem(at: directory)
            log("couldn't start converting \(originalName) — not added", to: logCenter)
            throw ImportError.videoNotConverted(fileName: originalName)
        }
        session.metadataItemFilter = .forSharing()
        session.shouldOptimizeForNetworkUse = true
        do {
            try await session.export(to: output, as: .mp4)
        } catch {
            try? fileManager.removeItem(at: directory)
            log("couldn't convert \(originalName) to a web video: \(error.localizedDescription) — not added", to: logCenter)
            throw ImportError.videoNotConverted(fileName: originalName)
        }
        log("converted \(originalName) to a web video with location data removed", stream: .stdout, to: logCenter)
        return output
        #else
        log("\(originalName) can't have its location data removed on this platform — not added", to: logCenter)
        throw ImportError.videoNotConverted(fileName: originalName)
        #endif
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
