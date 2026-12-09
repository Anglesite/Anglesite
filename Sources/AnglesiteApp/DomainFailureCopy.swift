import Foundation
import AnglesiteCore

/// Owner copy for the Manage Domain (DNS records) and Buy a Domain sheets (#2292). The
/// `CloudflareError` goes only in `detail`, behind Show Details; the next step comes from
/// `CloudflareFailureCopy`, so these sheets agree with the other Cloudflare sheets.
enum DomainFailureCopy {
    // MARK: DNS records

    enum DNSAction: Equatable {
        case read, add, delete
    }

    /// The DNS sheet reads zones and edits records. A fresh sign-in asks for every permission
    /// Anglesite needs, so the step names the sign-in, not the permissions (#2291).
    static var dnsTokenStep: String {
        String(localized: "Your Cloudflare sign-in doesn't allow this. Sign in again in Settings, then try again.")
    }

    static func dns(_ error: DomainOperationError, action: DNSAction, domain: String) -> OwnerFacingCopy.Failure {
        switch error {
        case .noToken:
            return OwnerFacingCopy.Failure(summary: CloudflareTokenMessage.notFoundWithHint, detail: nil)
        case .zoneNotFound(let zone):
            return OwnerFacingCopy.addressNotOnAccount(zone)
        case .connection(let detail):
            return OwnerFacingCopy.Failure(
                summary: OwnerPhrasing.compose(
                    happened: String(localized: "Anglesite couldn't reach Cloudflare."),
                    safe: String(localized: "Your DNS records are unchanged."),
                    next: CloudflareFailureCopy.nextStep(forCloudflare: nil, tokenStep: dnsTokenStep)),
                detail: detail)
        case .writeUnconfirmed(let detail):
            // The add or delete was sent; only the answer is missing (#2454 review). Try Again
            // reloads the list, so the owner sees the result before making the change again.
            let happened = action == .delete
                ? String(localized: "Anglesite couldn't confirm that Cloudflare deleted the record from \(domain).")
                : String(localized: "Anglesite couldn't confirm that Cloudflare added the record to \(domain).")
            return OwnerFacingCopy.Failure(
                summary: OwnerPhrasing.compose(
                    happened: happened,
                    next: String(localized: "Choose Try Again to reload the records, and check whether the change is there before you make it again.")),
                detail: detail)
        case .cloudflare(let cause):
            // Cloudflare answered and changed nothing: `.writeUnconfirmed` takes the uncertain
            // write failures (5xx, unreadable reply) before they get here.
            let happened: String
            let safe: String
            switch action {
            case .read:
                happened = String(localized: "Anglesite couldn't read the DNS records for \(domain).")
                safe = String(localized: "Your DNS records are unchanged.")
            case .add:
                happened = String(localized: "Cloudflare didn't add the record to \(domain).")
                safe = String(localized: "Your other DNS records are unchanged.")
            case .delete:
                happened = String(localized: "Cloudflare didn't delete the record from \(domain).")
                safe = String(localized: "The record is still there.")
            }
            return OwnerFacingCopy.Failure(
                summary: OwnerPhrasing.compose(
                    happened: happened,
                    safe: safe,
                    next: CloudflareFailureCopy.nextStep(forCloudflare: cause, tokenStep: dnsTokenStep)),
                detail: OwnerPhrasing.technicalDetail(for: cause))
        }
    }

    // MARK: Registrar

    enum RegistrarAction: Equatable {
        case search, purchase
    }

    /// Reached with an OAuth sign-in stored (a search otherwise offers sign-in instead — see
    /// `BuyDomainModel.shouldOfferSignIn(for:)`), or on a purchase (#2290).
    static var registrarTokenStep: String {
        String(localized: "Remove the Cloudflare sign-in or saved token in Settings ▸ Advanced ▸ Credentials, then search again.")
    }

    static func registrar(_ error: RegistrarOperationError, action: RegistrarAction, hostname: String? = nil) -> OwnerFacingCopy.Failure {
        let happened: String
        switch action {
        case .search:
            happened = String(localized: "Anglesite couldn't search for domains.")
        case .purchase:
            happened = hostname.map { String(localized: "Anglesite couldn't buy \($0).") }
                ?? String(localized: "Anglesite couldn't buy the domain.")
        }
        switch error {
        case .noToken:
            // Reached only if the sign-in ends between a search and a check or purchase — a new
            // search asks the owner to sign in again (#2290).
            return OwnerFacingCopy.plain(String(localized: "Your Cloudflare sign-in has ended. Search again to sign in."))
        case .connection(let detail):
            return OwnerFacingCopy.Failure(
                summary: OwnerPhrasing.compose(
                    happened: happened,
                    safe: action == .purchase ? String(localized: "Nothing was bought.") : nil,
                    next: CloudflareFailureCopy.nextStep(forCloudflare: nil, tokenStep: registrarTokenStep)),
                detail: detail)
        case .writeUnconfirmed(let detail):
            // Only the registration request itself can get here (#2454 review): a failed
            // account lookup before it is a `.connection` or `.cloudflare` failure.
            return OwnerFacingCopy.Failure(
                summary: OwnerPhrasing.compose(
                    happened: hostname.map { String(localized: "Anglesite couldn't confirm the purchase of \($0).") }
                        ?? String(localized: "Anglesite couldn't confirm the purchase."),
                    next: String(localized: "The purchase may have gone through. Check the Domains page of your Cloudflare dashboard before you try again.")),
                detail: detail)
        case .cloudflare(let cause):
            // Cloudflare answered and refused (a 429 included), or the account lookup before the
            // registration failed: nothing was bought.
            return OwnerFacingCopy.Failure(
                summary: OwnerPhrasing.compose(
                    happened: happened,
                    safe: action == .purchase ? String(localized: "Nothing was bought.") : nil,
                    next: CloudflareFailureCopy.nextStep(forCloudflare: cause, tokenStep: registrarTokenStep)),
                detail: OwnerPhrasing.technicalDetail(for: cause))
        }
    }

    /// Cloudflare answered, and the registration failed.
    static func registrationFailed(hostname: String, reason: String) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.Failure(
            summary: OwnerPhrasing.compose(
                happened: String(localized: "Cloudflare couldn't register \(hostname)."),
                next: String(localized: "Open your Cloudflare dashboard to see why, or choose a different domain.")),
            detail: reason)
    }
}
