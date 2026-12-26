import Foundation
import Observation
import AnglesiteCore

/// App-wide state for the on-demand screening model (#2068): whether the Kev-0.5B assets are
/// installed on this Mac, a download in flight, or the last attempt's failure. One instance
/// (`shared`) because Settings ▸ General and every site window's one-time offer act on the same
/// per-Mac directory (`KevModelLocator.defaultDirectory`), not on a site.
///
/// Owner vocabulary only on the surface (decision D1): "Downloading…", "Ready", and a
/// `KevModelFailure` note. Byte counts, digests and paths go to the Debug pane via `KevModelDownloader`'s
/// own logging and the lines this model adds.
@MainActor
@Observable
final class KevModelDownloadModel {
    static let shared = KevModelDownloadModel()

    enum Status: Equatable {
        /// Probed, and no model directory is present.
        case notInstalled
        case downloading(KevModelDownloadProgress)
        case installed
        /// The last download or removal failed (`action`, which Try Again repeats). `failure` is
        /// the owner copy, with the raw reason under Show Details (#2292); the Debug pane gets the
        /// same reason from this model's log lines.
        case failed(FailedAction, OwnerFacingCopy.Failure)
    }

    enum FailedAction: Equatable {
        case download
        case remove
    }

    private(set) var status: Status = .notInstalled
    /// Whether there is anything to offer at all: a download is pinned, or a model is already
    /// installed (so it can be removed).
    var isAvailable: Bool { KevModelAssetPin.isConfigured || status != .notInstalled }

    private var downloadTask: Task<Void, Never>?

    private init() {
        Task { await refresh() }
    }

    /// Re-probes the model directory, first sweeping any staging directory a previous run left
    /// behind (a crash or quit mid-download can strand up to the full asset size). Off the main
    /// actor: directory listing plus five `fileExists` calls under Application Support.
    func refresh() async {
        if case .downloading = status { return }
        let installed = await Task.detached {
            if let directory = KevModelLocator.defaultDirectory() { KevModelDownloader.sweepLeftovers(besides: directory) }
            return KevModelLocator.installedAssets() != nil
        }.value
        switch (installed, status) {
        case (true, _): status = .installed
        case (false, .failed): break  // keep the failure visible until the next attempt
        case (false, _): status = .notInstalled
        }
    }

    /// Starts the download unless one is already running. Progress lands in ``status``; the
    /// screening factory picks the installed directory up on the next site open with no further
    /// wiring (`InteractionScreenerFactory.makeDefault`).
    func download() {
        guard downloadTask == nil else { return }
        guard let downloader = KevModelDownloader.makeDefault() else {
            // No Application Support directory: nowhere to install. Visible, not silent.
            status = .failed(.download, KevModelFailure.noInstallLocation)
            Task {
                await LogCenter.shared.append(source: "KevModelDownload", stream: .stderr,
                                              text: "Screening model download failed: no Application Support directory")
            }
            return
        }
        status = .downloading(KevModelDownloadProgress(bytesReceived: 0, bytesExpected: 0, filesCompleted: 0, fileCount: 0))
        downloadTask = Task { [weak self] in
            defer { self?.downloadTask = nil }
            do {
                try await downloader.install { [weak self] progress in
                    await MainActor.run { [weak self] in self?.status = .downloading(progress) }
                }
                self?.status = .installed
            } catch is CancellationError {
                // The owner stopped it (``cancel()``); the downloader already removed its staging.
                self?.status = .notInstalled
            } catch {
                self?.status = .failed(.download, KevModelFailure.download(error))
                await LogCenter.shared.append(source: "KevModelDownload", stream: .stderr,
                                              text: "Screening model download failed: \(error)")
            }
        }
    }

    /// Stops an in-flight download. The transfer is cancelled at the transport, the staging
    /// directory is removed, and the model directory is untouched.
    func cancel() {
        downloadTask?.cancel()
    }

    /// Deletes the installed model; the screen returns to inert on the next site open.
    func remove() async {
        guard let directory = KevModelLocator.defaultDirectory() else { return }
        do {
            try await Task.detached { try KevModelDownloader.remove(at: directory) }.value
            status = .notInstalled
            await LogCenter.shared.append(source: "KevModelDownload", stream: .stdout,
                                          text: "Screening model removed from \(directory.path)")
        } catch {
            status = .failed(.remove, KevModelFailure.remove(error))
            await LogCenter.shared.append(source: "KevModelDownload", stream: .stderr,
                                          text: "Screening model removal failed: \(error)")
        }
    }
}

/// Owner-facing copy for a failed screening-model download or removal (#2068, #2292): what
/// happened, what is safe, and the next step. Byte counts, digests, URLs and paths stay in
/// `detail` (Show Details) and the Debug pane.
enum KevModelFailure {
    /// There is no Application Support directory, so there is nowhere to install. Nothing was
    /// thrown; the detail names the missing directory for Show Details.
    static var noInstallLocation: OwnerFacingCopy.Failure {
        OwnerFacingCopy.Failure(
            summary: OwnerPhrasing.compose(
                happened: String(localized: "Anglesite couldn't download the screening model."),
                safe: String(localized: "Nothing was installed."),
                next: nil),
            detail: "No Application Support directory")
    }

    /// The downloader removes its staging directory on failure, so nothing is left behind. The
    /// next step depends on the cause (#2443 review): only a failed fetch is about the owner's
    /// connection; a full disk needs space freed first; anything else (a digest or size
    /// mismatch, a bad manifest, a failed move) gets a plain retry rather than a guess.
    static func download(_ error: any Error) -> OwnerFacingCopy.Failure {
        let happened = String(localized: "Anglesite couldn't download the screening model.")
        let next: String
        switch error as? KevModelDownloadError {
        case .insufficientDiskSpace(let required, _):
            let size = ByteCountFormatter.string(fromByteCount: required, countStyle: .file)
            return OwnerFacingCopy.failure(
                String(localized: "Your Mac doesn't have enough free space for the screening model (\(size))."),
                safe: String(localized: "Nothing was installed."),
                next: String(localized: "Free up some space, then click Try Again."),
                error: error)
        case .fetchFailed, nil:
            next = String(localized: "Check your internet connection, then click Try Again.")
        case .notConfigured, .manifestDigestMismatch, .invalidManifest, .fileSizeMismatch,
             .fileExceedsManifestSize, .fileDigestMismatch, .installFailed:
            next = String(localized: "Click Try Again.")
        }
        return OwnerFacingCopy.failure(
            happened, safe: String(localized: "Nothing was installed."), next: next, error: error)
    }

    /// Part of the model can be gone, so the copy makes no claim about what is left.
    static func remove(_ error: any Error) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't remove the screening model."),
            next: String(localized: "Click Try Again."),
            error: error)
    }
}
