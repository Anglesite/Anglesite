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
        // A 429 is a refusal, so what is safe stays certain (5xx on a write is `.writeUnconfirmed`).
        let add = DomainFailureCopy.dns(.cloudflare(.http(status: 429)), action: .add, domain: "example.com")
        #expect(add.summary == "Cloudflare didn't add the record to example.com. Your other DNS records are unchanged. Try again in a few minutes.")
        let delete = DomainFailureCopy.dns(.cloudflare(.unauthorized), action: .delete, domain: "example.com")
        #expect(delete.summary.hasPrefix("Cloudflare didn't delete the record from example.com. The record is still there."))
        #expect(delete.summary.hasSuffix(DomainFailureCopy.dnsTokenStep))
        #expect(!delete.summary.contains("HTTP"))
    }

    @Test("no token has nothing behind it for Show Details; an unknown address uses the shared #2291 copy")
    func dnsNoDetail() {
        #expect(DomainFailureCopy.dns(.noToken, action: .read, domain: "example.com").detail == nil)
        let zone = DomainFailureCopy.dns(.zoneNotFound(domain: "exmaple.com"), action: .read, domain: "exmaple.com")
        #expect(zone == OwnerFacingCopy.addressNotOnAccount("exmaple.com"))
    }

    @Test("a registrar refusal or an ended sign-in sends the owner to sign in, not to token permissions (#2290)")
    func registrarSignIn() {
        let refused = DomainFailureCopy.registrar(.cloudflare(.unauthorized), action: .purchase, hostname: "example.dev")
        #expect(refused.summary.hasSuffix(DomainFailureCopy.registrarTokenStep))
        #expect(!refused.summary.contains("permission"))
        #expect(DomainFailureCopy.registrar(.noToken, action: .search).summary.contains("Search again to sign in"))
    }

    @Test("a search failure uses the shared Cloudflare next step")
    func search() {
        let failure = DomainFailureCopy.registrar(.cloudflare(.malformedResponse), action: .search)
        #expect(failure.summary == "Anglesite couldn't search for domains. Try again in a few minutes.")
        #expect(failure.detail != nil)
    }

    @Test("a purchase is uncertain only when the registration was sent and no answer came back")
    func purchaseUncertain() {
        let unconfirmed = DomainFailureCopy.registrar(.writeUnconfirmed(detail: "HTTP 502"), action: .purchase, hostname: "example.dev")
        #expect(unconfirmed.summary.hasPrefix("Anglesite couldn't confirm the purchase of example.dev."))
        #expect(unconfirmed.summary.contains("The purchase may have gone through."))
        #expect(unconfirmed.detail == "HTTP 502")

        // A 429 is a refusal, and a 5xx can only reach `.cloudflare` from the account lookup
        // before the registration: nothing was bought (#2454 review).
        for cause: CloudflareError in [.http(status: 429), .http(status: 500), .api(message: "insufficient funds")] {
            let failure = DomainFailureCopy.registrar(.cloudflare(cause), action: .purchase, hostname: "example.dev")
            #expect(failure.summary.hasPrefix("Anglesite couldn't buy example.dev. Nothing was bought."))
            #expect(!failure.summary.contains("may have gone through"))
        }
        let refused = DomainFailureCopy.registrar(.cloudflare(.api(message: "insufficient funds")), action: .purchase, hostname: "example.dev")
        #expect(!refused.summary.contains("insufficient funds"))
        #expect(refused.detail?.contains("insufficient funds") == true)
    }

    @Test("offline says so, and that nothing was bought")
    func offline() {
        let search = DomainFailureCopy.registrar(.connection(detail: "URLError -1009"), action: .search)
        #expect(search.summary == "Anglesite couldn't search for domains. Check your internet connection, then try again.")
        let purchase = DomainFailureCopy.registrar(.connection(detail: "URLError -1009"), action: .purchase, hostname: "example.dev")
        #expect(purchase.summary == "Anglesite couldn't buy example.dev. Nothing was bought. Check your internet connection, then try again.")
        let dns = DomainFailureCopy.dns(.connection(detail: "URLError -1009"), action: .delete, domain: "example.com")
        #expect(dns.summary == "Anglesite couldn't reach Cloudflare. Your DNS records are unchanged. Check your internet connection, then try again.")
        #expect(dns.detail == "URLError -1009")
    }

    @Test("an unconfirmed add or delete makes no promise, and sends the owner to the reloaded list")
    func dnsUnconfirmed() {
        let delete = DomainFailureCopy.dns(.writeUnconfirmed(detail: "HTTP 503"), action: .delete, domain: "example.com")
        #expect(delete.summary.hasPrefix("Anglesite couldn't confirm that Cloudflare deleted the record from example.com."))
        #expect(!delete.summary.contains("still there"))
        #expect(delete.summary.contains("Try Again to reload the records"))
        let add = DomainFailureCopy.dns(.writeUnconfirmed(detail: "timed out"), action: .add, domain: "example.com")
        #expect(add.summary.hasPrefix("Anglesite couldn't confirm that Cloudflare added the record to example.com."))
        #expect(!add.summary.contains("unchanged"))
    }

    @Test("a failed registration keeps Cloudflare's reason for Show Details")
    func registrationFailed() {
        let failure = DomainFailureCopy.registrationFailed(hostname: "example.dev", reason: "Cloudflare reported the registration failed.")
        #expect(failure.summary == "Cloudflare couldn't register example.dev. Open your Cloudflare dashboard to see why, or choose a different domain.")
        #expect(failure.detail == "Cloudflare reported the registration failed.")
    }

    @Test("a failed renewal change says what is still true, and an unconfirmed one makes no promise (#2778)")
    func renewal() {
        let offline = DomainFailureCopy.renewal(.connection(detail: "URLError -1009"), turningOn: true, domain: "example.com")
        #expect(offline.summary == "Automatic renewal of example.com is still off. Check your internet connection, then try again.")
        #expect(offline.detail == "URLError -1009")
        let refused = DomainFailureCopy.renewal(.cloudflare(.unauthorized), turningOn: false, domain: "example.com")
        #expect(refused.summary == "Automatic renewal of example.com is still on. \(CloudflareFailureCopy.signInAgainStep)")
        let unconfirmed = DomainFailureCopy.renewal(.writeUnconfirmed(detail: "HTTP 502"), turningOn: true, domain: "example.com")
        #expect(!unconfirmed.summary.contains("still"))
        #expect(unconfirmed.detail == "HTTP 502")
    }
}
