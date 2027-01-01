import Foundation
import SwiftUI
import AnglesiteCore

/// Owner copy for a drop onto the edit preview that didn't work (#2334): a palette block, a
/// picture, a sound or a video file. Before #2334 each of these failures went only to the Debug
/// pane, and the owner saw nothing happen. Each summary has the three-part shape from #2292: what
/// happened, what is safe, and the next step. The technical reason goes in `detail`, behind the
/// banner's Show Details; the Debug pane has it too.
enum WYSIWYGDropFailure {
    /// What the owner dropped, as the summary names it.
    enum Subject: Equatable {
        case block, image, sound, video

        /// The subject for a dropped file of `kind`. Only sound and video files start a player
        /// block (`insertDroppedMedia`); the other kinds read as a picture.
        init(_ kind: WYSIWYGMediaFileKind) {
            switch kind {
            case .audio: self = .sound
            case .video: self = .video
            case .captions, .image: self = .image
            }
        }
    }

    /// The drop found no place on the page. Nothing was added or copied.
    static func noPlace(_ reason: WYSIWYGDropTargetFailure, subject: Subject) -> OwnerFacingCopy.Failure {
        let next: String
        switch reason {
        case .editorNotReady, .pageUnreachable:
            next = String(localized: "Wait until the page finishes loading, then drop it again.")
        case .unreadableAnswer:
            next = String(localized: "Try again.")
        }
        return OwnerFacingCopy.Failure(
            summary: OwnerPhrasing.compose(happened: couldNotAdd(subject), safe: unchanged, next: next),
            detail: reason.technicalDetail)
    }

    /// The dropped picture couldn't be read (`WYSIWYGImageDropHandler.loadImageBytes` returned
    /// `nil`). Nothing was written yet. The reason is in the Debug pane.
    static var unreadableImage: OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't read the image you dropped."),
            safe: unchanged,
            next: String(localized: "Drop it again, or pick a different image."))
    }

    /// The dropped bytes aren't a picture Anglesite can publish (`WYSIWYGImageAssetIngestor.ingest`
    /// returned `nil`: an unknown format, a format that couldn't be converted, or location data
    /// that couldn't be removed). Insert ▸ Image… says this too. Nothing was written. For a drop, the
    /// reason is in the Debug pane.
    static var notUsableImage: OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "Anglesite can't use that file as an image."),
            safe: unchanged,
            next: String(localized: "Try a different image."))
    }

    /// The drawing is on the page, without the parts that aren't safe in a website (``SVGCleaner``).
    static var drawingMadeSafe: OwnerFacingCopy.Failure {
        OwnerFacingCopy.Failure(
            summary: String(localized: "Anglesite added the drawing without some parts that aren't safe in a website, such as a script or a link. Check how it looks on the page."),
            detail: nil)
    }

    /// A Finder file that is neither a picture, a sound nor a video
    /// (`WYSIWYGImageDropHandler.DropContent.unsupported`), by its name or by its first bytes. Nothing was
    /// added to the site.
    static var unsupportedFile: OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "Anglesite can't add that kind of file to a page."),
            safe: unchanged,
            next: String(localized: "Drop an image, a sound or a video file instead."))
    }

    /// The dropped file couldn't be copied into the site. Nothing was added to the page.
    static func notSaved(_ error: any Error, subject: Subject) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(couldNotAdd(subject), safe: unchanged, next: String(localized: "Try again."), error: error)
    }

    /// The canvas refused the insert. A version conflict or a bad target leaves the page as it
    /// was. A set-aside edit (#2251) comes with its own owner message, which says what happened to
    /// the page. A host error makes no "unchanged" promise: the write may have landed before the
    /// error (`SidecarWYSIWYGHostTransport`'s re-fetch failure).
    static func refused(reason: OpRejectionReason, message: String?, subject: Subject) -> OwnerFacingCopy.Failure {
        let detail = "\(reason.rawValue): \(message ?? "no detail")"
        switch reason {
        case .setAside:
            if let message, !message.isEmpty {
                return OwnerFacingCopy.Failure(summary: message, detail: detail)
            }
            return OwnerFacingCopy.Failure(
                summary: OwnerPhrasing.compose(happened: couldNotAdd(subject), next: String(localized: "Try again.")),
                detail: detail)
        case .versionMismatch, .invalidTarget:
            return OwnerFacingCopy.Failure(
                summary: OwnerPhrasing.compose(happened: couldNotAdd(subject), safe: unchanged, next: String(localized: "Try again.")),
                detail: detail)
        case .hostError:
            return OwnerFacingCopy.Failure(
                summary: OwnerPhrasing.compose(happened: couldNotAdd(subject), next: String(localized: "Try again.")),
                detail: detail)
        }
    }

    private static var unchanged: String { String(localized: "Your page is unchanged.") }

    private static func couldNotAdd(_ subject: Subject) -> String {
        switch subject {
        case .block: String(localized: "Anglesite couldn't add the block here.")
        case .image: String(localized: "Anglesite couldn't add the image here.")
        case .sound: String(localized: "Anglesite couldn't add the sound here.")
        case .video: String(localized: "Anglesite couldn't add the video here.")
        }
    }
}

extension WYSIWYGCanvasController {
    /// Shows `failure` on the canvas's drop-failure banner and reads it out with VoiceOver
    /// (#2334). The banner is not a modal alert: a drag that didn't land shouldn't stop the
    /// owner's work (`docs/mac-assed-app-spec.md`).
    func reportDropFailure(_ failure: OwnerFacingCopy.Failure) {
        dropFailure = failure
        AccessibilityNotification.Announcement(failure.summary).post()
    }

    /// Clears the drop-failure banner: the owner dismissed it, or a later drop worked. Any other
    /// edit that applies clears it too (`absorb(_:)`).
    func dismissDropFailure() {
        dropFailure = nil
    }
}

/// The drop-failure message over the edit preview (#2334), bottom-aligned like the effect
/// placement HUD. It stays until the owner dismisses it or a later edit to the page applies
/// (`WYSIWYGCanvasController.absorb(_:)`): a three-part message can't be read — or finished by
/// VoiceOver — in a banner that times out (#2292). With no failure it renders nothing and takes no
/// space. `SiteWindow` hides it while the effect placement HUD is up, which uses the same spot.
struct WYSIWYGDropFailureBanner: View {
    let controller: WYSIWYGCanvasController

    var body: some View {
        if let failure = controller.dropFailure {
            let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(failure.summary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail = failure.detail {
                        FailureDetailsView(detail: detail)
                    }
                }
                // No Esc shortcut: the banner stays up, and a window-wide Esc would take the key
                // from the block editor, which uses it to leave text editing and clear the
                // selection.
                Button("Dismiss") { controller.dismissDropFailure() }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: 560)
            .background(.regularMaterial, in: shape)
            .overlay(shape.stroke(.orange, lineWidth: 1))
            .padding(.bottom, 24)
            .transition(.opacity)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("wysiwyg-drop-failure")
        }
    }
}
