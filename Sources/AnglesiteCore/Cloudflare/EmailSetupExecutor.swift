import Foundation

/// Applies an `EmailSetupPlanner.DNSPlan` — the first `Source/anglesite.json` `email` producer
/// (#1170; the planner itself has no GUI front door yet, tracked separately by #769). Adds every
/// record in the plan through `DomainOperationsService`, tagging each with a
/// `"email:<provider>"` purpose (so the live Cloudflare record gets the matching `comment`, and
/// `dns.managedRecords` gets the entry), removes the records the plan replaces (the old SPF
/// record, #2422, and the old mail servers the owner agreed to stop, #2423), then declares the
/// provider choice itself.
public struct EmailSetupExecutor: Sendable {
    private let ops: any DomainOperationsService

    /// `ops` is the same seam `DomainModel`/`DomainIntents` use — production callers should pass
    /// the live `DomainOperations()`.
    public init(ops: any DomainOperationsService) {
        self.ops = ops
    }

    /// One record from the plan that failed to add, paired with why.
    public struct RecordFailure: Sendable {
        public let record: EmailSetupPlanner.RecordTemplate
        public let error: DomainOperationError
        public init(record: EmailSetupPlanner.RecordTemplate, error: DomainOperationError) {
            self.record = record
            self.error = error
        }
    }

    /// One record the plan replaced that could not be removed, paired with why. The zone still
    /// holds it beside its replacement; the next run removes it.
    public struct RemovalFailure: Sendable {
        public let record: DNSRecord
        public let error: DomainOperationError
        public init(record: DNSRecord, error: DomainOperationError) {
            self.record = record
            self.error = error
        }
    }

    /// The outcome of one ``apply(plan:domain:dmarcReportEmail:sourceDirectory:)`` run. Always
    /// returned, never thrown — a per-record Cloudflare failure doesn't abort the rest, mirroring
    /// `HardenExecutor.Result`.
    public struct Result: Sendable {
        public let addedCount: Int
        public let failures: [RecordFailure]
        /// The replaced records still in the zone because their removal failed.
        public let removalFailures: [RemovalFailure]
        public init(addedCount: Int, failures: [RecordFailure], removalFailures: [RemovalFailure] = []) {
            self.addedCount = addedCount
            self.failures = failures
            self.removalFailures = removalFailures
        }
    }

    /// Adds every record in `plan.records`, each tagged `"email:<provider.rawValue>"`, then
    /// declares `email.provider`/`email.dmarcReportEmail` in `Source/anglesite.json` when
    /// `sourceDirectory` is non-nil — written unconditionally (even if every record add failed):
    /// the provider/report-address choice is the owner's declared intent, independent of whether
    /// this particular apply run's DNS writes all landed (mirrors `domain.attach` being intent,
    /// not confirmation — investigation doc §5.2).
    ///
    /// After the adds, removes each of `plan.staleRecords` (the old SPF record a merged one
    /// replaces, #2422, and old mail servers, #2423). Add first, then remove: a failure leaves
    /// the old record working instead of leaving the domain with none. A stale SPF record stays
    /// when the add of the plan's own SPF record failed, and a stale mail server stays when the
    /// add of any of the plan's mail servers failed, because then nothing replaced them.
    ///
    /// Folding each added record into `dns.managedRecords` is `ops.addRecord`'s own documented
    /// responsibility (see `DomainOperationsService.addRecord`'s doc comment), not this type's —
    /// this executor only declares the `email` section itself.
    public func apply(
        plan: EmailSetupPlanner.DNSPlan, domain: String, dmarcReportEmail: String, sourceDirectory: URL?
    ) async -> Result {
        var added = 0
        var failures: [RecordFailure] = []
        let purpose = DomainRecordPurpose.Email.provider(plan.provider)

        for record in plan.records {
            let result = await ops.addRecord(
                domain: domain, type: record.type, name: record.name, content: record.content,
                ttl: 1, priority: record.priority, purpose: purpose, sourceDirectory: sourceDirectory)
            switch result {
            case .success:
                added += 1
            case .failure(let error):
                failures.append(.init(record: record, error: error))
            }
        }

        var removalFailures: [RemovalFailure] = []
        // The plan's SPF record is what replaces a stale one. Only its own failed add keeps the
        // old record; a failed add of another record at the same name (a verification value) doesn't.
        let spfAdded = !failures.contains(where: { EmailSetupPlanner.isApexSPF($0.record) })
        // Mail must always have somewhere to go: old mail servers stay unless every new one is in.
        let mailServersAdded = !failures.contains(where: { $0.record.type.uppercased() == "MX" })
        for stale in plan.staleRecords {
            let replaced = stale.type.uppercased() == "MX" ? mailServersAdded : spfAdded
            guard replaced else { continue }
            let result = await ops.deleteRecord(
                domain: domain, recordID: stale.id, type: stale.type, name: stale.name, content: stale.content,
                sourceDirectory: sourceDirectory)
            if case .failure(let error) = result {
                removalFailures.append(.init(record: stale, error: error))
            }
        }

        if let sourceDirectory {
            DomainConfigStore.update(sourceDirectory: sourceDirectory) { config in
                // Keeps `inboxForwardAddress`: where the site's contact messages go is a separate choice.
                var email = config.email ?? DomainConfig.Email()
                email.provider = plan.provider.rawValue
                email.dmarcReportEmail = dmarcReportEmail
                config.email = email
            }
        }

        return Result(addedCount: added, failures: failures, removalFailures: removalFailures)
    }
}
