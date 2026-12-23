import Foundation

/// Forwards mail for one address at the site's domain to a mailbox the owner already has, with
/// Cloudflare Email Routing. It is free, so it is what Set Up Business Email offers first
/// (docs/specs/2026-12-22-cloudflare-first-providers-decision.md).
///
/// ``run(_:sourceDirectory:)`` can run again at any time: it reads what Cloudflare has now and does
/// only what is left. That is also how setup goes on after the owner confirms the mailbox.
public struct EmailForwardingSetup: Sendable {
    /// `anglesite.json` `email.provider` for a site whose mail is forwarded.
    public static let providerID = "cloudflare-email-routing"

    /// What the owner typed, checked. `address` is the whole address at the domain.
    public struct Request: Sendable, Equatable, Codable {
        public let domain: String
        public let address: String
        public let destination: String
    }

    /// Why the owner's input can't be used.
    public enum Problem: Error, Sendable, Equatable {
        case missingDomain
        /// The part before the `@` is empty or holds a character that Anglesite doesn't accept.
        case badName
        case badDestination
        /// The mailbox is at the domain itself, so mail would go around in a circle.
        case destinationAtSameDomain
    }

    public enum Outcome: Sendable, Equatable {
        /// Mail is forwarded. `needsSPFFix` is `true` when the domain's SPF record couldn't be
        /// updated, so some forwarded mail may go to spam.
        case forwarding(needsSPFFix: Bool)
        /// Cloudflare emailed the mailbox a link. Its owner opens it, then setup runs again.
        case waitingForConfirmation
        /// Another service receives this domain's mail now. Nothing changed. A server Anglesite
        /// doesn't know adds `nil` once; the list is empty when only Cloudflare saw the servers.
        case otherMailService([String?])
        /// The address already has a rule of its own in Cloudflare. Nothing changed.
        case addressHasOtherRule
        case failed(DomainOperationError)
    }

    private let routing: any EmailRoutingProviding
    private let reader: any CloudflareReading
    private let ops: any DomainOperationsService
    private let tokenProvider: @Sendable () async -> String?

    public init(
        routing: any EmailRoutingProviding = HTTPCloudflareClient(),
        reader: any CloudflareReading = HTTPCloudflareClient(),
        ops: any DomainOperationsService = DomainOperations(),
        tokenProvider: (@Sendable () async -> String?)? = nil
    ) {
        self.routing = routing
        self.reader = reader
        self.ops = ops
        // #1990: no function defaults on async closure parameters.
        self.tokenProvider = tokenProvider ?? DomainOperations.defaultTokenProvider
    }

    // MARK: - Input

    /// Checks the owner's input. `name` may be the whole address: only the part before the `@` counts
    /// when the rest is the domain.
    public static func request(name: String, domain: String, destination: String) -> Result<Request, Problem> {
        var domain = trimmed(domain).lowercased()
        if domain.hasSuffix(".") { domain.removeLast() }
        guard isHostName(domain) else { return .failure(.missingDomain) }
        var name = trimmed(name).lowercased()
        if name.hasSuffix("@\(domain)") { name.removeLast(domain.count + 1) }
        guard isLocalPart(name) else { return .failure(.badName) }
        let destination = trimmed(destination)
        let parts = destination.split(separator: "@", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, isLocalPart(parts[0].lowercased()), isHostName(parts[1].lowercased())
        else { return .failure(.badDestination) }
        guard parts[1].lowercased() != domain else { return .failure(.destinationAtSameDomain) }
        return .success(Request(domain: domain, address: "\(name)@\(domain)", destination: destination))
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isLocalPart(_ text: String) -> Bool {
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789.!#$%&'*+-/=?^_`{|}~")
        return !text.isEmpty && text.count <= 64 && text.allSatisfy(allowed.contains)
            && !text.hasPrefix(".") && !text.hasSuffix(".") && !text.contains("..")
    }

    private static func isHostName(_ text: String) -> Bool {
        let labels = text.split(separator: ".", omittingEmptySubsequences: false)
        return labels.count >= 2 && labels.allSatisfy { label in
            !label.isEmpty && !label.hasPrefix("-") && !label.hasSuffix("-")
                && label.allSatisfy { ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }

    // MARK: - Setup

    /// Sets up forwarding, or goes on with it. The checks that can stop it come before the first
    /// change, and the mail servers change only after the mailbox is confirmed: Email Routing
    /// rejects mail to an address that has no rule yet.
    public func run(_ request: Request, sourceDirectory: URL?) async -> Outcome {
        guard let token = await tokenProvider() else { return .failed(.noToken) }
        var isWrite = false
        do {
            guard let zoneID = try await reader.resolveZoneID(domain: request.domain, apiToken: token) else {
                return .failed(.zoneNotFound(domain: request.domain))
            }
            let records = try await reader.listDNSRecords(zoneID: zoneID, apiToken: token)
            let servers = Self.mailServers(in: records, domain: request.domain)
            guard servers.otherServices.isEmpty else { return .otherMailService(servers.otherServices) }

            let rules = try await routing.emailRoutingRules(zoneID: zoneID, apiToken: token)
                .filter { $0.address?.lowercased() == request.address }
            let alreadyForwards = rules.contains { $0.isEnabled && Self.contains($0.destinations, request.destination) }
            guard rules.isEmpty || alreadyForwards else { return .addressHasOtherRule }

            var mailbox = try await routing.emailDestinations(zoneID: zoneID, apiToken: token)
                .first { Self.same($0.email, request.destination) }
            if mailbox == nil {
                isWrite = true
                mailbox = try await routing.addEmailDestination(request.destination, zoneID: zoneID, apiToken: token)
                isWrite = false
            }
            guard let mailbox, mailbox.isVerified else { return .waitingForConfirmation }

            // "On" isn't enough: Email Routing can be on while its mail servers are missing or
            // while a null MX is there, and then no mail arrives. Turning it on again adds them.
            let isOn = try await routing.emailRoutingState(zoneID: zoneID, apiToken: token).isEnabled
            if !isOn || !servers.hasEmailRouting || !servers.nullRecords.isEmpty {
                // A "this domain gets no mail" record (null MX) blocks Email Routing like any
                // other mail server, and the owner has just said that the domain gets mail.
                for record in servers.nullRecords {
                    let deleted = await ops.deleteRecord(
                        domain: request.domain, recordID: record.id, type: record.type, name: record.name,
                        content: record.content, sourceDirectory: sourceDirectory)
                    if case .failure(let error) = deleted { return .failed(error) }
                }
                isWrite = true
                try await routing.enableEmailRouting(zoneID: zoneID, apiToken: token)
                isWrite = false
            }
            if !alreadyForwards {
                isWrite = true
                try await routing.addEmailForwardingRule(
                    // Cloudflare's own spelling, which can differ in case from what the owner typed.
                    zoneID: zoneID, address: request.address, destination: mailbox.email, apiToken: token)
                isWrite = false
            }
        } catch EmailRoutingError.otherMailServers {
            return .otherMailService([])
        } catch {
            return .failed(DomainOperationError(CloudflareFailureKind.classify(error, isWrite: isWrite)))
        }

        if let sourceDirectory {
            DomainConfigStore.update(sourceDirectory: sourceDirectory) { config in
                var email = config.email ?? DomainConfig.Email()
                email.provider = Self.providerID
                config.email = email
            }
        }
        let spfIsRight = await updateSPF(domain: request.domain, sourceDirectory: sourceDirectory)
        return .forwarding(needsSPFFix: !spfIsRight)
    }

    /// Adds Cloudflare to the domain's SPF record. Cloudflare writes one itself only when the
    /// domain has none. Reads the zone again, because turning Email Routing on can add a record.
    private func updateSPF(domain: String, sourceDirectory: URL?) async -> Bool {
        guard case .success(let records) = await ops.listRecords(domain: domain) else { return false }
        let change = EmailSetupPlanner.emailRoutingSPF(in: records, domain: domain)
        if let record = change.add {
            let added = await ops.addRecord(
                domain: domain, type: record.type, name: record.name, content: record.content, ttl: 1,
                priority: nil, purpose: DomainRecordPurpose.Email.forwarding, sourceDirectory: sourceDirectory)
            guard case .success = added else { return false }
        }
        // Add first, then remove, as `EmailSetupExecutor` does (#2422).
        var removedAll = true
        for stale in change.stale {
            let removed = await ops.deleteRecord(
                domain: domain, recordID: stale.id, type: stale.type, name: stale.name, content: stale.content,
                sourceDirectory: sourceDirectory)
            if case .failure = removed { removedAll = false }
        }
        return removedAll
    }

    /// The domain's own mail servers that aren't Email Routing's: the services they belong to,
    /// each once, and the null MX records ([RFC 7505](https://www.rfc-editor.org/rfc/rfc7505)).
    /// `hasEmailRouting` says whether Email Routing's own servers are there.
    static func mailServers(in records: [DNSRecord], domain: String)
        -> (otherServices: [String?], nullRecords: [DNSRecord], hasEmailRouting: Bool)
    {
        var services: [String?] = []
        var nullRecords: [DNSRecord] = []
        var hasEmailRouting = false
        for record in records where record.type.uppercased() == "MX" && same(hostName(record.name), domain) {
            let host = record.content.trimmingCharacters(in: .whitespaces)
            if host.isEmpty || host == "." {
                nullRecords.append(record)
            } else if EmailSetupPlanner.isEmailRouting(host) {
                hasEmailRouting = true
            } else {
                let service = EmailSetupPlanner.mailServiceName(forMailServer: host)
                if !services.contains(service) { services.append(service) }
            }
        }
        return (services, nullRecords, hasEmailRouting)
    }

    private static func hostName(_ name: String) -> String { name.hasSuffix(".") ? String(name.dropLast()) : name }

    private static func same(_ a: String, _ b: String) -> Bool { a.caseInsensitiveCompare(b) == .orderedSame }

    private static func contains(_ list: [String], _ email: String) -> Bool { list.contains { same($0, email) } }
}
