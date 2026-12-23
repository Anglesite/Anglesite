import Foundation
import Observation
import AnglesiteCore

/// Drives the Review Copy sheet (#465): runs the chunked audit, tracks per-finding apply state,
/// and performs the deterministic excerpt-replacement apply. Depends only on `CopyEditAuditing`
/// so tests inject fakes; `auditor == nil` covers only the pre-6.4 toolchain, rendering the
/// disabled-with-explanation state per the LLM policy. Apple Intelligence being off *at runtime*
/// (a Swift 6.4 build, but the model unavailable) is a separate case: the auditor exists but
/// `report?.unavailableMessage` is set instead — the view shows the same explanation for both.
@Observable @MainActor
final class CopyEditReportModel: Identifiable {
    let id = UUID()
    let siteID: String
    let sourceDirectory: URL
    private let auditor: (any CopyEditAuditing)?
    private let conventionsStore: ProjectConventionsStore
    /// Registers an accepted rewrite on the window's undo history as one ⌘Z step (#2318).
    /// Production passes `SiteWindowModel.contentUndoCoordinator.register`; `nil` in tests that
    /// don't care about undo.
    private let registerUndo: ((ContentUndoCoordinator.Mutation) -> Void)?
    /// Commits an accepted rewrite, because a publish leaves out what isn't committed (#2679).
    private let commitPage: SettingsCommitter

    var report: CopyEditReport?
    var running = false
    var appliedFindingIDs: Set<String> = []
    /// Findings the owner dismissed (#2318): their card goes away, nothing is written.
    var dismissedFindingIDs: Set<String> = []
    var annotatedFindingIDs: Set<String> = []
    /// The failure the alert shows (#2292): `errorTitle` heads it, `errorMessage` is the owner
    /// summary, and `errorMessageDetail` is the raw error behind Show Details.
    private(set) var errorFailure: OwnerFacingCopy.Failure?
    private(set) var errorTitle = ""
    var errorMessage: String? { errorFailure?.summary }
    var errorMessageDetail: String? { errorFailure?.detail }

    func dismissError() { errorFailure = nil }

    private func showError(_ title: String, _ failure: OwnerFacingCopy.Failure) {
        errorTitle = title
        errorFailure = failure
    }

    var unavailable: Bool { auditor == nil }

    /// The owner turned the assistant off in Settings (#2318). Read live, so turning it back on
    /// and reopening the sheet works without relaunching.
    var turnedOff: Bool { !AssistantSwitch.isOn() }

    /// Whether `ModelTierNoticeView` should show (#1965 review fix). `unavailable` alone only
    /// covers the pre-6.4-toolchain case — Apple Intelligence going unavailable *at runtime*
    /// (a 6.4+ build, but the on-device model off) surfaces separately via
    /// `report?.unavailableMessage`, which already renders its own "Apple Intelligence Required"
    /// explanation in `content`. Badging the sheet in that state contradicted that explanation.
    var showsModelTierBadge: Bool { !unavailable && !turnedOff && report?.unavailableMessage == nil }

    init(siteID: String, sourceDirectory: URL, conventionsStore: ProjectConventionsStore,
         auditor: (any CopyEditAuditing)? = CopyEditAuditorFactory.makeDefault(),
         registerUndo: ((ContentUndoCoordinator.Mutation) -> Void)? = nil,
         commitPage: SettingsCommitter.Commit? = nil) {
        self.siteID = siteID
        self.sourceDirectory = sourceDirectory
        self.conventionsStore = conventionsStore
        self.auditor = auditor
        self.registerUndo = registerUndo
        self.commitPage = SettingsCommitter(sourceDirectory: sourceDirectory, commit: commitPage)
    }

    /// Whether the finding still waits for the owner's decision.
    func isPending(_ finding: CopyFinding) -> Bool {
        !appliedFindingIDs.contains(finding.id) && !dismissedFindingIDs.contains(finding.id)
    }

    func dismiss(_ finding: CopyFinding) {
        dismissedFindingIDs.insert(finding.id)
    }

    func run() async {
        guard let auditor, !turnedOff, !running else { return }
        running = true
        defer { running = false }
        let chunks = SiteContentChunker.chunks(sourceDirectory: sourceDirectory)
        let conventions = await conventionsStore.load()
        let preamble = BrandVoiceGuidance.preamble(
            conventions: conventions,
            businessType: SiteBusinessType.read(sourceDirectory: sourceDirectory),
            sourceDirectory: sourceDirectory)
        report = await auditor.audit(chunks: chunks, preamble: preamble,
                                     siteID: siteID, siteDirectory: sourceDirectory)
    }

    /// Whether Apply can work: the excerpt must appear verbatim in the file right now.
    func canApply(_ finding: CopyFinding) -> Bool {
        guard !appliedFindingIDs.contains(finding.id),
              let contents = try? String(contentsOf: fileURL(finding), encoding: .utf8) else { return false }
        return CopyRewriteApplier.apply(excerpt: finding.excerpt, rewrite: finding.suggestedRewrite,
                                        contents: contents) != nil
    }

    /// Replaces the finding's excerpt with `rewrite` — the suggestion, or the owner's edit of it
    /// (#2318) — and registers the change as one ⌘Z step in the window's undo history.
    func apply(_ finding: CopyFinding, rewrite: String? = nil) {
        guard isPending(finding) else { return }
        do {
            let url = fileURL(finding)
            let contents = try String(contentsOf: url, encoding: .utf8)
            guard let updated = CopyRewriteApplier.apply(
                excerpt: finding.excerpt, rewrite: rewrite ?? finding.suggestedRewrite, contents: contents) else {
                showError(String(localized: "Rewrite No Longer Fits"), CopyEditFailure.excerptChanged)
                return
            }
            try updated.write(to: url, atomically: true, encoding: .utf8)
            appliedFindingIDs.insert(finding.id)
            commitPage([finding.filePath], "anglesite: apply copy suggestion")
            registerUndo?(ContentUndoCoordinator.Mutation(
                relativePath: finding.filePath, before: contents, after: updated,
                actionName: String(localized: "Copy Suggestion")))
        } catch {
            showError(String(localized: "Couldn't Apply the Rewrite"), CopyEditFailure.applyFailed(error))
        }
    }

    func saveAsAnnotation(_ finding: CopyFinding) {
        do {
            try AnnotationStore.add(
                in: sourceDirectory,
                path: finding.route,
                selector: "",
                text: "Copy review [\(finding.category)]: \(finding.issue) Suggestion: \(finding.suggestedRewrite)",
                sourceFile: finding.filePath)
            annotatedFindingIDs.insert(finding.id)
        } catch {
            showError(String(localized: "Couldn't Save the Annotation"), CopyEditFailure.annotationFailed(error))
        }
    }

    private func fileURL(_ finding: CopyFinding) -> URL {
        sourceDirectory.appendingPathComponent(finding.filePath)
    }
}

/// The owner copy for Review Copy failures (#2292), kept apart from the model so tests can pin
/// it. The raw error is only in `detail`, behind the alert's Show Details button.
enum CopyEditFailure {
    /// The excerpt is no longer in the file, so nothing was written.
    static var excerptChanged: OwnerFacingCopy.Failure {
        OwnerFacingCopy.Failure(
            summary: OwnerPhrasing.compose(
                happened: String(localized: "The page text changed after the review, so this rewrite no longer fits."),
                safe: String(localized: "Your page is unchanged."),
                next: String(localized: "Click Copy Rewrite and paste it in yourself, or click Done and choose Website ▸ Assistant ▸ Review Copy… for a new review.")),
            detail: nil)
    }

    /// Reading or writing the page failed. The write is atomic, so the page is either fully
    /// rewritten (then this isn't reached) or untouched.
    static func applyFailed(_ error: any Error) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't apply this rewrite."),
            safe: String(localized: "Your page is unchanged."),
            next: String(localized: "Try again, or click Copy Rewrite and paste it in yourself."),
            error: error)
    }

    /// The annotation couldn't be stored. What the owner may worry about is their existing
    /// annotations, not the page: `AnnotationStore.add` either throws before writing (the limit)
    /// or writes `annotations.json` atomically, so a failure leaves the others as they were.
    static func annotationFailed(_ error: any Error) -> OwnerFacingCopy.Failure {
        if case AnnotationStore.AnnotationStoreError.limitReached(let limit) = error {
            return OwnerFacingCopy.failure(
                String(localized: "You already have \(limit) open annotations, the most Anglesite keeps."),
                safe: String(localized: "Your other annotations are kept."),
                next: String(localized: "Click Resolve on some of them in the chat, then try again."),
                error: error)
        }
        return OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't save the annotation."),
            safe: String(localized: "Your other annotations are kept."),
            next: String(localized: "Try again."),
            error: error)
    }
}
