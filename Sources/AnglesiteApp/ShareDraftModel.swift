import Foundation
import Observation
import AnglesiteCore

/// The Share a Draft sheet's state (#2781): the drafts that exist, the one being made and the one
/// being deleted. `DraftSharing` does the work, through `Actions`.
@MainActor
@Observable
final class ShareDraftModel {
    /// What the sheet can do with the site it's open on.
    struct Actions {
        var list: @MainActor () async -> Result<[SharedDraft], DraftSharing.Failure>
        var share: @MainActor () async -> Result<SharedDraft, DraftSharing.Failure>
        /// `nil` once the draft is gone.
        var delete: @MainActor (SharedDraft.ID) async -> DraftSharing.Failure?
    }

    /// Bound to the sheet in `SiteWindow`.
    var sheetPresented = false
    /// The drafts that exist, newest first, or `nil` while they haven't been read.
    private(set) var drafts: [SharedDraft]?
    private(set) var isLoading = false
    private(set) var isSharing = false
    /// True until the upload starts. After that, nothing can stop the draft.
    private(set) var canStop = false
    /// The draft that was made while the sheet is open.
    private(set) var newDraft: SharedDraft?
    private(set) var deletingID: SharedDraft.ID?
    /// Why the last thing the owner asked for didn't happen. Cleared by the next attempt.
    private(set) var failure: DraftSharing.Failure?

    @ObservationIgnored private var actions: Actions?
    @ObservationIgnored private var gate: PublishCancellation?

    /// Why this site can't have a new draft, though it can have old ones: it published to Cloudflare
    /// before, and publishes somewhere else now.
    private(set) var newDraftRefusal: DraftSharing.Failure?

    /// Why this site has no drafts and can't have any, which the sheet shows in place of everything else.
    var unavailable: DraftSharing.Failure? {
        switch failure {
        case .emDashSite, .notOnCloudflare, .notPublished: newDraftRefusal ?? failure
        default: drafts?.isEmpty == true ? newDraftRefusal : nil
        }
    }

    var canShare: Bool { unavailable == nil && newDraftRefusal == nil && !isLoading && !isSharing && deletingID == nil }

    /// Opens the sheet and reads the drafts. While a draft is being made, it shows that one.
    ///
    /// - Parameters:
    ///   - actions: What the sheet can do with the site.
    ///   - newDraftRefusal: Why the site can't have a new draft, or `nil` when it can.
    func open(actions: Actions, newDraftRefusal: DraftSharing.Failure? = nil) {
        sheetPresented = true
        guard !isSharing else { return }
        self.actions = actions
        self.newDraftRefusal = newDraftRefusal
        drafts = nil
        newDraft = nil
        failure = nil
        Task { await reload() }
    }

    func reload() async {
        guard let actions, !isLoading, !isSharing else { return }
        isLoading = true
        failure = nil
        defer { isLoading = false }
        switch await actions.list() {
        case .success(let found): drafts = found
        case .failure(let reason): failure = reason
        }
    }

    /// Makes a draft of the site as it is now.
    func share() async {
        guard let actions, canShare else { return }
        isSharing = true
        canStop = true
        failure = nil
        newDraft = nil
        let gate = PublishCancellation(onCommit: { [weak self] in
            Task { @MainActor [weak self] in self?.gateDidCommit() }
        })
        self.gate = gate
        let run = Task { @MainActor in
            await PublishCancellation.$current.withValue(gate) { await actions.share() }
        }
        gate.onCancel { run.cancel() }
        let result = await run.value
        self.gate = nil
        isSharing = false
        canStop = false
        switch result {
        case .success(let draft):
            newDraft = draft
            // The older drafts couldn't be read before. Their links work too, so this one must not look
            // like the only one.
            if drafts == nil { await reload() }
            if let drafts, !drafts.contains(where: { $0.id == draft.id }) { self.drafts = [draft] + drafts }
        case .failure(.canceled):
            return
        case .failure(let reason):
            failure = reason
        }
        // It takes minutes, so the owner can have closed the sheet. Nothing else says how it ended.
        sheetPresented = true
    }

    /// Stops the draft that is being made, if nothing was uploaded yet.
    func stop() {
        gate?.requestCancelOnceAllowed()
    }

    private func gateDidCommit() {
        guard gate?.state == .committed else { return }
        canStop = false
    }

    func delete(_ draft: SharedDraft) async {
        guard let actions, !isSharing, deletingID == nil else { return }
        deletingID = draft.id
        failure = nil
        defer { deletingID = nil }
        if let reason = await actions.delete(draft.id) {
            failure = reason
        } else {
            drafts?.removeAll { $0.id == draft.id }
            if newDraft?.id == draft.id { newDraft = nil }
        }
    }
}

extension DraftSharing.Failure {
    /// What the owner is told. Technical text is in `detail`, for Show Details.
    var ownerFacing: OwnerFacingCopy.Failure {
        switch self {
        case .emDashSite:
            .init(summary: String(localized: "Anglesite can't share a draft of a site that uses EmDash yet. EmDash adds the articles when someone opens a page, so a copy of the site doesn't have them."), detail: nil)
        case .notOnCloudflare:
            .init(summary: String(localized: "Anglesite shares drafts through Cloudflare, and this site is published somewhere else."), detail: nil)
        case .notPublished:
            .init(summary: String(localized: "Publish this site one time first. A draft is a copy beside your live site, and this site isn't on your Cloudflare account yet."), detail: nil)
        case .notReady:
            .init(summary: String(localized: "Anglesite can't make a draft right now. Wait until your site's preview is showing and any publish, backup or site check has finished, then try again."), detail: nil)
        case .unsavedChanges:
            .init(summary: String(localized: "Anglesite couldn't save your open changes, so the draft wouldn't have them. Close this, save your changes, then try again."), detail: nil)
        case .blocked:
            .init(summary: String(localized: "A draft gets the same safety check as your live site, and the check found a problem. Nothing was shared. Fix it, then try again."), detail: nil)
        case .buildFailed(let detail):
            .init(summary: String(localized: "Anglesite couldn't build this site. Nothing was shared, and your live site is unchanged."), detail: detail)
        case .noLink:
            .init(summary: String(localized: "Cloudflare gave the draft no link, so Anglesite deleted it. Publish your site one time, which turns on links for drafts. Then try again."), detail: nil)
        case .canceled:
            .init(summary: String(localized: "Canceled."), detail: nil)
        case .signInNeeded:
            .init(summary: String(localized: "Anglesite needs your Cloudflare sign-in. Sign in to Cloudflare in Settings ▸ Advanced, then try again."), detail: nil)
        case .offline:
            .init(summary: String(localized: "Drafts need an internet connection. Your live site is unchanged."), detail: nil)
        case .failed(let detail):
            .init(summary: String(localized: "That didn't work. Your live site is unchanged. Try again in a few minutes."), detail: detail)
        }
    }
}
