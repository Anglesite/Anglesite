import Foundation

/// The site's setup task list (#2312): Hosting, Address and Email, each with a status read from
/// the site's real state — never a checklist the owner ticks. Pattern: GOV.UK
/// ["Complete multiple tasks"](https://design-system.service.gov.uk/patterns/complete-multiple-tasks/),
/// for setup that spans days and can be done in any order.
///
/// Copy-free, like ``PublishStatus``: `AnglesiteCore` isn't localized, so the names, hints and
/// reasons live in the app (`SetupTasksPanel`). This type decides which status and which reason
/// apply, so those rules are tested on every platform.
public enum SiteSetupTasks {
    /// The tasks, in the order the list shows them.
    public enum Task: String, CaseIterable, Sendable, Identifiable {
        /// Put the website online (the first publish).
        case hosting
        /// The site's own address (Connect or Buy a Domain).
        case address
        /// Business email at that address (Set Up Business Email).
        case email

        public var id: String { rawValue }
    }

    /// One task's status. The four statuses of the pattern; `inProgress` and `cannotStart` carry
    /// the reason the app puts into words.
    public enum Status: Equatable, Sendable {
        case done
        case inProgress(InProgressReason)
        case notStarted
        case cannotStart(BlockedReason)
    }

    /// What is still open on a started task.
    public enum InProgressReason: Equatable, Sendable {
        /// A publish is running now.
        case publishing
        /// The address is chosen, but the site isn't live there yet.
        case addressNotLiveYet
        /// Forwarding waits for the owner to open Cloudflare's link in the mailbox.
        case emailMailboxNotConfirmed
        /// Email is set up, but Anglesite couldn't add some of its records.
        case emailRecordsMissing
        /// Email works, but the provider's signature record (DKIM) isn't added yet, so mail is
        /// more likely to land in spam folders (#2311).
        case emailSignatureMissing
    }

    /// Why a task can't start yet.
    public enum BlockedReason: Equatable, Sendable {
        /// Email needs the site's own address first.
        case needsAddress
    }

    /// The site state the statuses are read from.
    public struct Facts: Equatable, Sendable {
        /// The last successful publish (`SiteSettings.lastPublished`).
        public var lastPublished: SiteSettings.LastPublished?
        /// The site has published at some time (`SiteSettings.workerDeployed`), also before
        /// `lastPublished` existed.
        public var hasPublishedBefore: Bool
        /// A publish is running now.
        public var isPublishing: Bool
        /// The address the owner chose (`anglesite.json` `domain.hostname`).
        public var hostname: String?
        /// The email provider the owner set up (`anglesite.json` `email.provider`).
        public var emailProvider: String?
        /// Forwarding is started and waits for the mailbox (`SiteSettings.pendingEmailForwarding`).
        public var emailWaitsForMailbox: Bool
        /// The DNS records Anglesite added (`anglesite.json` `dns.managedRecords`).
        public var managedRecords: [DomainConfig.DNSRecord]

        public init(
            lastPublished: SiteSettings.LastPublished? = nil,
            hasPublishedBefore: Bool = false,
            isPublishing: Bool = false,
            hostname: String? = nil,
            emailProvider: String? = nil,
            emailWaitsForMailbox: Bool = false,
            managedRecords: [DomainConfig.DNSRecord] = []
        ) {
            self.lastPublished = lastPublished
            self.hasPublishedBefore = hasPublishedBefore
            self.isPublishing = isPublishing
            self.hostname = hostname
            self.emailProvider = emailProvider
            self.emailWaitsForMailbox = emailWaitsForMailbox
            self.managedRecords = managedRecords
        }

        /// Reads the facts from the site's two stores. A store that can't be read counts as
        /// empty, so a damaged file shows "Not started", never a false "Done".
        public init(settings: SiteSettings?, config: DomainConfig?, isPublishing: Bool) {
            self.init(
                lastPublished: settings?.lastPublished,
                hasPublishedBefore: settings?.workerDeployed == true,
                isPublishing: isPublishing,
                hostname: config?.domain?.hostname,
                emailProvider: config?.email?.provider,
                emailWaitsForMailbox: settings?.pendingEmailForwarding != nil,
                managedRecords: config?.dns?.managedRecords ?? [])
        }
    }

    /// The status of `task` for `facts`.
    public static func status(of task: Task, facts: Facts) -> Status {
        switch task {
        case .hosting: return hostingStatus(facts)
        case .address: return addressStatus(facts)
        case .email: return emailStatus(facts)
        }
    }

    /// One task with its status.
    public struct Entry: Equatable, Sendable, Identifiable {
        public let task: Task
        public let status: Status
        public var id: Task { task }
    }

    /// Every task with its status, in list order.
    public static func statuses(facts: Facts) -> [Entry] {
        Task.allCases.map { Entry(task: $0, status: status(of: $0, facts: facts)) }
    }

    // MARK: - Rules

    private static func hostingStatus(_ facts: Facts) -> Status {
        if facts.lastPublished != nil || facts.hasPublishedBefore { return .done }
        if facts.isPublishing { return .inProgress(.publishing) }
        return .notStarted
    }

    /// Done only when the last publish went live at the chosen address
    /// (`SiteSettings.LastPublished.url` is the custom domain once it's confirmed): a declared
    /// hostname alone is intent, not a working address.
    private static func addressStatus(_ facts: Facts) -> Status {
        guard let hostname = normalized(facts.hostname) else { return .notStarted }
        if let liveHost = normalized(facts.lastPublished?.url.host),
           liveHost == hostname || liveHost == "www." + hostname {
            return .done
        }
        return .inProgress(.addressNotLiveYet)
    }

    private static func emailStatus(_ facts: Facts) -> Status {
        guard normalized(facts.hostname) != nil else { return .cannotStart(.needsAddress) }
        guard let rawProvider = facts.emailProvider, !rawProvider.isEmpty else {
            return facts.emailWaitsForMailbox ? .inProgress(.emailMailboxNotConfirmed) : .notStarted
        }
        // Written only after the forwarding rule is in. Cloudflare adds the mail servers itself,
        // so they aren't among the records Anglesite added.
        if rawProvider == EmailForwardingSetup.providerID { return .done }
        // Only the current provider's records count. Records from an earlier provider stay in the
        // zone after a switch (Email Setup only adds), and `email:mta-sts` is not a mail record.
        let purpose = "email:\(rawProvider)" // == DomainRecordPurpose.Email.provider(_:)
        let records = facts.managedRecords.filter { $0.purpose == purpose }
        let hasMX = records.contains { $0.type.uppercased() == "MX" }
        guard hasMX else { return .inProgress(.emailRecordsMissing) }
        // Every provider signs mail. Where Anglesite adds the signature record itself (Fastmail)
        // a missing one is a record that failed to add; for the rest it is still a step at the
        // provider until #2311 adds it.
        let hasSignature = records.contains { $0.name.lowercased().contains("_domainkey") }
        guard !hasSignature, let provider = EmailSetupPlanner.Provider(rawValue: rawProvider) else { return .done }
        return planAddsSignature(provider) ? .inProgress(.emailRecordsMissing) : .inProgress(.emailSignatureMissing)
    }

    /// Whether Anglesite's own plan for `provider` includes the signature record.
    private static func planAddsSignature(_ provider: EmailSetupPlanner.Provider) -> Bool {
        EmailSetupPlanner.dnsPlan(for: provider, domain: "example.com", dmarcReportEmail: "postmaster@example.com")
            .records.contains { $0.name.lowercased().contains("_domainkey") }
    }

    private static func normalized(_ host: String?) -> String? {
        guard var host = host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !host.isEmpty
        else { return nil }
        if host.hasSuffix(".") { host.removeLast() }
        return host.isEmpty ? nil : host
    }
}
