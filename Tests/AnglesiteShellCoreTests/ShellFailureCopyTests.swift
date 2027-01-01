// The Linux and Windows shells' owner copy for open and preview failures (#2292). Runs on the plain Linux CI
// leg with the rest of AnglesiteShellCoreTests, so it also covers the shared
// `OwnerPhrasing.previewKind(for:)` classification against the runtimes' real message openers.
import Foundation
import Testing
@testable import AnglesiteCore
@testable import AnglesiteShellCore

@Suite("ShellFailureCopy")
struct ShellFailureCopyTests {
    private struct MarkerMissing: Error {}

    @Test("an unopenable package gets owner copy, and the error goes only to detail")
    func openFailed() {
        let failure = ShellFailureCopy.openFailed(MarkerMissing())
        #expect(failure.summary == "Anglesite couldn't open this site. The site's files are unchanged. Choose a folder that ends in .anglesite, then try again.")
        #expect(!failure.summary.contains("MarkerMissing"))
        #expect(failure.detail?.contains("MarkerMissing") == true)
    }

    @Test("an unreadable marker asks to check the folder, not to choose another one")
    func openFailedUnreadableMarker() {
        let url = URL(fileURLWithPath: "/sites/Shop.anglesite/Info.plist")
        let failure = ShellFailureCopy.openFailed(
            AnglesitePackage.PackageError.markerUnreadable(url, underlying: MarkerMissing()))
        #expect(failure.summary.hasPrefix("Anglesite couldn't read this site."))
        #expect(!failure.summary.contains("Choose a folder"))
        let missing = ShellFailureCopy.openFailed(AnglesitePackage.PackageError.markerMissing(url))
        #expect(missing.summary.contains("Choose a folder that ends in .anglesite"))
    }

    @Test("a boot failure hides the container error behind detail")
    func bootFailure() {
        let message = "\(PreviewFailureText.localStartFailed): guest process launch failed: timed out"
        let failure = ShellFailureCopy.preview(message: message)
        #expect(failure.summary == "Anglesite couldn't start the preview. Your site is unchanged. Open the site again.")
        #expect(!failure.summary.contains("podman"))
        #expect(failure.detail == message)
    }

    @Test("each runtime opener classifies to its kind")
    func classification() {
        let cases: [(String, PreviewFailureKind)] = [
            ("\(PreviewFailureText.virtualizationUnavailable) — using the remote runtime instead.", .virtualizationUnavailable),
            ("\(PreviewFailureText.runtimeUnavailable), but it is not available yet (x).", .runtimeUnavailable),
            ("\(PreviewFailureText.imageUnavailable): missing", .imageMissing),
            ("\(PreviewFailureText.imageDownloadFailed): i/o timeout", .imageDownloadFailed),
            ("\(PreviewFailureText.cloneFailed): fatal: not a git repository", .couldNotLoadSite),
            ("\(PreviewFailureText.handshakeFailed) (protocol 3). If you're developing…", .previewOutOfDate),
            ("\(PreviewFailureText.dependencyConflict): a needs b", .partsDontFit),
            (PreviewFailureText.notConnected, .notConnected),
            ("\(PreviewFailureText.signInRejected) Reconnect your account.", .signInRejected),
            ("\(PreviewFailureText.cloudflareUnreachable): timed out", .cloudflareUnreachable),
            ("\(PreviewFailureText.localStartFailed): boom", .couldNotStart),
            ("\(PreviewFailureText.remoteStartFailed): boom", .couldNotStart),
            // The vmnet diagnosis arrives inside a boot-failure opener; it still wins.
            ("\(PreviewFailureText.localStartFailed): The macOS vmnet service reported \(PreviewFailureText.networkingMarker) (1002).", .networkingStuck),
            ("Editing from this device isn't available yet.", .unknown),
        ]
        for (message, kind) in cases {
            #expect(OwnerPhrasing.previewKind(for: message) == kind, "\(message)")
        }
    }

    @Test("an unrecognized message is shown as-is with no detail")
    func unknownPassesThrough() {
        let failure = ShellFailureCopy.preview(message: "  Something the owner can read.  ")
        #expect(failure == .init(summary: "Something the owner can read.", detail: nil))
    }

    @Test("no recognized kind puts the raw message on the status page")
    func everyKnownKindHidesTheMessage() {
        let raw = "RAW-TECHNICAL-TEXT"
        let openers = [
            PreviewFailureText.imageUnavailable, PreviewFailureText.imageDownloadFailed,
            PreviewFailureText.cloneFailed,
            PreviewFailureText.handshakeFailed, PreviewFailureText.dependencyConflict,
            PreviewFailureText.cloudflareUnreachable, PreviewFailureText.localStartFailed,
            PreviewFailureText.remoteStartFailed, PreviewFailureText.runtimeUnavailable,
        ]
        for opener in openers {
            let failure = ShellFailureCopy.preview(message: "\(opener): \(raw)")
            #expect(!failure.summary.contains(raw), "\(opener)")
            #expect(failure.detail?.contains(raw) == true, "\(opener)")
        }
    }

    #if canImport(Glibc)
    @Test("podman missing and image missing each reach their own next step, end to end")
    func podmanFailuresReachTheirNextSteps() {
        let noPodman = PodmanContainerControl.runFailure(exitCode: 127, output: "flatpak-spawn: podman: not found")
        let noPodmanCopy = ShellFailureCopy.preview(message: LocalContainerSiteRuntime.friendlyMessage(for: noPodman))
        #expect(noPodmanCopy.summary.contains("Install Podman"))

        let noImage = PodmanContainerControl.runFailure(
            exitCode: 125, output: "Error: localhost/anglesite-dev:latest: image not known")
        let noImageCopy = ShellFailureCopy.preview(message: LocalContainerSiteRuntime.friendlyMessage(for: noImage))
        #expect(noImageCopy.summary.contains("Reinstall Anglesite"))

        // A spawn error that never started the process is the tool missing, too.
        let spawn = LocalContainerError.runtimeMissing("podman run failed: No such file or directory")
        #expect(OwnerPhrasing.previewKind(for: LocalContainerSiteRuntime.friendlyMessage(for: spawn)) == .runtimeUnavailable)

        let other = PodmanContainerControl.runFailure(exitCode: 126, output: "OCI runtime error")
        #expect(other == .bootFailed("podman run failed (exit 126): OCI runtime error"))
    }
    #endif

    @Test("a Mac with no local runtime: only host limits say \"can't\"; a damaged install says reinstall")
    func noLocalRuntimeMessageRouting() {
        let damaged = PreviewFailureText.noLocalRuntimeMessage(hostCanRunContainers: true, reason: "image missing")
        #expect(OwnerPhrasing.previewKind(for: damaged) == .imageMissing)
        let host = PreviewFailureText.noLocalRuntimeMessage(hostCanRunContainers: false, reason: "Apple Silicon is required")
        #expect(OwnerPhrasing.previewKind(for: host) == .runtimeUnavailable)
    }
}
