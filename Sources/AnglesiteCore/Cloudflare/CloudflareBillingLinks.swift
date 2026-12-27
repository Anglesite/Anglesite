import Foundation

/// Cloudflare-dashboard links for the owner's bill (#2782). Uses the dashboard's `?to=` resolver
/// with its `:account` placeholder, as ``WorkerDashboardLinks`` does, so the app never needs to
/// know the account ID.
public enum CloudflareBillingLinks {
    /// The account's Billing page. Its Billable Usage tab has the budget alerts: an email when the
    /// account's usage charges pass an amount.
    ///
    /// This is the address that Cloudflare's own guide to
    /// [budget alerts](https://developers.cloudflare.com/billing/manage/budget-alerts/) links to
    /// (read on 2026-12-26). The guide gives no address for the tab itself, so the text beside the
    /// link has to name the tab.
    public static let billingURL = URL(string: "https://dash.cloudflare.com/?to=/:account/billing")!
}
