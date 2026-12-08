import Testing
import Foundation
import AnglesiteCore
@testable import AnglesiteAppCore

@Suite("Domain failure copy (#2292)")
struct DomainFailureCopyTests {
    @Test("a DNS read failure names the domain, says nothing changed, and keeps Cloudflare's text for Show Details")
    func dnsRead() {
        let failure = DomainFailureCopy.dns(.cloudflare(.api(message: "zone locked")), action: .read, domain: "example.com")
        #expect(failure.summary.hasPrefix("Anglesite couldn't read the DNS records for example.com. Your DNS records are unchanged."))
        #expect(!failure.summary.contains("zone locked"))
        #expect(failure.detail?.contains("zone locked") == true)
    }

    @Test("add and delete say what is still true")
    func dnsWrites() {
        let add = DomainFailureCopy.dns(.cloudflare(.http(status: 503)), action: .add, domain: "example.com")
        #expect(add.summary == "Cloudflare didn't add the record to example.com. Your other DNS records are unchanged. Try again in a few minutes.")
        let delete = DomainFailureCopy.dns(.cloudflare(.unauthorized), action: .delete, domain: "example.com")
        #expect(delete.summary.hasPrefix("Cloudflare didn't delete the record from example.com. The record is still there."))
        #expect(delete.summary.hasSuffix(DomainFailureCopy.dnsTokenStep))
        #expect(!delete.summary.contains("HTTP"))
    }

    @Test("no token and an unknown zone have nothing behind them for Show Details")
    func dnsNoDetail() {
        #expect(DomainFailureCopy.dns(.noToken, action: .read, domain: "example.com").detail == nil)
        let zone = DomainFailureCopy.dns(.zoneNotFound(domain: "exmaple.com"), action: .read, domain: "exmaple.com")
        #expect(zone.summary.hasPrefix("Cloudflare has no domain named exmaple.com in your account."))
        #expect(zone.detail == nil)
    }

    @Test("a search failure uses the shared Cloudflare next step")
    func search() {
        let failure = DomainFailureCopy.registrar(.cloudflare(.malformedResponse), action: .search)
        #expect(failure.summary == "Anglesite couldn't search for domains. Try again in a few minutes.")
        #expect(failure.detail != nil)
    }

    @Test("a purchase whose reply was lost points at the dashboard, not at a retry")
    func purchaseUncertain() {
        for cause: CloudflareError in [.http(status: 500), .http(status: 429), .malformedResponse] {
            let failure = DomainFailureCopy.registrar(.cloudflare(cause), action: .purchase, hostname: "example.dev")
            #expect(failure.summary.hasPrefix("Anglesite couldn't confirm the purchase of example.dev."))
            #expect(failure.summary.contains("The purchase may have gone through."))
        }
        let refused = DomainFailureCopy.registrar(.cloudflare(.api(message: "insufficient funds")), action: .purchase, hostname: "example.dev")
        #expect(!refused.summary.contains("may have gone through"))
        #expect(!refused.summary.contains("insufficient funds"))
        #expect(refused.detail?.contains("insufficient funds") == true)
    }

    @Test("a failed registration keeps Cloudflare's reason for Show Details")
    func registrationFailed() {
        let failure = DomainFailureCopy.registrationFailed(hostname: "example.dev", reason: "Cloudflare reported the registration failed.")
        #expect(failure.summary == "Cloudflare couldn't register example.dev. Open your Cloudflare dashboard to see why, or choose a different domain.")
        #expect(failure.detail == "Cloudflare reported the registration failed.")
    }
}
