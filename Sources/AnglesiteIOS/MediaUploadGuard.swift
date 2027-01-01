// Sources/AnglesiteIOS/MediaUploadGuard.swift
import AnglesiteCore
import Foundation

/// The pre-upload size/format check the iOS design's error-handling section calls for (§7):
/// error handling before the media-endpoint request, not capture/compression UX (explicitly out
/// of scope per the parent spec). `MicropubClient.uploadMedia` transports whatever it's handed,
/// so this gate is the caller's — checked here once so the composer and any future capture
/// surface reject the same things the same way.
public enum MediaUploadGuard {
    /// Why an upload was rejected before any network request.
    public enum Rejection: Error, Equatable, Sendable {
        /// The payload exceeds ``maximumBytes``; carries the actual size for the message.
        case tooLarge(bytes: Int)
        /// The picture's type isn't one of ``allowedMIMETypes``; carries that type.
        case unsupportedFormat(mimeType: String)
        /// The bytes aren't those of a picture, or not of the kind that the name says.
        case notAnImage
        /// A zero-byte payload — a failed Photos export, not a real file.
        case empty
    }

    /// The upload ceiling: 25 MB. Cloudflare's free-plan request-body limit is 100 MB, but a
    /// phone uploading over cellular needs a bound long before that; 25 MB clears any
    /// full-resolution HEIC/JPEG photo while stopping multi-minute video-sized mistakes.
    public static let maximumBytes = 25 * 1024 * 1024

    /// The web-servable image formats the posting flow accepts — what the template's `<img>`
    /// pipeline and every browser render. HEIC is deliberately absent: browsers don't render it,
    /// and the picker layer transcodes Photos exports to JPEG before this gate sees them.
    public static let allowedMIMETypes: Set<String> = [
        "image/jpeg", "image/png", "image/gif", "image/webp", "image/avif", "image/svg+xml",
    ]

    /// Checks one candidate upload, and finds the type to send it as. The bytes give the type, so a
    /// picture with the extension of another kind uploads as what it is.
    ///
    /// - Parameters:
    ///   - data: The file bytes as they would be uploaded.
    ///   - claimedType: The MIME type that the file's name gives.
    /// - Returns: The MIME type to upload the file as, or why it can't be uploaded.
    public static func uploadType(of data: Data, claimedType: String) -> Result<String, Rejection> {
        if data.isEmpty { return .failure(.empty) }
        if data.count > maximumBytes { return .failure(.tooLarge(bytes: data.count)) }
        guard let type = SniffedFileType.imageType(of: data, claimed: claimedType) else { return .failure(.notAnImage) }
        return allowedMIMETypes.contains(type) ? .success(type) : .failure(.unsupportedFormat(mimeType: type))
    }
}
