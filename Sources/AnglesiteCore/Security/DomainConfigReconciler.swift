import Foundation

/// Applies a `DomainConfigReconcilePlan` (unambiguous app-owned drift only — never contested
/// state) via the Cloudflare write API, then re-reads state and re-runs `DomainConfigAudit`. The
/// `DomainConfigAudit` counterpart to `HardenExecutor`, whose apply → re-read → re-audit shape it
/// reuses directly for `.hardenEdge` items (investigation doc §5.5: "remediation reuses the
/// Harden idiom"). Per-item failures do not abort the remaining items.
public struct DomainConfigReconciler: Sendable {
    private let reader: any CloudflareReading
    private let writer: any CloudflareWriting

    /// Creates a reconciler. Reader and writer are separate seams, matching `HardenExecutor`.
    public init(reader: any CloudflareReading, writer: any CloudflareWriting) {
        self.reader = reader
        self.writer = writer
    }

    /// One plan item that failed to apply, paired with why — mirrors `HardenExecutor.ItemFailure`.
    public struct ItemFailure: Sendable {
        public let item: DomainConfigReconcileItem
        /// The stringified underlying error: technical detail (Show Details, #2292).
        public let error: String
        /// The underlying error when it is a ``CloudflareError``, so the app can pick the owner's
        /// next step (see ``HardenExecutor/ItemFailure/cloudflareError``).
        public let cloudflareError: CloudflareError?
        /// A `.replaceManagedRecord` whose delete went through and whose add failed: the stale
        /// record is gone and the declared one isn't there yet (#2447 review). `false` for every
        /// other failure, where nothing changed on Cloudflare.
        public let oldRecordRemoved: Bool
        public init(item: DomainConfigReconcileItem, error: String, cloudflareError: CloudflareError? = nil,
                    oldRecordRemoved: Bool = false) {
            self.item = item
            self.error = error
            self.cloudflareError = cloudflareError
            self.oldRecordRemoved = oldRecordRemoved
        }
    }

    /// The outcome of one ``execute(plan:zoneID:domain:apiToken:declared:)`` run.
    public struct Result: Sendable {
        public let appliedCount: Int
        public let failedItems: [ItemFailure]
        /// Findings from re-auditing declared vs the fresh post-apply live state. Empty either
        /// means the audit is clean *or* the re-read failed — check ``auditError`` first.
        public let postAuditFindings: [DomainConfigAudit.Finding]
        public let auditError: String?
        /// ``auditError``'s underlying error when it is a ``CloudflareError``.
        public let auditCloudflareError: CloudflareError?

        public init(appliedCount: Int, failedItems: [ItemFailure],
                    postAuditFindings: [DomainConfigAudit.Finding], auditError: String? = nil,
                    auditCloudflareError: CloudflareError? = nil) {
            self.appliedCount = appliedCount
            self.failedItems = failedItems
            self.postAuditFindings = postAuditFindings
            self.auditError = auditError
            self.auditCloudflareError = auditCloudflareError
        }
    }

    /// Applies every item in `plan`, then re-reads the zone (state + DNS records) and re-audits
    /// `declared` against it so the caller shows the actual resulting drift, not an optimistic
    /// prediction. DNS items (`.createManagedRecord`/`.replaceManagedRecord`) apply directly
    /// against the writer; `.hardenEdge` items are batched into a `HardenPlan` and delegated to
    /// `HardenExecutor.execute`, so edge-setting application logic lives in exactly one place.
    public func execute(
        plan: DomainConfigReconcilePlan,
        zoneID: String,
        domain: String,
        apiToken: String,
        declared: DomainConfig
    ) async -> Result {
        var applied = 0
        var failures: [ItemFailure] = []
        var edgeItems: [HardenPlanItem] = []

        for item in plan.items {
            switch item {
            case .createManagedRecord(let record):
                do {
                    try await writer.addDNSRecord(zoneID: zoneID, record: payload(for: record), apiToken: apiToken)
                    applied += 1
                } catch {
                    failures.append(.init(item: item, error: "\(error)", cloudflareError: error as? CloudflareError))
                }
            case .replaceManagedRecord(let staleRecordID, let record):
                // Two calls, two failure records: a failed add after a good delete leaves the
                // domain without the record, which the owner copy must say (#2447 review).
                do {
                    try await writer.deleteDNSRecord(zoneID: zoneID, recordID: staleRecordID, apiToken: apiToken)
                } catch {
                    failures.append(.init(item: item, error: "\(error)", cloudflareError: error as? CloudflareError))
                    continue
                }
                do {
                    try await writer.addDNSRecord(zoneID: zoneID, record: payload(for: record), apiToken: apiToken)
                    applied += 1
                } catch {
                    failures.append(.init(item: item, error: "\(error)", cloudflareError: error as? CloudflareError,
                                          oldRecordRemoved: true))
                }
            case .hardenEdge(let hardenItem):
                edgeItems.append(hardenItem)
            }
        }

        if !edgeItems.isEmpty {
            let hardenResult = await HardenExecutor(reader: reader, writer: writer).execute(
                plan: HardenPlan(items: edgeItems), zoneID: zoneID, domain: domain, apiToken: apiToken)
            applied += hardenResult.appliedCount
            failures += hardenResult.failedItems.map {
                .init(item: .hardenEdge($0.item), error: $0.error, cloudflareError: $0.cloudflareError)
            }
        }

        let findings: [DomainConfigAudit.Finding]
        var auditErr: String?
        var auditCause: CloudflareError?
        do {
            let freshState = try await reader.zoneState(zoneID: zoneID, domain: domain, apiToken: apiToken)
            let freshRecords = try await reader.listDNSRecords(zoneID: zoneID, apiToken: apiToken)
            findings = DomainConfigAudit.evaluate(
                declared: declared, live: freshState, liveDNSRecords: freshRecords, domain: domain)
        } catch {
            findings = []
            auditErr = "\(error)"
            auditCause = error as? CloudflareError
        }

        return Result(appliedCount: applied, failedItems: failures,
                      postAuditFindings: findings, auditError: auditErr,
                      auditCloudflareError: auditCause)
    }

    private func payload(for record: DomainConfig.DNSRecord) -> DNSRecordPayload {
        DNSRecordPayload(
            type: record.type, name: record.name, content: record.content,
            priority: record.priority, comment: record.purpose.map { "anglesite:\($0)" })
    }
}
