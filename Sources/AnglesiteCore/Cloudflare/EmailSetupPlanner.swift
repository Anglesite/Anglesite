import Foundation

/// Deterministic business-email provider recommendation and DNS pre-fill — the Bucket 6
/// simplification of the retired `email` Claude skill (#466, spec §5/§8).
///
/// The old skill was already "a flowchart over business type/values, not generative work"
/// (roadmap §5); this type is that flowchart as code. Inputs: does the owner live in the
/// Apple ecosystem, and is this a personal domain or a registered business. Output: a
/// provider recommendation plus the exact DNS records to pre-fill (ported from the skill
/// and its `docs/email-setup.md` reference tables). Provider-issued values (DKIM, domain
/// verification) are ``EmailProviderValue``s the owner pastes once; Anglesite adds their records
/// (#2311).
public enum EmailSetupPlanner {
    // MARK: - Decision-tree inputs

    /// First fork: "Do you use Apple devices (iPhone, Mac) for your business?"
    public enum Ecosystem: Sendable, Equatable {
        /// The owner lives on Apple devices — routes to the Apple-first providers
        /// (iCloud+ / Apple Business) via ``AppleTier``.
        case apple
        /// Mixed or non-Apple devices — routes to the cross-platform recommendation.
        case mixedOrOther
    }

    /// Second fork on the Apple path: "Is this for you personally, or for a registered business?"
    public enum AppleTier: Sendable, Equatable {
        /// A personal domain — iCloud+ custom domain covers it without a business account.
        case personal
        /// A registered business based in the United States — Apple Business email is offered
        /// only there ([Apple Business: set up email](https://support.apple.com/guide/business/set-up-email-axm2bf06ed5a/web),
        /// checked 2026-12-08, #2381).
        case registeredBusiness
        /// A registered business based outside the United States: Apple Business has no email
        /// there, so the Apple path falls back to iCloud+ Custom Email Domain.
        case registeredBusinessOutsideUS
    }

    // MARK: - Providers

    /// The closed set of email providers the planner knows DNS records for — the providers
    /// from the retired skill's reference doc, no more. Raw values are stable kebab-case
    /// identifiers, safe to persist or put in URLs.
    public enum Provider: String, Sendable, CaseIterable, Equatable, Hashable {
        /// iCloud+ Custom Email Domain — the Apple personal-tier pick.
        case icloudPlus = "icloud-plus"
        /// Apple Business (which replaced Apple Business Essentials, Manager and Connect in
        /// April 2026) — the pick for a US-based registered business. Apple doesn't publish its
        /// email DNS values, so the owner pastes them from the Apple Business setup screen (#2381).
        case appleBusiness = "apple-business"
        /// Fastmail — the primary cross-platform recommendation.
        case fastmail
        /// Google Workspace — cross-platform alternative.
        case googleWorkspace = "google-workspace"
        /// Proton Mail — cross-platform alternative; the privacy-focused option.
        case protonMail = "proton-mail"
        /// Zoho Mail — cross-platform alternative; the budget option (free tier up to 5 users).
        case zohoMail = "zoho-mail"

        /// Owner-facing product name, spelled the way the provider brands it.
        public var displayName: String {
            switch self {
            case .icloudPlus: return "iCloud+ Custom Email Domain"
            case .appleBusiness: return "Apple Business"
            case .fastmail: return "Fastmail"
            case .googleWorkspace: return "Google Workspace"
            case .protonMail: return "Proton Mail"
            case .zohoMail: return "Zoho Mail"
            }
        }

        /// Owner-facing cost summary (from the retired skill's reference doc).
        public var costSummary: String {
            switch self {
            case .icloudPlus: return "Included with iCloud+ (from $0.99/month for 50 GB)"
            case .appleBusiness: return "See Apple Business for pricing (businesses based in the United States only)"
            case .fastmail: return "$5/user/month (Standard) or $3/user/month (Basic)"
            case .googleWorkspace: return "$7/user/month (Business Starter)"
            case .protonMail: return "Free (1 user, 1 GB) or $4/user/month (Mail Plus)"
            case .zohoMail: return "Free (up to 5 users, 5 GB each) or $1/user/month (Mail Lite)"
            }
        }

        /// The provider's own setup flow that the owner completes before/alongside DNS pre-fill.
        public var setupURL: URL {
            switch self {
            case .icloudPlus: return URL(string: "https://www.icloud.com/icloudplus/customdomain")!
            case .appleBusiness: return URL(string: "https://business.apple.com")!
            case .fastmail: return URL(string: "https://www.fastmail.com/help/receive/domains-setup-guide.html")!
            case .googleWorkspace: return URL(string: "https://admin.google.com/ac/domains")!
            case .protonMail: return URL(string: "https://proton.me/support/custom-domain")!
            case .zohoMail: return URL(string: "https://www.zoho.com/mail/help/adminconsole/configure-email-delivery.html")!
            }
        }

        /// The `include:` mechanism this provider contributes to the domain's SPF record.
        public var spfInclude: String {
            switch self {
            case .icloudPlus, .appleBusiness: return "include:icloud.com"
            case .fastmail: return "include:spf.messagingengine.com"
            case .googleWorkspace: return "include:_spf.google.com"
            case .protonMail: return "include:_spf.protonmail.ch"
            case .zohoMail: return "include:zoho.com"
            }
        }
    }

    // MARK: - Recommendation

    /// What ``recommend(ecosystem:appleTier:)`` hands the UI: one primary pick with a
    /// plain-English reason, plus alternatives only where the decision tree genuinely has
    /// peers to offer (the app advises, it doesn't dump a comparison matrix on the owner).
    public struct Recommendation: Sendable, Equatable {
        /// The primary pick the UI should lead with.
        public let provider: Provider
        /// Cross-platform alternatives shown alongside the primary pick (non-Apple path only).
        public let alternatives: [Provider]
        /// One-sentence owner-facing rationale.
        public let reason: String
    }

    /// The decision tree. Apple ecosystem → tier routing (iCloud+ vs Apple Business);
    /// otherwise Fastmail as the simplest cross-platform pick, with the reference doc's
    /// other providers as alternatives. An owner who already has a provider skips this
    /// and goes straight to `dnsPlan(for:domain:dmarcReportEmail:)` for their provider.
    public static func recommend(ecosystem: Ecosystem, appleTier: AppleTier = .personal) -> Recommendation {
        switch ecosystem {
        case .apple:
            switch appleTier {
            case .personal:
                return Recommendation(
                    provider: .icloudPlus,
                    alternatives: [],
                    reason: "iCloud+ includes custom domain email — set it up in your iCloud settings and the DNS records are added here.")
            case .registeredBusiness:
                return Recommendation(
                    provider: .appleBusiness,
                    alternatives: [.icloudPlus],
                    reason: "Apple Business gives your business email, calendar, and a company directory, with accounts your business manages.")
            case .registeredBusinessOutsideUS:
                // Apple Business email is US-only. iCloud+ is only an alternative: the iCloud
                // terms say the service "is designed and intended for personal use on an
                // individual basis" (https://www.apple.com/legal/internet-services/icloud/us-en/terms.html,
                // section IV.A, checked 2026-12-08). Custom Email Domain shares a domain with up to
                // five other people (https://support.apple.com/en-us/102540), but the terms don't
                // say whether a business may use it.
                return Recommendation(
                    provider: .fastmail,
                    alternatives: [.icloudPlus, .googleWorkspace, .zohoMail, .protonMail],
                    reason: "Apple Business email is only for businesses based in the United States. Fastmail works the same on every Apple device and is made for business email.")
            }
        case .mixedOrOther:
            return Recommendation(
                provider: .fastmail,
                alternatives: [.googleWorkspace, .protonMail, .zohoMail],
                reason: "Fastmail is the simplest reliable option that works the same on every device.")
        }
    }

    // MARK: - DNS plan

    /// A DNS record to pre-fill, shaped to match the app's DNS add-record flow
    /// (`DomainOperationsService.addRecord`). Email records are never proxied.
    public struct RecordTemplate: Sendable, Equatable {
        /// DNS record type (`MX`, `TXT`, `CNAME`) — a plain string to match the add-record
        /// flow's wire shape rather than introducing a parallel enum.
        public let type: String
        /// Record name relative to the zone (`@` for the apex, `_dmarc`, `fm1._domainkey`, …).
        public let name: String
        /// The record's value, fully known ahead of time — anything per-account lands in
        /// ``EmailProviderValue`` instead.
        public let content: String
        /// Mail server priority — only meaningful for MX records.
        public let priority: Int?
        /// Always `false` for email records (MX/SPF/DKIM/DMARC must bypass the proxy).
        public var proxied: Bool { false }

        /// Memberwise initializer; `priority` defaults `nil` since only MX records carry one.
        public init(type: String, name: String, content: String, priority: Int? = nil) {
            self.type = type
            self.name = name
            self.content = content
            self.priority = priority
        }
    }

    /// Everything the email-setup flow needs to execute for one provider: the records the app
    /// can add on its own, and the provider-issued values the owner pastes so the app can add
    /// those records too.
    public struct DNSPlan: Sendable, Equatable {
        /// The provider this plan was generated for.
        public let provider: Provider
        /// Records with fully known values, ready to pre-fill.
        public let records: [RecordTemplate]
        /// Provider-issued values the owner pastes; each becomes one more record.
        public let providerValues: [EmailProviderValue]
        /// Records the zone holds now that this plan replaces: the old SPF record, once its
        /// mechanisms are merged into the plan's own (#2422). `EmailSetupExecutor` removes each
        /// one after the adds, so the name keeps a single SPF record.
        /// ``EmailSetupPlanner/removingExisting(_:from:domain:)`` fills this in.
        public let staleRecords: [DNSRecord]
        /// The zone's mail servers that belong to another service (#2423). While they stay,
        /// senders can deliver to them instead of to this provider
        /// ([RFC 5321 §5.1](https://www.rfc-editor.org/rfc/rfc5321#section-5.1)). Removing them
        /// stops mail going to that service, so the owner decides:
        /// ``replacingOldMailServers()`` moves them into ``staleRecords``.
        /// ``EmailSetupPlanner/removingExisting(_:from:domain:)`` fills this in.
        public let replacedMailServers: [DNSRecord]
        /// Whether Cloudflare Email Routing receives mail for the domain now. Its mail servers
        /// are locked while it is on, so Anglesite can't remove them
        /// ([Cloudflare docs](https://developers.cloudflare.com/email-service/configuration/domains/#locked-dns-records));
        /// the owner turns Email Routing off instead. They are not in ``replacedMailServers``.
        public let usesEmailRouting: Bool

        public init(
            provider: Provider, records: [RecordTemplate], providerValues: [EmailProviderValue],
            staleRecords: [DNSRecord] = [], replacedMailServers: [DNSRecord] = [],
            usesEmailRouting: Bool = false
        ) {
            self.provider = provider
            self.records = records
            self.providerValues = providerValues
            self.staleRecords = staleRecords
            self.replacedMailServers = replacedMailServers
            self.usesEmailRouting = usesEmailRouting
        }

        /// This plan with `extra` records appended (the records built from pasted values).
        public func adding(_ extra: [RecordTemplate]) -> DNSPlan {
            DNSPlan(
                provider: provider, records: records + extra, providerValues: providerValues,
                staleRecords: staleRecords, replacedMailServers: replacedMailServers,
                usesEmailRouting: usesEmailRouting)
        }

        /// This plan after the owner agrees to stop mail going to the old service: each of
        /// ``replacedMailServers`` joins ``staleRecords``, so `EmailSetupExecutor` removes it
        /// once this provider's mail servers are in.
        public func replacingOldMailServers() -> DNSPlan {
            DNSPlan(
                provider: provider, records: records, providerValues: providerValues,
                staleRecords: staleRecords + replacedMailServers.filter { !staleRecords.contains($0) },
                usesEmailRouting: usesEmailRouting)
        }

        /// The names of the services that receive mail now through ``replacedMailServers``, each
        /// once, in zone order. A mail server Anglesite doesn't know adds `nil` once.
        public var replacedMailServices: [String?] {
            var names: [String?] = []
            for record in replacedMailServers {
                let name = EmailSetupPlanner.mailServiceName(forMailServer: record.content)
                if !names.contains(name) { names.append(name) }
            }
            return names
        }
    }

    /// The exact records to pre-fill for a provider, from the retired skill's reference
    /// tables. `dmarcReportEmail` receives aggregate DMARC reports (providers that
    /// prescribe DMARC in the reference doc only).
    public static func dnsPlan(for provider: Provider, domain: String, dmarcReportEmail: String) -> DNSPlan {
        let dmarcNone = RecordTemplate(
            type: "TXT", name: "_dmarc", content: "v=DMARC1; p=none; rua=mailto:\(dmarcReportEmail)")
        switch provider {
        case .icloudPlus:
            return DNSPlan(
                provider: provider,
                records: [
                    RecordTemplate(type: "MX", name: "@", content: "mx01.mail.icloud.com", priority: 10),
                    RecordTemplate(type: "MX", name: "@", content: "mx02.mail.icloud.com", priority: 10),
                    RecordTemplate(type: "TXT", name: "@", content: "v=spf1 include:icloud.com ~all"),
                    // Apple's documented signature record, built from the domain:
                    // https://support.apple.com/en-us/102374
                    RecordTemplate(type: "CNAME", name: "sig1._domainkey", content: "sig1.dkim.\(domain).at.icloudmailadmin.com"),
                ],
                providerValues: [EmailProviderValue(id: "verification", kind: .verification(prefix: nil))])
        case .appleBusiness:
            // Apple lists five values (verification TXT, two MX, one CNAME, SPF TXT) but doesn't
            // publish them, so each one is pasted from the Apple Business setup screen (#2381):
            // https://support.apple.com/guide/business/set-up-email-axm2bf06ed5a/web
            return DNSPlan(
                provider: provider,
                records: [],
                providerValues: [
                    EmailProviderValue(id: "verification", kind: .verification(prefix: "apple-domain-verification=")),
                    EmailProviderValue(id: "mail-server-1", kind: .mailServer(priority: 10)),
                    EmailProviderValue(id: "mail-server-2", kind: .mailServer(priority: 20)),
                    EmailProviderValue(id: "signature", kind: .signatureHost(name: nil)),
                    EmailProviderValue(id: "sender-policy", kind: .senderPolicy),
                ])
        case .fastmail:
            return DNSPlan(
                provider: provider,
                records: [
                    RecordTemplate(type: "MX", name: "@", content: "in1-smtp.messagingengine.com", priority: 10),
                    RecordTemplate(type: "MX", name: "@", content: "in2-smtp.messagingengine.com", priority: 20),
                    RecordTemplate(type: "TXT", name: "@", content: "v=spf1 include:spf.messagingengine.com ~all"),
                    RecordTemplate(type: "CNAME", name: "fm1._domainkey", content: "fm1.\(domain).dkim.fmhosted.com"),
                    RecordTemplate(type: "CNAME", name: "fm2._domainkey", content: "fm2.\(domain).dkim.fmhosted.com"),
                    RecordTemplate(type: "CNAME", name: "fm3._domainkey", content: "fm3.\(domain).dkim.fmhosted.com"),
                    dmarcNone,
                ],
                providerValues: [])
        case .googleWorkspace:
            return DNSPlan(
                provider: provider,
                records: [
                    RecordTemplate(type: "MX", name: "@", content: "aspmx.l.google.com", priority: 1),
                    RecordTemplate(type: "MX", name: "@", content: "alt1.aspmx.l.google.com", priority: 5),
                    RecordTemplate(type: "MX", name: "@", content: "alt2.aspmx.l.google.com", priority: 5),
                    RecordTemplate(type: "MX", name: "@", content: "alt3.aspmx.l.google.com", priority: 10),
                    RecordTemplate(type: "MX", name: "@", content: "alt4.aspmx.l.google.com", priority: 10),
                    RecordTemplate(type: "TXT", name: "@", content: "v=spf1 include:_spf.google.com ~all"),
                    dmarcNone,
                ],
                providerValues: [
                    EmailProviderValue(
                        id: "signature", kind: .signatureKey(selector: "google")),
                ])
        case .protonMail:
            return DNSPlan(
                provider: provider,
                records: [
                    RecordTemplate(type: "MX", name: "@", content: "mail.protonmail.ch", priority: 10),
                    RecordTemplate(type: "MX", name: "@", content: "mailsec.protonmail.ch", priority: 20),
                    RecordTemplate(type: "TXT", name: "@", content: "v=spf1 include:_spf.protonmail.ch ~all"),
                    RecordTemplate(
                        type: "TXT", name: "_dmarc",
                        content: "v=DMARC1; p=quarantine; rua=mailto:\(dmarcReportEmail)"),
                ],
                providerValues: [
                    EmailProviderValue(
                        id: "verification", kind: .verification(prefix: "protonmail-verification=")),
                ] + (1...3).map { index in
                    let name = index == 1 ? "protonmail._domainkey" : "protonmail\(index)._domainkey"
                    return EmailProviderValue(
                        id: "signature-\(index)", kind: .signatureHost(name: name))
                })
        case .zohoMail:
            return DNSPlan(
                provider: provider,
                records: [
                    RecordTemplate(type: "MX", name: "@", content: "mx.zoho.com", priority: 10),
                    RecordTemplate(type: "MX", name: "@", content: "mx2.zoho.com", priority: 20),
                    RecordTemplate(type: "MX", name: "@", content: "mx3.zoho.com", priority: 50),
                    RecordTemplate(type: "TXT", name: "@", content: "v=spf1 include:zoho.com ~all"),
                    dmarcNone,
                ],
                providerValues: [
                    EmailProviderValue(
                        id: "verification", kind: .verification(prefix: "zoho-verification=")),
                    EmailProviderValue(
                        id: "signature", kind: .signatureKey(selector: nil)),
                ])
        }
    }

    // MARK: - SPF merge

    /// Merges a provider's `include:` mechanism into an existing SPF record instead of
    /// creating a duplicate — multiple SPF TXT records break email delivery (skill safety
    /// rule). Returns the record to write: a fresh `v=spf1 <include> ~all` when there is
    /// no existing record, the existing record unchanged when the include is already
    /// present, or the existing record with the include inserted after `v=spf1`.
    public static func mergedSPF(existing: String?, adding include: String) -> String {
        guard let existing = existing?.trimmingCharacters(in: .whitespaces), !existing.isEmpty else {
            return "v=spf1 \(include) ~all"
        }
        var mechanisms = existing.split(separator: " ").map(String.init)
        guard mechanisms.first?.lowercased() == "v=spf1" else {
            // Not an SPF record at all — start fresh rather than corrupting it.
            return "v=spf1 \(include) ~all"
        }
        guard !mechanisms.contains(include) else { return existing }
        mechanisms.insert(include, at: 1)
        return mechanisms.joined(separator: " ")
    }

    /// Folds a provider's `include:` mechanism into the domain's *existing* SPF record instead
    /// of adding `plan`'s own SPF TXT record verbatim — the wizard-facing counterpart to
    /// ``mergedSPF(existing:adding:)``, used when the owner already has an SPF record (from a
    /// prior provider, or another service like a marketing tool) that this plan would otherwise
    /// duplicate. Returns `plan` unchanged when it has no SPF record of its own, or when the
    /// merge produces the same content the plan already had (no existing record, or the
    /// existing record already includes this provider's mechanism).
    ///
    /// - Parameters:
    ///   - plan: The plan from ``dnsPlan(for:domain:dmarcReportEmail:)``.
    ///   - existingSPFRecordContent: The domain's current apex SPF TXT record content, or `nil`
    ///     if it has none.
    public static func reconcilingExistingSPF(in plan: DNSPlan, existingSPFRecordContent: String?) -> DNSPlan {
        guard let index = plan.records.firstIndex(where: isApexSPF) else { return plan }
        let merged = mergedSPF(existing: existingSPFRecordContent, adding: plan.provider.spfInclude)
        guard merged != plan.records[index].content else { return plan }
        var records = plan.records
        records[index] = RecordTemplate(type: "TXT", name: "@", content: merged)
        return DNSPlan(
            provider: plan.provider, records: records, providerValues: plan.providerValues,
            staleRecords: plan.staleRecords, replacedMailServers: plan.replacedMailServers,
            usesEmailRouting: plan.usesEmailRouting)
    }

    /// ``reconcilingExistingSPF(in:existingSPFRecordContent:)`` for a zone listing: finds the
    /// apex SPF record in `existing` itself. Cloudflare can return TXT content in quotes, and a
    /// long record as several quoted strings, so the value is read as DNS reads it before the
    /// merge. `existing` names are fully qualified.
    public static func reconcilingExistingSPF(in plan: DNSPlan, existing: [DNSRecord], domain: String) -> DNSPlan {
        let current = apexSPFRecords(in: existing, domain: normalizedName(domain)).first
        return reconcilingExistingSPF(in: plan, existingSPFRecordContent: current.map { unquoted($0.content) })
    }

    /// The SPF records at the zone's apex. `domain` is already normalized.
    private static func apexSPFRecords(in existing: [DNSRecord], domain: String) -> [DNSRecord] {
        existing.filter {
            $0.type.uppercased() == "TXT" && normalizedName($0.name) == domain
                && isSPF(unquoted($0.content))
        }
    }

    /// Whether `record` is the plan's SPF record at the apex.
    static func isApexSPF(_ record: RecordTemplate) -> Bool {
        record.type.uppercased() == "TXT" && record.name == "@" && isSPF(unquoted(record.content))
    }

    /// Whether a TXT value is an SPF record: the version is exactly `v=spf1`, alone or followed
    /// by a space ([RFC 7208 §4.5](https://www.rfc-editor.org/rfc/rfc7208#section-4.5)). The
    /// same test ``mergedSPF(existing:adding:)`` applies, so `v=spf10 …` is not SPF in either.
    private static func isSPF(_ value: String) -> Bool {
        let value = value.lowercased()
        return value == "v=spf1" || value.hasPrefix("v=spf1 ")
    }

    /// A TXT value as DNS reads it: a value over 255 characters comes back as several quoted
    /// strings, which join with nothing between them.
    private static func unquoted(_ content: String) -> String {
        EmailProviderValue.unquoted(content)
    }

    /// What an SPF record lets send: its terms, without the version tag and the closing `all`.
    private static func spfTerms(_ content: String) -> Set<String> {
        Set(unquoted(content).lowercased().split(separator: " ").map(String.init).filter {
            $0 != "v=spf1" && $0.trimmingCharacters(in: CharacterSet(charactersIn: "+-~?")) != "all"
        })
    }

    /// The apex SPF records in `existing` that `plan`'s SPF record replaces (#2422). Two SPF
    /// records at one name make SPF fail for every sender
    /// ([RFC 7208 §4.5](https://www.rfc-editor.org/rfc/rfc7208#section-4.5)), so the old one
    /// has to go once the merged one is in. A record counts only when the plan's SPF holds
    /// every term it has: removing any other record would drop a sender the owner set up.
    private static func staleSPFRecords(in existing: [DNSRecord], replacedBy plan: DNSPlan, domain: String) -> [DNSRecord] {
        let planned = plan.records.filter(isApexSPF)
        guard planned.count == 1, let content = planned.first?.content else { return [] }
        let terms = spfTerms(content)
        return apexSPFRecords(in: existing, domain: domain).filter {
            unquoted($0.content) != unquoted(content) && spfTerms($0.content).isSubset(of: terms)
        }
    }

    /// The MX records in `existing` at each name where `plan` puts mail servers, for another
    /// service than `plan`'s (#2423). Empty when `plan` has no MX records: then the plan
    /// doesn't change where mail goes. A server counts as the plan's own when it is one of the
    /// plan's hosts or belongs to the same service (another region or an older host name, such
    /// as `mx.zoho.eu` for Zoho Mail).
    private static func mailServersOfOtherServices(in existing: [DNSRecord], by plan: DNSPlan, domain: String) -> [DNSRecord] {
        var hosts: [String: Set<String>] = [:]
        var services: Set<String> = []
        for record in plan.records where record.type.uppercased() == "MX" {
            let fqdn = record.name == "@" ? domain : "\(record.name.lowercased()).\(domain)"
            hosts[fqdn, default: []].insert(normalizedName(record.content))
            if let service = mailServiceName(forMailServer: record.content) { services.insert(service) }
        }
        return existing.filter {
            guard $0.type.uppercased() == "MX", let planned = hosts[normalizedName($0.name)] else { return false }
            if planned.contains(normalizedName($0.content)) { return false }
            if let service = mailServiceName(forMailServer: $0.content), services.contains(service) { return false }
            return true
        }
    }

    /// Whether `host` is one of Cloudflare Email Routing's mail servers.
    static func isEmailRouting(_ host: String) -> Bool {
        mailServiceName(forMailServer: host) == emailRoutingName
    }

    private static let emailRoutingName = "Cloudflare Email Routing"

    /// The domains of Zoho Mail's regional data centers.
    private static let zohoDomains = [
        "zoho.com", "zoho.eu", "zoho.in", "zoho.com.au", "zoho.jp", "zoho.com.cn", "zoho.sa", "zohocloud.ca",
    ]

    /// The owner-facing name of the service a mail server host belongs to, or `nil` when
    /// Anglesite doesn't know it (the caller then says "another mail service"). Matches on the
    /// host's domain, so every server of one service gives the same name.
    public static func mailServiceName(forMailServer host: String) -> String? {
        let host = normalizedName(host)
        func under(_ suffix: String) -> Bool { host == suffix || host.hasSuffix("." + suffix) }
        if under("google.com") || under("googlemail.com") { return Provider.googleWorkspace.displayName }
        if under("messagingengine.com") { return Provider.fastmail.displayName }
        if under("icloud.com") { return "iCloud+" }
        if under("protonmail.ch") { return Provider.protonMail.displayName }
        if zohoDomains.contains(where: under) { return Provider.zohoMail.displayName }
        if under("outlook.com") { return "Microsoft 365" }
        if under("mx.cloudflare.net") { return emailRoutingName }
        return nil
    }

    /// Merges a whole SPF policy the owner pasted (from a provider that doesn't publish one,
    /// Apple Business) into the domain's existing SPF record. Two SPF records at one name make
    /// SPF fail for every sender ([RFC 7208 §4.5](https://www.rfc-editor.org/rfc/rfc7208#section-4.5)).
    /// The pasted mechanisms the existing record doesn't have go in before its `all`, which stays: the
    /// owner chose it. With no existing record, the pasted policy is used as is.
    public static func mergedSPF(existing: String?, policy: String) -> String {
        guard let existing = existing.map(unquoted), isSPF(existing) else { return policy }
        var terms = existing.split(separator: " ").map(String.init)
        var have = Set(terms.map { $0.lowercased() })
        for term in policy.split(separator: " ").dropFirst().map(String.init) {
            let lower = term.lowercased()
            let bare = lower.trimmingCharacters(in: CharacterSet(charactersIn: "+-~?"))
            guard bare != "all", !lower.hasPrefix("redirect="), !lower.hasPrefix("exp="), !have.contains(lower)
            else { continue }
            terms.insert(term, at: terms.firstIndex { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "+-~?")) == "all" } ?? terms.count)
            have.insert(lower)
        }
        return terms.joined(separator: " ")
    }

    /// What has to change so the domain's one SPF record lets Cloudflare Email Routing send
    /// (`EmailForwardingSetup`): the record to add, if any, and the records it replaces. Empty when
    /// the domain has no SPF record, because Cloudflare then writes its own
    /// ([Cloudflare docs](https://developers.cloudflare.com/email-service/configuration/domains/)).
    static func emailRoutingSPF(in existing: [DNSRecord], domain: String)
        -> (add: RecordTemplate?, stale: [DNSRecord])
    {
        let current = apexSPFRecords(in: existing, domain: normalizedName(domain))
        guard let first = current.first else { return (nil, []) }
        let merged = (current.dropFirst().map { unquoted($0.content) } + ["v=spf1 include:_spf.mx.cloudflare.net"])
            .reduce(unquoted(first.content)) { mergedSPF(existing: $0, policy: $1) }
        let isThere = current.contains { unquoted($0.content) == merged }
        return (
            isThere ? nil : RecordTemplate(type: "TXT", name: "@", content: merged),
            current.filter { unquoted($0.content) != merged })
    }

    /// `records` with each apex SPF record merged into the zone's existing SPF record, for
    /// records built from the owner's pastes after the plan's own SPF was reconciled.
    public static func reconcilingPastedSPF(_ records: [RecordTemplate], existing: [DNSRecord], domain: String) -> [RecordTemplate] {
        let apex = normalizedName(domain)
        let existingSPF = apexSPFRecords(in: existing, domain: apex).first?.content
        return records.map { record in
            guard isApexSPF(record) else { return record }
            return RecordTemplate(type: "TXT", name: "@", content: mergedSPF(existing: existingSPF, policy: record.content))
        }
    }

    /// Drops what `existing` already holds, so running Email Setup again (to paste a value the
    /// owner didn't have the first time, #2311) adds only what is new instead of failing on
    /// duplicates or doubling a record that must be unique. `existing` names are fully qualified.
    ///
    /// A record counts as present when the zone has:
    /// - the same type, name and value (MX, SPF), or
    /// - any record at a CNAME's name (a CNAME can't share its name, so an add would fail), or
    /// - any DMARC record at `_dmarc` (two DMARC records mean no DMARC policy,
    ///   [RFC 7489 §6.6.3](https://www.rfc-editor.org/rfc/rfc7489#section-6.6.3)), or
    /// - any DKIM key at a `_domainkey` name (one key per selector).
    ///
    /// A provider value is dropped when ``EmailProviderValue/isSet(in:domain:purpose:)`` says the
    /// zone has it.
    ///
    /// The result also names, in ``DNSPlan/staleRecords``, each old apex SPF record the plan's
    /// SPF record replaces (#2422). That holds when the plan's SPF record is already in the
    /// zone too: an earlier run added it but could not remove the old one.
    ///
    /// It also names, in ``DNSPlan/replacedMailServers``, each mail server in the zone at a name
    /// where the plan puts its own, for a host the plan doesn't use (#2423). Those stay until
    /// the owner agrees, with ``DNSPlan/replacingOldMailServers()``. Cloudflare Email Routing's
    /// servers are locked, so they set ``DNSPlan/usesEmailRouting`` instead.
    public static func removingExisting(_ existing: [DNSRecord], from plan: DNSPlan, domain: String) -> DNSPlan {
        let domain = normalizedName(domain)
        let have = Set(existing.map { key(type: $0.type, fqdn: $0.name, content: $0.content) })
        func isPresent(_ record: RecordTemplate) -> Bool {
            let fqdn = record.name == "@" ? domain : "\(record.name.lowercased()).\(domain)"
            if have.contains(key(type: record.type, fqdn: fqdn, content: record.content)) { return true }
            let atName = existing.filter { normalizedName($0.name) == fqdn }
            switch record.type.uppercased() {
            case "CNAME":
                return !atName.isEmpty
            case "TXT":
                let values = atName.filter { $0.type.uppercased() == "TXT" }
                    .map { unquoted($0.content).lowercased() }
                let content = record.content.lowercased()
                for tag in ["v=dmarc1", "v=dkim1"] where content.hasPrefix(tag) {
                    if values.contains(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix(tag) }) { return true }
                }
                return false
            default:
                return false
            }
        }
        let purpose = DomainRecordPurpose.Email.provider(plan.provider)
        let stale = staleSPFRecords(in: existing, replacedBy: plan, domain: domain)
        let others = mailServersOfOtherServices(in: existing, by: plan, domain: domain)
        let oldServers = others.filter { !isEmailRouting($0.content) }
        return DNSPlan(
            provider: plan.provider,
            records: plan.records.filter { !isPresent($0) },
            providerValues: plan.providerValues.filter { !$0.isSet(in: existing, domain: domain, purpose: purpose) },
            staleRecords: plan.staleRecords + stale.filter { !plan.staleRecords.contains($0) },
            replacedMailServers: plan.replacedMailServers + oldServers.filter { !plan.replacedMailServers.contains($0) },
            usesEmailRouting: plan.usesEmailRouting || others.contains { isEmailRouting($0.content) })
    }

    private static func normalizedName(_ name: String) -> String {
        var name = name.trimmingCharacters(in: .whitespaces).lowercased()
        if name.hasSuffix(".") { name.removeLast() }
        return name
    }

    private static func key(type: String, fqdn: String, content: String) -> String {
        let type = type.uppercased()
        // TXT values are case-sensitive (keys, tokens) and may come back quoted; host names are not.
        let value = type == "TXT" ? unquoted(content) : normalizedName(content)
        return "\(type) \(normalizedName(fqdn)) \(value)"
    }

    // MARK: - Owner-facing education

    /// Plain-English record explanations (the skill's `EXPLAIN_STEPS` copy), keyed by the
    /// record's role. Used verbatim so non-technical owners hear consistent language.
    public static func explanation(forRecordType type: String, name: String = "") -> String {
        switch type.uppercased() {
        case "MX":
            return "These tell the internet where to deliver your email."
        case "CNAME":
            return "This adds a digital signature so email providers trust your messages."
        case "TXT" where name == "_dmarc":
            return "This tells email providers what to do with messages that fail security checks."
        case "TXT":
            return "This prevents scammers from sending fake email from your domain."
        default:
            return "This record is part of your email provider's required setup."
        }
    }

    /// Shown before switching providers (skill safety rule): old MX/SPF/DKIM records are
    /// removed first, and delivery is interrupted during the switch.
    public static let providerSwitchWarning =
        "I'll remove the old email records before adding new ones. Your email will be interrupted during the switch."
}
