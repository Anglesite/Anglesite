import Foundation

/// The shared model-tier seam for content-help capabilities (#464/#465). Every heavy generation
/// path obtains its backend HERE with a requested `FoundationModelTier` — today `.privateCloudCompute`
/// is served by the on-device session (`FoundationModelTier.servingTier`), and every caller that
/// requests it (`CopyEditAuditor`, `SocialMediaPlanner`, `PostRepurposer`, writing help) shows
/// `FoundationModelTier.degradationNotice` so the owner knows (#1965). When real PCC lands,
/// `servingTier` is the one place that changes. `nil` on a platform without
/// FoundationModels, matching `SiteGraphExplainerFactory`.
public enum ContentAssistantFactory {
    /// Returns a `FoundationModelAssistant` targeting `tier`, or `nil` on a platform
    /// without `FoundationModels`. Callers must treat `nil` as
    /// "assistant unavailable" (surface `ContentHelpDialogs.assistantUnavailable(feature:)` or
    /// degrade the feature), never as an error to retry.
    public static func make(tier: FoundationModelTier) -> (any ContentAssistant)? {
        #if canImport(FoundationModels)
        return FoundationModelAssistant(tier: tier)
        #else
        return nil
        #endif
    }
}
