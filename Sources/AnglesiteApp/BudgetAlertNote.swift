import SwiftUI
import AnglesiteCore

/// Tells the owner that Cloudflare can email them about a growing bill, with a link to the page that
/// sets this up (#2782). One view, so that the words are the same in each place where an owner turns
/// on something that Cloudflare can charge for.
///
/// It names Cloudflare's *budget alert*, not its Spend Management page. A budget alert covers usage
/// of every product on the account, Workers AI and AI Search included, and only sends an email. Spend
/// Management covers Workers and Durable Objects alone, and its page sets a limit that, when it is
/// reached, stops the Worker of every site on the account.
///
/// The text starts with a condition because the note also shows to owners on the free plan, who have
/// no usage charges, and budget alerts are for pay-as-you-go accounts only. Facts from Cloudflare's pages, read on 2026-12-26:
/// https://developers.cloudflare.com/billing/manage/spend-management/#choose-a-control and
/// https://developers.cloudflare.com/changelog/post/2026-06-15-budget-alerts-default-on/ (sent the
/// day after, monthly plan fees not counted). Read them again before you change the text.
struct BudgetAlertNote: View {
    /// Matches the text around the note: `.callout` in sheets, `.caption` in settings forms.
    var font: Font = .callout

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("If you pay Cloudflare for usage, it can email you when those charges pass an amount you choose. The email comes about a day later and doesn't stop your sites.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Link("Set a Budget Alert in Billable Usage", destination: CloudflareBillingLinks.billingURL)
        }
        .font(font)
    }
}

#Preview {
    BudgetAlertNote()
        .padding()
        .frame(width: 460)
}
