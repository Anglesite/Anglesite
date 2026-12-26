import Foundation
import Observation
import AnglesiteCore

/// The first choice in Set Up Business Email: forward an address at the domain to a mailbox the
/// owner already has, free, with Cloudflare Email Routing. `EmailForwardingSetup` does the work.
@Observable @MainActor
final class EmailForwardingModel {
    enum Phase: Equatable {
        case form
        case working
        /// Cloudflare emailed the mailbox a link that its owner has to open.
        case waitingForConfirmation(EmailForwardingSetup.Request)
        case done(EmailForwardingSetup.Request, needsSPFFix: Bool)
    }

    private(set) var phase: Phase = .form
    /// The part before the `@`.
    var name = "hello"
    var domain: String
    var destination = ""
    /// Why the last try stopped, shown over the form or the confirmation step.
    private(set) var failure: OwnerFacingCopy.Failure?

    private let sourceDirectory: URL
    /// Holds setup that waits for the mailbox; `nil` keeps nothing.
    private let settings: SiteConfigStore?
    private let setup: EmailForwardingSetup

    init(
        sourceDirectory: URL, configDirectory: URL? = nil, domain: String,
        setup: EmailForwardingSetup = EmailForwardingSetup()
    ) {
        self.sourceDirectory = sourceDirectory
        self.settings = configDirectory.map { SiteConfigStore(configDirectory: $0) }
        self.domain = domain
        self.setup = setup
    }

    var isRunning: Bool { phase == .working }

    var canStart: Bool {
        !isRunning && ![name, domain, destination].contains {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// Goes back to the confirmation step when an earlier setup still waits for the mailbox.
    func restore() async {
        guard phase == .form, destination.isEmpty,
              let pending = try? await settings?.load().pendingEmailForwarding,
              phase == .form, destination.isEmpty
        else { return }
        name = String(pending.address.prefix { $0 != "@" })
        domain = pending.domain
        destination = pending.destination
        phase = .waitingForConfirmation(pending)
    }

    /// Starts from the form, or goes on once the owner has opened Cloudflare's link.
    func start() {
        guard !isRunning else { return }
        let previous = phase
        let request: EmailForwardingSetup.Request
        switch previous {
        case .working:
            return
        case .waitingForConfirmation(let pending), .done(let pending, _):
            request = pending
        case .form:
            switch EmailForwardingSetup.request(name: name, domain: domain, destination: destination) {
            case .success(let checked):
                request = checked
            case .failure(let problem):
                failure = OwnerFacingCopy.plain(EmailForwardingCopy.message(for: problem))
                return
            }
        }
        failure = nil
        phase = .working
        let sourceDirectory = self.sourceDirectory
        // Not cancelled when the sheet closes: stopping between two writes could leave the domain
        // with two SPF records, or with Email Routing on and no rule.
        Task { @MainActor [weak self, setup, settings] in
            let outcome = await setup.run(request, sourceDirectory: sourceDirectory)
            switch outcome {
            case .waitingForConfirmation:
                _ = try? await settings?.update { @Sendable in $0.pendingEmailForwarding = request }
            case .forwarding:
                _ = try? await settings?.update { @Sendable in $0.pendingEmailForwarding = nil }
            case .otherMailService, .addressHasOtherRule, .failed:
                break
            }
            self?.finish(outcome, request: request, previous: previous)
        }
    }

    /// Back to the form, to correct the mailbox while it isn't confirmed yet.
    func changeAddress() {
        guard case .waitingForConfirmation = phase else { return }
        failure = nil
        phase = .form
    }

    private func finish(_ outcome: EmailForwardingSetup.Outcome, request: EmailForwardingSetup.Request, previous: Phase) {
        switch outcome {
        case .forwarding(let needsSPFFix):
            phase = .done(request, needsSPFFix: needsSPFFix)
        case .waitingForConfirmation:
            if case .waitingForConfirmation = previous {
                failure = OwnerFacingCopy.plain(EmailForwardingCopy.notConfirmedYet(request.destination))
            }
            phase = .waitingForConfirmation(request)
        case .otherMailService(let services):
            failure = OwnerFacingCopy.plain(EmailForwardingCopy.otherMailService(services, domain: request.domain))
            phase = .form
        case .addressHasOtherRule:
            failure = OwnerFacingCopy.plain(EmailForwardingCopy.addressHasOtherRule(request.address))
            phase = .form
        case .failed(let error):
            failure = EmailForwardingCopy.failure(error, address: request.address)
            phase = previous
        }
    }
}

/// Owner copy for `EmailForwardingModel`. AnglesiteCore carries none.
enum EmailForwardingCopy {
    static func message(for problem: EmailForwardingSetup.Problem) -> String {
        switch problem {
        case .missingDomain:
            return String(localized: "Type your site's own address after the @, for example example.com.")
        case .badName:
            return String(localized: "Use only letters, numbers, dots and dashes before the @, for example hello.")
        case .badDestination:
            return String(localized: "Type the whole address of the mailbox that gets the mail, for example you@icloud.com.")
        case .destinationAtSameDomain:
            return String(localized: "Choose a mailbox at another address. Mail can't be forwarded to the same domain.")
        }
    }

    static func notConfirmedYet(_ destination: String) -> String {
        String(localized: "\(destination) isn't confirmed yet. Open the link in Cloudflare's email, then choose Check Again.")
    }

    static func otherMailService(_ services: [String?], domain: String) -> String {
        let names = (services.isEmpty ? [nil] : services)
            .map { $0 ?? String(localized: "another mail service") }
            .formatted(.list(type: .and))
        return String(localized: "Mail to \(domain) goes to \(names) now, so Anglesite changed nothing. To forward it instead, first remove that service's mail servers (MX records) in Manage Domain.")
    }

    static func addressHasOtherRule(_ address: String) -> String {
        String(localized: "\(address) already has its own rule in your Cloudflare account. Choose another address, or change that rule in Cloudflare.")
    }

    static func failure(_ error: DomainOperationError, address: String) -> OwnerFacingCopy.Failure {
        let happened = String(localized: "Anglesite couldn't finish forwarding for \(address).")
        switch error {
        case .noToken:
            return OwnerFacingCopy.plain(CloudflareTokenMessage.notFoundWithHint)
        case .zoneNotFound(let zone):
            return OwnerFacingCopy.addressNotOnAccount(zone)
        case .connection(let detail):
            return OwnerFacingCopy.Failure(
                summary: OwnerPhrasing.compose(
                    happened: happened,
                    next: CloudflareFailureCopy.nextStep(forCloudflare: nil, tokenStep: CloudflareFailureCopy.signInAgainStep)),
                detail: detail)
        case .writeUnconfirmed(let detail):
            // Safe to run again: setup reads what Cloudflare has and does only what is left.
            return OwnerFacingCopy.Failure(
                summary: OwnerPhrasing.compose(
                    happened: happened, next: String(localized: "Try again in a few minutes.")),
                detail: detail)
        case .cloudflare(let cause):
            return OwnerFacingCopy.Failure(
                summary: OwnerPhrasing.compose(
                    happened: happened,
                    next: CloudflareFailureCopy.nextStep(forCloudflare: cause, tokenStep: CloudflareFailureCopy.signInAgainStep)),
                detail: OwnerPhrasing.technicalDetail(for: cause))
        }
    }
}
