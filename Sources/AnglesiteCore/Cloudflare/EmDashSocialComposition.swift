import Foundation

/// Which of a site's social features run on an EmDash site (#2162). Its social endpoints are
/// composed into the EmDash Worker (`WorkerComposition.Host.emdash`), less the features that
/// depend on content in git or on bindings EmDash already holds.
public enum EmDashSocialComposition {
    /// The workers that don't run on an EmDash site. Micropub writes posts into the site's
    /// repository (an EmDash site's articles live in EmDash) and binds `MEDIA`, EmDash's media
    /// bucket. The Bluesky sign-in of contacts (#1237) opens only the private posts that Micropub
    /// keeps.
    private static let leftOffIDs: Set<String> = [
        WorkerComposition.micropubWorkerID, WorkerComposition.atprotoSignInWorkerID,
    ]

    /// The workers that run in the EmDash Worker: every active one but `leftOffIDs`.
    public static func composableWorkers(_ workers: [WorkerDescriptor]) -> [WorkerDescriptor] {
        workers.filter { !leftOffIDs.contains($0.id) }
    }

    /// The worker ids a successful publish records as deployed (`SiteSettings.lastDeployedWorkerIDs`,
    /// the baseline route removal and drift detection read): `effectiveActiveIDs`, less the ids an
    /// EmDash site's Worker doesn't serve (#2165). Every other site's Worker serves its full set.
    public static func deployedIDs(effectiveActiveIDs: Set<String>, serverRenderedDeploy: Bool) -> Set<String> {
        serverRenderedDeploy ? effectiveActiveIDs.subtracting(leftOffIDs) : effectiveActiveIDs
    }

    /// The route claims of the workers that run: `claims` less those a left-off worker
    /// declared, so the pre-deploy inventory only counts endpoints the Worker serves.
    /// App-owned claims (`app:…`) are kept.
    public static func composableClaims(
        _ claims: [WorkerRouteClaims.OwnedClaim], workers: [WorkerDescriptor]
    ) -> [WorkerRouteClaims.OwnedClaim] {
        let composed = Set(composableWorkers(workers).map(\.id))
        let leftOff = Set(workers.map(\.id)).subtracting(composed)
        return claims.filter { !leftOff.contains($0.owner) }
    }

    /// The owner-facing names of the features left off an EmDash site, for the publish log:
    /// `leftOffIDs`, and the Worker features that serve content from the static build (Inbox Capture,
    /// a running experiment, MCP). Empty when nothing is left off.
    public static func leftOff(
        workers: [WorkerDescriptor], inboxCaptureEnabled: Bool,
        experiments: [DomainConfig.Experiments.Experiment], mcpEnabled: Bool
    ) -> [String] {
        var names = workers.filter { leftOffIDs.contains($0.id) }.map(\.displayName)
        if inboxCaptureEnabled { names.append("Inbox Capture") }
        if experiments.contains(where: { $0.status == "running" }) { names.append("experiments") }
        if mcpEnabled { names.append("MCP") }
        return names
    }
}
