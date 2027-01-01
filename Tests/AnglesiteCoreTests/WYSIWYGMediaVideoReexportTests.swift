#if canImport(AVFoundation) && canImport(CoreVideo)
import AVFoundation
import CoreVideo
import Foundation
import Testing
import AnglesiteTestSupport
@testable import AnglesiteCore

/// #2366 review: an iPhone video is HEVC `.mov` with GPS coordinates in its metadata. The importer
/// must hand the site an `.mp4` that browsers play, with no location in it.
@Suite("WYSIWYGMediaAssetImporter video re-export")
struct WYSIWYGMediaVideoReexportTests {
    /// A real two-frame H.264 QuickTime movie carrying an ISO 6709 location, as a phone writes it.
    static func writeMovieWithLocation(to url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let location = AVMutableMetadataItem()
        location.identifier = .quickTimeMetadataLocationISO6709
        location.dataType = kCMMetadataDataType_QuickTimeMetadataLocation_ISO6709 as String
        location.value = "+37.3349-122.0090+010.000/" as NSString
        writer.metadata = [location]

        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
            kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64,
        ])
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<2 {
            try await waitUntil("writer input ready") { input.isReadyForMoreMediaData }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try #require(adaptor.pixelBufferPool), &buffer)
            #expect(adaptor.append(try #require(buffer), withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 2)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)
    }

    static func hasLocation(_ url: URL) async throws -> Bool {
        let asset = AVURLAsset(url: url)
        let items = try await asset.load(.metadata)
        let identifiers = items.compactMap(\.identifier)
        return identifiers.contains(.quickTimeMetadataLocationISO6709) || identifiers.contains(.commonIdentifierLocation)
    }

    @Test("a phone's video comes into the site as an .mp4 without its location, whatever its name is", arguments: [
        "Shop Tour.MOV", "Shop Tour.webm",
    ])
    func reexportsAndStripsLocation(name: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let site = root.appendingPathComponent("Source", isDirectory: true)
        try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
        let recording = root.appendingPathComponent("recording.mov")
        try await Self.writeMovieWithLocation(to: recording)
        #expect(try await Self.hasLocation(recording), "fixture sanity: the source carries a location")
        let movie = root.appendingPathComponent(name)
        try FileManager.default.moveItem(at: recording, to: movie)

        let path = try await WYSIWYGMediaAssetImporter.importFile(at: movie, kind: .video, siteDirectory: site)

        #expect(path == "/video/shop-tour.mp4")
        let copy = site.appendingPathComponent("public/video/shop-tour.mp4")
        #expect(FileManager.default.fileExists(atPath: copy.path))
        #expect(try await !Self.hasLocation(copy))
        let tracks = try await AVURLAsset(url: copy).loadTracks(withMediaType: .video)
        #expect(!tracks.isEmpty)
    }

    @Test("a file named .mov that isn't a video is refused, not copied")
    func unreadableVideoIsRefused() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let site = root.appendingPathComponent("Source", isDirectory: true)
        try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
        let fake = root.appendingPathComponent("tour.mov")
        try Data("not a movie".utf8).write(to: fake)

        await #expect(throws: WYSIWYGMediaAssetImporter.ImportError.videoNotConverted(fileName: "tour.mov")) {
            try await WYSIWYGMediaAssetImporter.importFile(at: fake, kind: .video, siteDirectory: site)
        }
        #expect(!FileManager.default.fileExists(atPath: site.appendingPathComponent("public/video/tour.mp4").path))
    }
}
#endif
