import AppIntents
import AnglesiteCore
import Foundation

// MARK: - Dialog formatting (pure, unit-testable)

/// Pure dialog strings for the three DNS intents. No AppIntents types, so these are fully
/// unit-testable without the AppIntents runtime — same split as ``ContentDialogs`` and
/// ``IntegrationDialogs``.
public enum DomainDialogs {
    /// One line per record, each prefixed with `DNSRecordLabeler`'s purpose label (e.g.
    /// "Mail routing") so a non-technical owner hears what a record is *for*, not just its
    /// raw type/name/content triple.
    public static func recordsSummary(_ records: [DNSRecord], domain: String) -> String {
        if records.isEmpty { return "\(domain) has no DNS records." }
        let lines = records.map { record in
            "\(DNSRecordLabeler.label(for: record)): \(record.type) \(record.name) → \(record.content)"
        }
        return "\(domain) has \(records.count) DNS record\(records.count == 1 ? "" : "s"):\n" + lines.joined(separator: "\n")
    }
    /// The question ``AddDNSRecordIntent`` asks. It shows the value, because that is where the
    /// domain or its email will point (#2755).
    public static func addConfirmation(type: String, name: String, content: String, domain: String) -> String {
        "Add a \(type) record for \(name) to \(domain)? Its value is “\(clipValue(content, type: type))”."
    }
    /// The value of a CNAME, MX or NS record is a host name, so its end is what counts.
    private static func clipValue(_ content: String, type: String) -> String {
        ["CNAME", "MX", "NS"].contains(type.uppercased())
            ? PublicChangeDialogs.clipHost(content) : PublicChangeDialogs.clip(content)
    }
    /// The question ``DeleteDNSRecordIntent`` asks. It names the record and what it is for,
    /// because the owner gave only an identifier (#2755).
    public static func deleteConfirmation(_ record: DNSRecord, domain: String) -> String {
        "Delete the \(record.type) record for \(record.name) from \(domain)? "
            + "\(DNSRecordLabeler.label(for: record)): “\(clipValue(record.content, type: record.type))”. This can't be undone."
    }
    /// ``DeleteDNSRecordIntent`` found no record with the identifier it was given.
    public static func recordNotFound(domain: String) -> String {
        "Anglesite can't find that record on \(domain), so it didn't delete anything. List the DNS records, then try again."
    }
    /// Spoken when the owner says no to ``deleteConfirmation(_:domain:)``.
    public static func deleteCanceled(domain: String) -> String {
        "Canceled. The record is still on \(domain)."
    }
    /// Success dialog for ``AddDNSRecordIntent``. Echoes type/name/domain back so the user can
    /// catch a mis-heard parameter even after confirming.
    public static func added(type: String, name: String, domain: String) -> String {
        "Added a \(type) record for \(name) on \(domain)."
    }
    /// Success dialog for ``DeleteDNSRecordIntent``.
    public static func deleted(domain: String) -> String {
        "Deleted the DNS record from \(domain)."
    }
    /// What a DNS intent was doing when it failed, for ``failed(_:action:domain:)``.
    public enum Action: Sendable {
        case list, add, delete
    }

    /// Failure dialog shared by the three DNS intents (#2292). It never quotes the Cloudflare
    /// error (an HTTP status or an API message); it says what happened, what is safe, and the
    /// next step. English-only, like the rest of these dialogs. Owner terms follow
    /// `OwnerFacingCopy.addressNotOnAccount` / `.cloudflare` in the app target (#2291), which
    /// `AnglesiteIntents` can't import: the address and the sign-in, never the zone or token.
    public static func failed(_ error: DomainOperationError, action: Action, domain: String) -> String {
        switch error {
        case .noToken:
            return "You aren't signed in to Cloudflare. Open a site in Anglesite. Choose Publish Site to sign in and publish it, then try again."
        case .zoneNotFound(let zone):
            return "Anglesite can't find \(zone) in your Cloudflare account. Check the spelling, then try again."
        case .connection:
            return "Anglesite couldn't reach Cloudflare. \(unchanged(action)) Check your internet connection, then try again."
        case .writeUnconfirmed:
            // The change was sent; only the answer is missing (#2454 review).
            let change = action == .delete ? "deleted the record from" : "added the record to"
            return "Anglesite couldn't confirm that Cloudflare \(change) \(domain). List the records to check before you try again."
        case .cloudflare(let cause):
            let happened: String
            switch action {
            case .list: happened = "Anglesite couldn't read the DNS records for \(domain)."
            case .add: happened = "Cloudflare didn't add the record to \(domain)."
            case .delete: happened = "Cloudflare didn't delete the record from \(domain)."
            }
            let next: String
            switch cause {
            case .unauthorized:
                next = "Your Cloudflare sign-in doesn't allow this. Sign out of Cloudflare in Anglesite's Settings, sign in again at the next Publish Site, then try again."
            case .http(let status) where status == 429 || status >= 500:
                next = "Try again in a few minutes."
            case .malformedResponse:
                next = "Try again in a few minutes."
            case .api, .http:
                next = "Cloudflare refused the request. Open Manage Domain in Anglesite to see why."
            }
            return "\(happened) \(unchanged(action)) \(next)"
        }
    }

    private static func unchanged(_ action: Action) -> String {
        switch action {
        case .list: "Your DNS records are unchanged."
        case .add: "Your other DNS records are unchanged."
        case .delete: "The record is still there."
        }
    }
}

// MARK: - List DNS Records

/// Read-only Siri/Shortcuts entry point for a domain's DNS records, backed by
/// `DomainOperationsService` (Cloudflare under the hood). The only DNS intent with no
/// confirmation gate — listing mutates nothing.
public struct ListDNSRecordsIntent: AppIntent {
    /// Display name in the Shortcuts action library and Siri disambiguation.
    public static let title: LocalizedStringResource = "List DNS Records"
    /// Longer explanation shown under the action in the Shortcuts editor.
    public static let description = IntentDescription("List the current DNS records for a domain.")

    /// The zone to list, as a bare domain name (e.g. `example.com`); the service resolves it
    /// to a Cloudflare zone and reports `zoneNotFound` when it doesn't exist on the account.
    @Parameter(title: "Domain", description: "The domain to look at, for example example.com.") public var domain: String
    @Dependency private var ops: any DomainOperationsService

    /// AppIntents requires a parameterless initializer; the framework populates `@Parameter`s
    /// after construction.
    public init() {}

    /// Shortcuts-editor sentence: "List DNS records for (domain)".
    public static var parameterSummary: some ParameterSummary {
        Summary("List DNS records for \(\.$domain)")
    }

    /// Lists the records and speaks a purpose-labeled summary. Resolves the service through
    /// ``DomainOperationsOverride`` first so tests can inject a fake without the `@Dependency`
    /// container.
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let svc = DomainOperationsOverride.scoped ?? ops
        let dialog = await run(svc: svc)
        return .result(dialog: IntentDialog(stringLiteral: dialog))
    }

    private func run(svc: any DomainOperationsService) async -> String {
        switch await svc.listRecords(domain: domain) {
        case .success(let records):
            return DomainDialogs.recordsSummary(records, domain: domain)
        case .failure(let error):
            return DomainDialogs.failed(error, action: .list, domain: domain)
        }
    }
}

// MARK: - Add DNS Record

/// Siri/Shortcuts entry point for creating a DNS record. Mutating, so `perform()` requires an
/// explicit user confirmation before touching the zone — the app advises but never silently
/// rewrites an owner's DNS.
public struct AddDNSRecordIntent: AppIntent {
    /// Display name in the Shortcuts action library and Siri disambiguation.
    public static let title: LocalizedStringResource = "Add DNS Record"
    /// Longer explanation shown under the action in the Shortcuts editor.
    public static let description = IntentDescription(
        "Add a DNS record (TXT, CNAME, A, AAAA, or MX) to a domain."
    )
    /// Runs only for someone who can unlock the device, because the change can take the site or
    /// its email offline (#2755). The system's default also runs an intent on a locked device.
    public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    /// The zone to add to, as a bare domain name (e.g. `example.com`).
    @Parameter(title: "Domain", description: "The domain to add the record to, for example example.com.") public var domain: String
    /// Record type, as the uppercase DNS mnemonic (TXT, CNAME, A, AAAA, or MX). A free string
    /// rather than an `AppEnum` so the service — not the Siri surface — owns which types are
    /// accepted.
    @Parameter(title: "Type", description: "TXT, CNAME, A, AAAA, or MX.") public var type: String
    /// Record name (host), e.g. `www` or `@`.
    @Parameter(title: "Name", description: "The record's name, for example www. Use @ for the domain itself.") public var name: String
    /// Record content/value — the target hostname, IP address, or TXT payload depending on `type`.
    @Parameter(title: "Content", description: "The record's value, as the service that asked for the record gave it to you.")
    public var content: String
    /// Time-to-live in seconds. Defaults to `1`, which Cloudflare interprets as "automatic" —
    /// the right answer for owners who never think about TTLs.
    @Parameter(
        title: "TTL",
        description: "How long other computers keep the record before they look again, in seconds. Use 1 for automatic.",
        default: 1
    ) public var ttl: Int
    /// MX preference value; ignored for other record types. Optional so non-mail records don't
    /// prompt for it.
    @Parameter(title: "Priority", description: "Required for MX records — lower is a more preferred mail server.")
    public var priority: Int?
    @Dependency private var ops: any DomainOperationsService

    /// AppIntents requires a parameterless initializer; the framework populates `@Parameter`s
    /// after construction.
    public init() {}

    /// Shortcuts-editor sentence: "Add a (type) record to (domain)".
    public static var parameterSummary: some ParameterSummary {
        Summary("Add a \(\.$type) record to \(\.$domain)")
    }

    /// Confirms with the user, then adds the record and reports the outcome as dialog. The
    /// confirmation is skipped when ``DomainOperationsOverride`` is bound — `requestConfirmation`
    /// needs the live Siri/Shortcuts runtime, which unit tests don't have.
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let svc = DomainOperationsOverride.scoped ?? ops
        if DomainOperationsOverride.scoped == nil {
            try await requestConfirmation(dialog: IntentDialog(stringLiteral: DomainDialogs.addConfirmation(
                type: type, name: name, content: content, domain: domain)))
        }
        let dialog = await run(svc: svc)
        return .result(dialog: IntentDialog(stringLiteral: dialog))
    }

    private func run(svc: any DomainOperationsService) async -> String {
        switch await svc.addRecord(domain: domain, type: type, name: name, content: content, ttl: ttl, priority: priority) {
        case .success:
            return DomainDialogs.added(type: type, name: name, domain: domain)
        case .failure(let error):
            return DomainDialogs.failed(error, action: .add, domain: domain)
        }
    }
}

// MARK: - Delete DNS Record

/// Siri/Shortcuts entry point for removing a DNS record. Addresses the record by opaque
/// provider ID rather than type/name matching, so a delete can never fuzzy-match the wrong
/// record — the destructive intent gets the most precise addressing.
public struct DeleteDNSRecordIntent: AppIntent {
    /// Display name in the Shortcuts action library and Siri disambiguation.
    public static let title: LocalizedStringResource = "Delete DNS Record"
    /// Longer explanation shown under the action in the Shortcuts editor.
    public static let description = IntentDescription(
        "Delete a DNS record from a domain by its record identifier."
    )
    /// Runs only for someone who can unlock the device, because the change can take the site or
    /// its email offline (#2755). The system's default also runs an intent on a locked device.
    public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    /// The zone to delete from, as a bare domain name (e.g. `example.com`).
    @Parameter(title: "Domain", description: "The domain to delete the record from, for example example.com.") public var domain: String
    /// The provider-side record identifier, as surfaced by a prior ``ListDNSRecordsIntent``
    /// run — deletion is ID-addressed, never name-matched.
    @Parameter(title: "Record ID", description: "The ID that Cloudflare gives the record.") public var recordID: String
    @Dependency private var ops: any DomainOperationsService

    /// AppIntents requires a parameterless initializer; the framework populates `@Parameter`s
    /// after construction.
    public init() {}

    /// Shortcuts-editor sentence: "Delete a DNS record from (domain)".
    public static var parameterSummary: some ParameterSummary {
        Summary("Delete a DNS record from \(\.$domain)")
    }

    /// Reads the record first, so that the question can name it: the owner gave only an
    /// identifier. Then confirms (the wording flags irreversibility), deletes, and reports the
    /// outcome as dialog. A record that can't be read or found is never deleted.
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let svc = DomainOperationsOverride.scoped ?? ops
        let records: [DNSRecord]
        switch await svc.listRecords(domain: domain) {
        case .success(let found):
            records = found
        case .failure(let error):
            return .result(dialog: IntentDialog(stringLiteral: DomainDialogs.failed(error, action: .delete, domain: domain)))
        }
        guard let record = records.first(where: { $0.id == recordID }) else {
            return .result(dialog: IntentDialog(stringLiteral: DomainDialogs.recordNotFound(domain: domain)))
        }
        guard try await ownerConfirms(
            DomainDialogs.deleteConfirmation(record, domain: domain),
            underTest: DomainOperationsOverride.scoped != nil
        ) else {
            return .result(dialog: IntentDialog(stringLiteral: DomainDialogs.deleteCanceled(domain: domain)))
        }
        let dialog = await run(svc: svc)
        return .result(dialog: IntentDialog(stringLiteral: dialog))
    }

    private func run(svc: any DomainOperationsService) async -> String {
        switch await svc.deleteRecord(domain: domain, recordID: recordID) {
        case .success:
            return DomainDialogs.deleted(domain: domain)
        case .failure(let error):
            return DomainDialogs.failed(error, action: .delete, domain: domain)
        }
    }
}

// MARK: - Test-only helpers

extension ListDNSRecordsIntent {
    /// Drives `perform`'s dialog logic directly, bypassing the AppIntents `@Dependency` gate.
    /// Only callable when `DomainOperationsOverride.scoped` is bound.
    func performForTesting() async -> String {
        guard let svc = DomainOperationsOverride.scoped else {
            fatalError("performForTesting requires a bound DomainOperationsOverride.scoped")
        }
        return await run(svc: svc)
    }
}

extension AddDNSRecordIntent {
    /// Drives the add directly, bypassing the AppIntents `requestConfirmation` gate.
    /// Only callable when `DomainOperationsOverride.scoped` is bound.
    func applyForTesting() async -> String {
        guard let svc = DomainOperationsOverride.scoped else {
            fatalError("applyForTesting requires a bound DomainOperationsOverride.scoped")
        }
        return await run(svc: svc)
    }
}

extension DeleteDNSRecordIntent {
    /// Drives the delete directly, bypassing the AppIntents `requestConfirmation` gate.
    /// Only callable when `DomainOperationsOverride.scoped` is bound.
    func applyForTesting() async -> String {
        guard let svc = DomainOperationsOverride.scoped else {
            fatalError("applyForTesting requires a bound DomainOperationsOverride.scoped")
        }
        return await run(svc: svc)
    }
}
