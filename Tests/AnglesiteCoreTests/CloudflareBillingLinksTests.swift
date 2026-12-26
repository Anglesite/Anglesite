import Testing
import Foundation
@testable import AnglesiteCore

@Suite("CloudflareBillingLinks (#2782)")
struct CloudflareBillingLinksTests {
    @Test("the billing link is the address in Cloudflare's guide to budget alerts")
    func billingURL() {
        #expect(CloudflareBillingLinks.billingURL.absoluteString == "https://dash.cloudflare.com/?to=/:account/billing")
    }
}
