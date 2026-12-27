/// Whether a site's typed content editors should save through `MicropubClient` (CMS mode)
/// instead of file+git — true once the site's composed Worker includes `@dwk/micropub`
/// (spec §C.6). Pure and I/O-free by design: callers that also need to know whether a usable
/// session exists right now (Keychain-backed) check that separately, so this type stays a
/// trivial fact about the site's *provisioning* state, not its *auth* state.
public enum CMSModeStatus {
    /// True once `settings.activeWorkerIDs` includes Micropub's catalog id, or that of a worker that
    /// brings Micropub with it, such as the Bluesky sign-in of contacts (#1237). There is no catalog
    /// here, so this goes by `WorkerComposition.templateRequirements`.
    public static func isProvisioned(settings: SiteSettings) -> Bool {
        (settings.activeWorkerIDs ?? []).contains { id in
            id == WorkerComposition.micropubWorkerID
                || WorkerComposition.templateRequirements[id]?.contains(WorkerComposition.micropubWorkerID) == true
        }
    }
}
