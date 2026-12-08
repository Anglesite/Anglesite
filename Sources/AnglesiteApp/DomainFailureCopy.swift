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

    /// The DNS sheet reads zones and edits records.
    static var dnsTokenStep: String {
        String(localized: "Check your Cloudflare API token in Settings → Credentials. It needs permission to read zones and edit DNS. Then try again.")
    }

    static func dns(_ error: DomainOperationError, action: DNSAction, domain: String) -> OwnerFacingCopy.Failure {
        switch error {
        case .noToken:
            return OwnerFacingCopy.Failure(summary: CloudflareTokenMessage.notFoundWithHint, detail: nil)
        case .zoneNotFound(let zone):
            return OwnerFacingCopy.Failure(
                summary: OwnerPhrasing.compose(
                    happened: String(localized: "Cloudflare has no domain named \(zone) in your account."),
                    next: String(localized: "Check the spelling. If the domain is in a different Cloudflare account, use an API token from that account.")),
                detail: nil)
        case .cloudflare(let cause):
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

    static var registrarTokenStep: String {
        String(localized: "Check your Cloudflare API token in Settings → Credentials. It needs Registrar permission. Then try again.")
    }

    static func registrar(_ error: RegistrarOperationError, action: RegistrarAction, hostname: String? = nil) -> OwnerFacingCopy.Failure {
        switch error {
        case .noToken:
            return OwnerFacingCopy.Failure(summary: CloudflareTokenMessage.notFoundWithHint, detail: nil)
        case .cloudflare(let cause):
            switch action {
            case .search:
                return OwnerFacingCopy.Failure(
                    summary: OwnerPhrasing.compose(
                        happened: String(localized: "Anglesite couldn't search for domains."),
                        next: CloudflareFailureCopy.nextStep(forCloudflare: cause, tokenStep: registrarTokenStep)),
                    detail: OwnerPhrasing.technicalDetail(for: cause))
            case .purchase:
                return OwnerFacingCopy.Failure(
                    summary: OwnerPhrasing.compose(
                        happened: hostname.map { String(localized: "Anglesite couldn't confirm the purchase of \($0).") }
                            ?? String(localized: "Anglesite couldn't confirm the purchase."),
                        next: purchaseNextStep(cause)),
                    detail: OwnerPhrasing.technicalDetail(for: cause))
            }
        }
    }

    /// A refused or unreadable purchase reply. A server error or a lost reply can come after the
    /// registration went through, so "try again" could be wrong: send the owner to the dashboard
    /// first. A token problem or an outright refusal means nothing was bought.
    static func purchaseNextStep(_ cause: CloudflareError) -> String {
        switch cause {
        case .unauthorized:
            return registrarTokenStep
        case .api:
            return CloudflareFailureCopy.nextStep(forCloudflare: cause, tokenStep: registrarTokenStep)
        case .http(let status) where status != 429 && status < 500:
            return CloudflareFailureCopy.nextStep(forCloudflare: cause, tokenStep: registrarTokenStep)
        case .http, .malformedResponse:
            return String(localized: "The purchase may have gone through. Check the Domains page of your Cloudflare dashboard before you try again.")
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
