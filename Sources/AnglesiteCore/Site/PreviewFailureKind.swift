import Foundation

/// Why a site's preview didn't start, sorted from the `message` of `SiteRuntimeState.failed`
/// (#2292). That message is technical: it can hold a container error, a Cloudflare reply, or a
/// developer hint. Each shell (the Mac's preview pane, the Linux status page) words these cases
/// as owner copy and keeps the message itself for Show Details.
///
/// The runtimes build their messages from the ``PreviewFailureText`` openers below, so the
/// classification keys off text this module owns, never off a third-party error string.
public enum PreviewFailureKind: String, Equatable, Sendable, CaseIterable {
    /// This computer can't run a virtual machine. Only the Windows app finds this out
    /// (`LocalContainerError.virtualizationUnavailable`), when virtualization is off in the PC's firmware.
    case virtualizationUnavailable
    /// This computer can't run the local preview: the Mac's hardware or OS can't, or (on Linux)
    /// the container tool isn't installed. A broken install is ``imageMissing`` instead.
    case runtimeUnavailable
    /// The organization that manages the computer doesn't allow containers. Only the Windows app can
    /// tell this from ``runtimeUnavailable``.
    case blockedByOrganization
    /// The bundled preview image is missing or unreadable.
    case imageMissing
    /// The published preview image couldn't be downloaded. Only the Linux app downloads one.
    case imageDownloadFailed
    /// The site couldn't be copied into the preview.
    case couldNotLoadSite
    /// The preview's editing service didn't accept the app's connection (an out-of-date image).
    case previewOutOfDate
    /// The Mac's virtual-machine networking is stuck. "Restart Networking" can fix it.
    case networkingStuck
    /// The site's dependencies conflict, so they couldn't be installed.
    case partsDontFit
    /// No Cloudflare account is connected for the remote preview.
    case notConnected
    /// Cloudflare refused the stored sign-in.
    case signInRejected
    /// Cloudflare couldn't be reached.
    case cloudflareUnreachable
    /// The preview (local or remote) didn't start, for another reason.
    case couldNotStart
    /// The message is already owner copy, or unrecognized — show it as-is.
    case unknown
}

/// The openers each runtime starts its `SiteRuntimeState.failed` message with. Shared with
/// ``OwnerPhrasing/previewKind(for:)`` so a reworded message can't silently fall through to
/// ``PreviewFailureKind/unknown``.
public enum PreviewFailureText {
    public static let virtualizationUnavailable = "This Mac can't run a local preview"
    public static let runtimeUnavailable = "Local container runtime is required"
    public static let blockedByOrganization = "This organization doesn't allow a local preview"
    public static let imageUnavailable = "The preview image isn't available"
    public static let imageDownloadFailed = "Couldn't download the preview image"
    public static let cloneFailed = "Couldn't load this site into the preview"
    public static let handshakeFailed = "The local preview sidecar rejected the connection"
    public static let dependencyConflict = "The site's pieces stopped fitting together"
    public static let notConnected = "Connect a Cloudflare account to preview this site."
    public static let signInRejected = "Cloudflare rejected the session."
    public static let cloudflareUnreachable = "Couldn't reach Cloudflare"
    public static let localStartFailed = "Couldn't start the local preview"
    public static let remoteStartFailed = "Couldn't start the remote preview"
    /// The marker `VmnetFailureRecovery` puts in a recognized vmnet failure.
    public static let networkingMarker = "VMNET_MEM_FAILURE"

    /// The `.failed` message for a Mac with no usable local runtime (`LiveSiteRuntimeFactory`).
    /// Only a host that can't run containers (not Apple Silicon, OS too old) is
    /// ``PreviewFailureKind/runtimeUnavailable``. A missing bundled image, kernel, or init
    /// filesystem — or a build missing its virtualization entitlement — is a damaged install,
    /// so it gets the ``PreviewFailureKind/imageMissing`` opener and its "reinstall" copy.
    ///
    /// - Parameters:
    ///   - hostCanRunContainers: `false` when the hardware or OS rules containers out.
    ///   - reason: The technical reasons, for Show Details.
    public static func noLocalRuntimeMessage(hostCanRunContainers: Bool, reason: String) -> String {
        hostCanRunContainers
            ? "\(imageUnavailable): \(reason)"
            : "\(runtimeUnavailable), but it is not available yet (\(reason))."
    }
}

extension OwnerPhrasing {
    /// Maps a `SiteRuntimeState.failed` message to a ``PreviewFailureKind``.
    public static func previewKind(for message: String) -> PreviewFailureKind {
        let m = message.trimmingCharacters(in: .whitespacesAndNewlines)
        // The vmnet diagnosis can arrive wrapped in a boot-failure opener, so check it first.
        if m.contains(PreviewFailureText.networkingMarker) { return .networkingStuck }
        let openers: [(String, PreviewFailureKind)] = [
            (PreviewFailureText.virtualizationUnavailable, .virtualizationUnavailable),
            (PreviewFailureText.runtimeUnavailable, .runtimeUnavailable),
            (PreviewFailureText.blockedByOrganization, .blockedByOrganization),
            (PreviewFailureText.imageUnavailable, .imageMissing),
            (PreviewFailureText.imageDownloadFailed, .imageDownloadFailed),
            (PreviewFailureText.cloneFailed, .couldNotLoadSite),
            (PreviewFailureText.handshakeFailed, .previewOutOfDate),
            (PreviewFailureText.dependencyConflict, .partsDontFit),
            (PreviewFailureText.notConnected, .notConnected),
            (PreviewFailureText.signInRejected, .signInRejected),
            (PreviewFailureText.cloudflareUnreachable, .cloudflareUnreachable),
            (PreviewFailureText.localStartFailed, .couldNotStart),
            (PreviewFailureText.remoteStartFailed, .couldNotStart),
        ]
        return openers.first { m.hasPrefix($0.0) }?.1 ?? .unknown
    }
}
