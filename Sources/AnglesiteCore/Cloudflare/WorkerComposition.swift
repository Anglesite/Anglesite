import Foundation

/// Composes a site's Cloudflare Worker: the `@dwk/*` social endpoints behind the site's static
/// assets. A site with none of them has only its files and no code. ``CloudflareConfigScript``
/// writes the result as `cloudflare.config.ts`, and `SocialWorkerProvisionCommand` fills the
/// Cloudflare resource identifiers once provisioning has created the backing stores.
public enum WorkerComposition {

    /// Ways `compose` can refuse to generate — all exist to keep input Cloudflare would
    /// reject (or that is unvalidated) out of the generated file.
    public enum ConfigError: Error, Sendable {
        /// `siteName` fails Cloudflare's rule for a Worker's name
        /// (``WorkerSiteName/isValidWorkerName(_:)``: lowercase alphanumerics, underscores, and
        /// dashes, not starting with a dash) — anything else is rejected up front. Callers derive a
        /// conforming name via ``WorkerSiteName/derive(from:)``; passing a raw site UUID (upper-
        /// case hex) is exactly the mistake that crash-looped every local preview of a Worker (#1750).
        case invalidSiteName(String)
        /// An R2 bucket's name — whether derived from `siteName` or supplied via
        /// `ProvisionedResources` — fails Cloudflare's bucket rule
        /// (``WorkerSiteName/isValidR2BucketName(_:)``). Refused here so the failure surfaces as a
        /// single clear error instead of a config-validation crash loop under `cf dev`.
        case invalidR2BucketName(String)
        /// A route claim got here without passing `WorkerRouteClaims` validation
        /// (callers derive claims via `WorkerRouteClaims.activeClaims`, which validates; this is
        /// the defense-in-depth backstop so an unvalidated path can never be interpolated into
        /// the generated file).
        case invalidRouteClaim(path: String, reason: String)
        /// A feature asked of an ``Host/emdash`` composition that an EmDash site doesn't offer
        /// (#2162): Micropub (it writes posts into git, and its `MEDIA` binding is EmDash's media
        /// bucket), a running experiment, MCP or Inbox Capture. Callers leave them out; this is
        /// the backstop, so EmDash's own bindings can never be shadowed.
        case notComposableOnEmDash(String)
    }

    /// The Durable Object classes that the template's `worker/worker.ts` always exports, whether or
    /// not a feature uses them.
    static let durableObjectClasses = ["ActivityPubObject", "SolidPodObject"]

    /// Where the composed social endpoints run (#2162).
    public enum Host: Sendable, Equatable {
        /// Their own Worker, in front of the site's static assets: the file is the whole
        /// configuration.
        case staticAssets
        /// Inside an EmDash site's Worker (decision 7 of the external-CMS ADR,
        /// `docs/specs/2026-09-28-external-cms-content-source-decision.md`): the file holds only
        /// the social bindings, and the crons go to ``Composition/cronSchedules``.
        /// `EmDashWorkerConfig` writes the Worker's name, entry, assets and observability and
        /// merges these in. The generic `DB` binding is left out, because EmDash's database holds
        /// that name and no social endpoint reads it.
        case emdash
    }

    /// `@dwk/indieauth`'s catalog id — a magic string composition keys off directly (its binding
    /// name, `AUTH_DB`, is part of its public contract, unlike every other `@dwk/*` package which
    /// only needs generic `resources` flags), shared so a typo in one comparison site can't
    /// silently diverge from another.
    public static let indieauthWorkerID = "indieauth"

    /// Where the social endpoints' D1 migrations live in the site (`AUTH_DB` and `EXPERIMENTS_DB`),
    /// relative to its root: the directory `cf d1 migrations apply` is given (#2081).
    public static let socialMigrationsDirectory = "worker/migrations"

    /// `@dwk/webmention`'s catalog id — like `indieauthWorkerID`, composition keys off this
    /// directly for the receiver's three bespoke bindings (`WEBMENTION_INBOX`, the Queue,
    /// `SITE_URL`), since those binding names are part of `@dwk/webmention`'s public composition
    /// contract, not something a generic `resources` flag can express without a paired schema
    /// change in the external `davidwkeith/workers` catalog repo.
    public static let webmentionWorkerID = "webmention"

    /// `@dwk/micropub`'s catalog id — like `webmentionWorkerID`, composition keys off this
    /// directly for the create/update/delete endpoint's bespoke `MICROPUB_DB` binding, since that
    /// binding name is part of `@dwk/micropub`'s public composition contract, not something a
    /// generic `resources` flag can express. `MEDIA` (R2) is emitted by the `hasMicropub`-scoped
    /// block below (not the generic `needsR2` flag), because that flag can't distinguish binding
    /// names and would also fire for `solid-pod`/`webdav` (which also declare an `r2` resource).
    public static let micropubWorkerID = "micropub"

    /// `@dwk/activitypub`'s catalog id — like `webmentionWorkerID`/`micropubWorkerID`, composition
    /// keys off this directly for the actor's bespoke `ACTOR` Durable Object binding, since the
    /// binding name and class name (`ActivityPubObject`) are part of `@dwk/activitypub`'s public
    /// composition contract (its README documents the exact `durable_objects`/`migrations` shape),
    /// not something the generic `resources` flags (`needsD1`/`needsKV`/`needsR2`) can express.
    public static let activitypubWorkerID = "activitypub"

    /// `@dwk/mastodon-api`'s catalog id (#2687). It reads the actor's own Durable Object, and signs
    /// the owner in with the site's IndieAuth database and secrets, so composition only adds the
    /// `MASTODON_API` var that turns it on.
    public static let mastodonApiWorkerID = "mastodon-api"

    /// `@dwk/websub`'s catalog id — like `webmentionWorkerID`, composition keys off this
    /// directly for the hub's bespoke bindings (`WEBSUB_DB`, its own Queue, `SITE_URL`), since
    /// those binding names are part of `@dwk/websub`'s public composition contract.
    public static let websubWorkerID = "websub"

    /// `@dwk/microsub`'s catalog id — like `webmentionWorkerID`, composition keys off this
    /// directly for the reader's bespoke bindings (`MICROSUB_DB`, its own Queue), since those
    /// binding names are part of `@dwk/microsub`'s public composition contract. The catalog
    /// declares `requires: ["indieauth"]`, so `WorkerActivation` always activates `indieauth`
    /// alongside this one — the `AUTH_DB`/`TOKEN_SIGNING_KEY` bindings below fall out for free.
    public static let microsubWorkerID = "microsub"

    /// `@dwk/solid-oidc`'s catalog id — its `AUTH_DB` binding name is hardcoded in its own
    /// public contract (its README's bindings table), identical to `@dwk/indieauth`'s. The
    /// catalog declares `requires: ["indieauth"]`, so `WorkerActivation` always activates
    /// indieauth alongside this one and the shared `AUTH_DB` block below satisfies both —
    /// solid-oidc's own `solid_oidc_codes` table coexists there under its own name, no second
    /// D1 database, no binding collision.
    public static let solidOidcWorkerID = "solid-oidc"

    /// `@dwk/solid-pod`'s catalog id — composition keys off this directly for its bespoke
    /// `POD` Durable Object (class `SolidPodObject`) and its own `BLOBS` R2 bucket, which is
    /// deliberately distinct from Micropub's `MEDIA` bucket even though solid-pod's catalog
    /// `resources` also declares an `r2` entry (the generic `needsR2` flag can't distinguish
    /// binding names — see the `hasMicropub`-scoped MEDIA block below).
    public static let solidPodWorkerID = "solid-pod"

    /// `@dwk/webdav`'s catalog id — reuses `solid-pod`'s `POD`/`BLOBS` bindings (its catalog
    /// `requires: ["solid-pod"]`) and adds only its own `WEBDAV_PEPPER` secret.
    public static let webdavWorkerID = "webdav"

    /// `@dwk/webfinger`'s catalog id. Its handler has no binding of its own.
    public static let webfingerWorkerID = "webfinger"

    /// `@dwk/atproto-oauth`'s catalog id (#1237): a contact signs in with a Bluesky handle to read
    /// the owner's private posts. It keeps its sessions in `AUTH_DB` and the contact list is in
    /// `SOCIAL_KV`, so composition only adds the `ATPROTO_SIGN_IN` var that turns it on.
    public static let atprotoSignInWorkerID = "atproto-oauth"

    /// The catalog workers that the template's Worker has code for (#2687). The catalog lists every
    /// published package, and an owner could turn on one that then answered nothing, so
    /// `WorkerCatalogFetcher` leaves the others out. Add an id here in the change that adds its
    /// handler to `Resources/Template/worker/worker.ts`.
    public static let templateWorkerIDs: Set<String> = [
        indieauthWorkerID, webmentionWorkerID, micropubWorkerID, activitypubWorkerID, mastodonApiWorkerID,
        websubWorkerID, microsubWorkerID, solidOidcWorkerID, solidPodWorkerID, webdavWorkerID, webfingerWorkerID,
        atprotoSignInWorkerID,
    ]

    /// Workers that one needs because of how the template composes it, beyond the `requires` of its
    /// catalog entry. `@dwk/mastodon-api` leaves the owner's sign-in to its host, and the template
    /// uses IndieAuth's: the owner password, the signing key and `AUTH_DB`. The Bluesky sign-in is
    /// for private posts, which Micropub keeps, and Micropub brings IndieAuth's bindings with it.
    static let templateRequirements: [String: [String]] = [
        mastodonApiWorkerID: [indieauthWorkerID],
        atprotoSignInWorkerID: [micropubWorkerID, indieauthWorkerID],
    ]

    /// Whether the composed Worker needs `SOCIAL_KV`. Provisioning creates the namespace on this and
    /// `compose` binds it on this, so one never happens without the other. No catalog
    /// entry asks for a KV namespace, but two parts of the template count requests in it, and both
    /// refuse every request without it: the MCP server (#1576), and the page where the owner
    /// approves a sign-in with IndieAuth (#2687).
    static func needsSocialKV(workers: [WorkerDescriptor], mcpEnabled: Bool) -> Bool {
        mcpEnabled || workers.contains { $0.resources.needsKV || $0.id == indieauthWorkerID }
    }

    /// Whether the composed Worker needs the `MEDIA` bucket. Provisioning creates it on this and
    /// `compose` binds it on this. Micropub keeps the pictures of posts in it, and so does the
    /// Mastodon API when apps may post. With that turned off again, the Worker still serves the
    /// pictures of the posts that are out, so a bucket that exists stays bound.
    static func needsMediaBucket(
        workers: [WorkerDescriptor], mastodonWritesSince: String?, existing bucketName: String? = nil
    ) -> Bool {
        func has(_ id: String) -> Bool { workers.contains { $0.id == id } }
        return has(micropubWorkerID)
            || has(activitypubWorkerID) && has(mastodonApiWorkerID)
            && (mastodonWritesSince != nil || bucketName != nil)
    }

    /// The bespoke app-side inbox-capture route (#587) — not a `@dwk/workers` catalog worker, so
    /// its claim lives here rather than in `catalog.json`. Appended automatically when
    /// `compose` is called with `inboxCaptureEnabled`.
    public static let inboxCaptureRouteClaim = WorkerRouteClaim(
        path: "/inbox",
        match: .exact,
        methods: ["POST"],
        handler: "inbox-capture"
    )

    /// Route claim for the read-only MCP server (#1576) — same static-let pattern as
    /// `inboxCaptureRouteClaim` above, since `/mcp` is app-owned (not sourced from the
    /// `@dwk/workers` catalog).
    public static let mcpRouteClaim = WorkerRouteClaim(
        path: "/mcp",
        match: .exact,
        methods: ["GET", "POST", "HEAD"],
        handler: "mcp"
    )

    /// Route claim for the RFC 9727 API Catalog (#1659) — same app-owned-route rationale as
    /// `mcpRouteClaim`: it's Anglesite's own aggregation of whichever social endpoints are
    /// actually live, not a package any single `@dwk/workers` catalog entry publishes. Unlike
    /// `mcpRouteClaim`/`inboxCaptureRouteClaim`, its path sits under `/.well-known/`, so it's
    /// appended via ``withCatalogClaims(_:workers:)`` rather than inline in
    /// `compose` — callers need it in the *owner-attributed* claim list (before
    /// `compose` strips ownership) so #744's `WellKnownInventory` collision check
    /// sees it too, not just `runWorkerFirst`.
    public static let apiCatalogRouteClaim = WorkerRouteClaim(
        path: "/.well-known/api-catalog",
        match: .exact,
        methods: ["GET", "HEAD"],
        handler: "api-catalog",
        specificationURL: URL(string: "https://www.rfc-editor.org/rfc/rfc9727")
    )

    /// Owner id attributed to `apiCatalogRouteClaim` in a `WorkerRouteClaims.OwnedClaim` — never
    /// a real `@dwk/workers` catalog id, mirroring `WellKnownInventory`'s own `"generator:…"`
    /// prefix convention for the same reason: naming the source without pretending it's a
    /// catalog package.
    public static let apiCatalogOwnerID = "app:api-catalog"

    /// Route claim for the Agentic Resource Discovery catalog (#1661): the template Worker lists
    /// the same live endpoints there as at `apiCatalogRouteClaim`, in the form agent registries
    /// search. Appended with it, for the same reasons.
    public static let aiCatalogRouteClaim = WorkerRouteClaim(
        path: "/.well-known/ai-catalog.json",
        match: .exact,
        methods: ["GET", "HEAD"],
        handler: "ai-catalog",
        specificationURL: URL(string: "https://agenticresourcediscovery.org/")
    )

    /// Owner id for `aiCatalogRouteClaim` — the same `"app:…"` convention as `apiCatalogOwnerID`.
    public static let aiCatalogOwnerID = "app:ai-catalog"

    /// Route claim for the Workers Issues relay's domain proof (#2095 slice 5): the template
    /// Worker serves `ANGLESITE_ISSUES_PROOF` here, and the relay fetches it to confirm the
    /// registering owner controls the site. App-owned and under `/.well-known/`, so — like
    /// `apiCatalogRouteClaim` — it's appended to the owner-attributed list via
    /// ``withIssuesProofClaim(_:workers:enabled:)`` so #744's collision check sees it.
    public static let issuesProofRouteClaim = WorkerRouteClaim(
        path: "/.well-known/anglesite-issues-proof",
        match: .exact,
        methods: ["GET", "HEAD"],
        handler: "anglesite-issues-proof"
    )

    /// Owner id for `issuesProofRouteClaim` — the same `"app:…"` convention as `apiCatalogOwnerID`.
    public static let issuesProofOwnerID = "app:anglesite-issues-proof"

    /// Appends `issuesProofRouteClaim` when Workers Issues is on and the site composes `@dwk/*`
    /// packages (`!workers.isEmpty`). Without packages there is nothing for the relay to attribute,
    /// so the site never registers and needs no proof. Callers feed the result to both
    /// `compose` and the `.well-known` collision check, the same single append point
    /// as ``withCatalogClaims(_:workers:)``.
    public static func withIssuesProofClaim(
        _ claims: [WorkerRouteClaims.OwnedClaim], workers: [WorkerDescriptor], enabled: Bool
    ) -> [WorkerRouteClaims.OwnedClaim] {
        guard enabled, !workers.isEmpty else { return claims }
        return claims + [WorkerRouteClaims.OwnedClaim(owner: issuesProofOwnerID, claim: issuesProofRouteClaim)]
    }

    /// Appends `apiCatalogRouteClaim` and `aiCatalogRouteClaim` to `claims` whenever the site has
    /// any active social Worker (`!workers.isEmpty` — the same `hasSocialFeatures` gate
    /// `compose` computes internally): the catalogs have nothing to report until the
    /// social layer is composed at all (#1659, #1661). Callers pass the result both to
    /// `compose`'s `routeClaims` (so `runWorkerFirst` actually routes the
    /// paths to the Worker) and to `SocialWorkerProvisionCommand.provision`'s
    /// `wellKnownDynamicClaims` (so #744's collision check sees them) — a single append point keeps
    /// the two from silently diverging.
    public static func withCatalogClaims(
        _ claims: [WorkerRouteClaims.OwnedClaim], workers: [WorkerDescriptor]
    ) -> [WorkerRouteClaims.OwnedClaim] {
        guard !workers.isEmpty else { return claims }
        return claims + [
            WorkerRouteClaims.OwnedClaim(owner: apiCatalogOwnerID, claim: apiCatalogRouteClaim),
            WorkerRouteClaims.OwnedClaim(owner: aiCatalogOwnerID, claim: aiCatalogRouteClaim),
        ]
    }

    /// The Cloudflare resource identifiers/names provisioning has created for a site. Every field
    /// is optional: `nil` means "not provisioned yet", and composition leaves the id out (or uses a
    /// deterministic name) instead of failing — so config can be generated before, during, and
    /// after provisioning without a separate schema per phase.
    public struct ProvisionedResources: Sendable, Equatable, Codable {
        /// The shared per-site D1 database's Cloudflare id — an *id* (unlike the queue/R2 names)
        /// because a Worker's configuration references databases by id.
        public var d1DatabaseID: String?
        /// The database's name, when Anglesite didn't make it (#2685). `nil` for `\(siteName)-social`.
        public var d1DatabaseName: String?
        /// The `SOCIAL_KV` namespace's Cloudflare id — an id for the same reason as
        /// `d1DatabaseID`.
        public var kvNamespaceID: String?
        /// The R2 bucket name backing Micropub's `MEDIA` binding — a deterministic name
        /// (`\(siteName)-media`), not an id: a Worker references buckets by name.
        public var r2BucketName: String?
        /// The Cloudflare Queue name backing `@dwk/webmention`'s async verify step. Like
        /// `r2BucketName`, this is a deterministic name (`\(siteName)-webmention`), not an id —
        /// a Worker references queues by name.
        public var queueName: String?
        /// The Cloudflare Queue name backing `@dwk/websub`'s intent verification and
        /// per-subscriber delivery fan-out — deterministic (`\(siteName)-websub`), separate from
        /// `queueName` so the composed Worker's `queue()` handler can dispatch on the name
        /// suffix. Optional like every other field: `nil` decodes cleanly from settings
        /// persisted before this field existed.
        public var websubQueueName: String?
        /// The Cloudflare Queue name backing `@dwk/microsub`'s feed-poll fan-out and retries —
        /// deterministic (`\(siteName)-microsub`), separate from `queueName`/`websubQueueName` so
        /// the composed Worker's `queue()` handler can dispatch on the name suffix. Optional like
        /// every other field: `nil` decodes cleanly from settings persisted before this field
        /// existed.
        public var microsubQueueName: String?
        /// The Cloudflare R2 bucket name backing `@dwk/solid-pod`'s blob storage (binding
        /// `BLOBS`) — deterministic (`\(siteName)-pod-blobs`), distinct from `r2BucketName`
        /// (Micropub's `MEDIA` bucket) since the two hold semantically different content.
        public var podBlobsR2BucketName: String?
        /// The provisioned `INBOX_KV` namespace id (#587, #764). `nil` until inbox capture's
        /// first successful provisioning run.
        public var inboxKVNamespaceID: String?
        /// The Cloudflare account id that owns `inboxKVNamespaceID` — `InboxSubmissionSync`
        /// needs this to address the namespace directly; every other client in this codebase
        /// re-resolves account id live from the token instead of persisting it, but inbox
        /// capture's sync path runs independently of any single deploy/provisioning call and
        /// needs a stable, already-resolved value.
        public var inboxAccountID: String?

        /// Memberwise creation; the all-`nil` default is the pre-provisioning state.
        public init(
            d1DatabaseID: String? = nil, d1DatabaseName: String? = nil,
            kvNamespaceID: String? = nil, r2BucketName: String? = nil,
            queueName: String? = nil, websubQueueName: String? = nil, microsubQueueName: String? = nil,
            podBlobsR2BucketName: String? = nil, inboxKVNamespaceID: String? = nil, inboxAccountID: String? = nil
        ) {
            self.d1DatabaseID = d1DatabaseID
            self.d1DatabaseName = d1DatabaseName
            self.kvNamespaceID = kvNamespaceID
            self.r2BucketName = r2BucketName
            self.queueName = queueName
            self.websubQueueName = websubQueueName
            self.microsubQueueName = microsubQueueName
            self.podBlobsR2BucketName = podBlobsR2BucketName
            self.inboxKVNamespaceID = inboxKVNamespaceID
            self.inboxAccountID = inboxAccountID
        }
    }

    /// The result of composing one site's Worker: the resources (echoed back — already typed on the
    /// way in via `resources:`), the paths that reach the Worker before a file, and the Worker itself.
    public struct Composition: Sendable, Equatable {
        public let resources: ProvisionedResources
        public let effectiveRoutes: [String]
        /// The cron schedules the social endpoints need. `EmDashWorkerConfig` merges them with
        /// EmDash's own.
        public let cronSchedules: [String]
        /// The Worker's bindings, less the static-assets one, for `EmDashWorkerConfig` to add to
        /// EmDash's. Required, with no default: a hand-built value with an empty set would deploy
        /// without the social bindings and give no error.
        public let bindings: WorkerBindingSet
        /// The whole Worker of a ``Host/staticAssets`` composition, for `cloudflare.config.ts`
        /// (#2081). `nil` for ``Host/emdash``, whose Worker `EmDashWorkerConfig` writes.
        public let staticSiteWorker: CloudflareConfigScript.Worker?

        public init(
            resources: ProvisionedResources, effectiveRoutes: [String], cronSchedules: [String] = [],
            bindings: WorkerBindingSet, staticSiteWorker: CloudflareConfigScript.Worker? = nil
        ) {
            self.resources = resources
            self.effectiveRoutes = effectiveRoutes
            self.cronSchedules = cronSchedules
            self.bindings = bindings
            self.staticSiteWorker = staticSiteWorker
        }
    }

    /// The Workers runtime that the composed Worker is written for.
    static let compatibilityDate = "2026-07-15"
    static let compatibilityFlags = ["nodejs_compat"]

    /// Whether `value` is a well-formed Workers Issues proof: exactly 64 lowercase hex characters.
    static func isIssuesProof(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    /// Composes the Worker of a site with the given workers enabled.
    ///
    /// - Parameters:
    ///   - siteName: The Worker name (used as the Cloudflare Workers project name). Must satisfy
    ///     Cloudflare's rule, `^[a-z0-9_][a-z0-9_-]*$` — derive it with
    ///     ``WorkerSiteName/derive(from:)`` rather than passing a display name or site UUID.
    ///   - workers: The effective active `@dwk/workers` catalog descriptors. Empty = static-only
    ///     deploy.
    ///   - routeClaims: The effective active dynamic-route claims (#746), already validated by
    ///     `WorkerRouteClaims.activeClaims`. Emitted as selective `runWorkerFirst`
    ///     patterns so *only* claimed routes bypass asset-first serving — a static asset can no
    ///     longer shadow an active dynamic route, while every unclaimed path keeps Cloudflare's
    ///     asset-first fallback. Omitted entirely when there are no active dynamic routes.
    ///   - resources: The site's provisioned Cloudflare resource identifiers and names — D1 and KV
    ///     are ids (``ProvisionedResources/d1DatabaseID``, ``ProvisionedResources/kvNamespaceID``),
    ///     while R2 and the queues are deterministic names, not ids (see
    ///     ``ProvisionedResources`` for the per-field rationale).
    ///   - inboxCaptureEnabled: Whether inbox-capture support is composed in: appends the
    ///     inbox-capture route claim to `routeClaims`, and always gates its KV
    ///     binding. The Worker's entry point, the `ASSETS` binding, and observability are each gated on this flag *or* `hasSocialFeatures` (any
    ///     active `workers`) — either one alone is enough to emit them.
    ///   - inboxKVNamespaceID: The inbox KV namespace ID. Optional even when
    ///     `inboxCaptureEnabled` is `true` — if `nil` or empty, the binding
    ///     has no id until provisioning fills it in, rather than throwing.
    ///   - inboxForwardEmail: The owner's email address (`DomainConfig.Email.dmarcReportEmail`,
    ///     already captured by `EmailSetupPlanner`/`EmailSetupExecutor`) that `/inbox`
    ///     submissions should additionally forward to (#1570, reconciling #587 with the
    ///     email-as-DM decision) — the KV→git commit-back pipeline stays the structured record;
    ///     this is purely additive. Ignored unless `inboxCaptureEnabled` is `true`. `nil`, empty,
    ///     or a value that fails `isSafeVarValue`/contains no `"@"` omits both the
    ///     `SEND_EMAIL` binding and the `INBOX_FORWARD_EMAIL` var entirely — the composed
    ///     Worker's `handleInbox` degrades to KV-only capture without either bound
    ///     (`worker.ts`'s concern, not this function's).
    ///   - siteURL: The site's public URL, threaded into the composed Worker's config.
    ///   - displayName: The site's display name (`SiteSettings.displayName`, already falling back
    ///     to the site name by the time a caller passes it in — this function stays pure and does
    ///     no fallback of its own), threaded into the ActivityPub actor's `AP_DISPLAY_NAME` var.
    ///     `nil` when unknown; the composed Worker's actor document then falls back to a fixed
    ///     generic name (`worker.ts`'s concern, not this function's).
    ///   - activityPubActorType: The ActivityPub actor's AS2 type (V-5.1b, #907;
    ///     `SiteSettings.communityActorURL`'s sibling concept) — `"Group"` for a hosted community,
    ///     `nil`/anything else for an ordinary Person actor. Only `"Group"` ever emits a var; the
    ///     composed Worker's actor document otherwise defaults to Person (`worker.ts`'s concern).
    ///   - moderators: Actor IRIs authorized to moderate this site's Group actor
    ///     (`SiteSettings.moderators`) — ignored for a Person actor. Emitted as a comma-joined
    ///     `AP_MODERATORS` var (a var has no list type); each IRI is filtered
    ///     through `isSafeVarValue` individually, same as `siteURL`/`displayName`.
    ///   - apUsername: The ActivityPub handle override (`.site-config`'s `AP_USERNAME`, #1239) —
    ///     git-visible, unlike `displayName`, so the owner can hand-edit it outside the app. `nil`
    ///     when unset, exactly like `displayName`; the composed Worker's `preferredUsername` then
    ///     falls back to the serving hostname (`worker.ts`'s concern, not this function's). Never
    ///     affects the actor IRI, which stays fixed regardless.
    ///   - apIcon: The ActivityPub actor's avatar (#1771; `DeployCoordinator.resolveActivityPubIcon`
    ///     — `.site-config`'s `AP_ICON` override, else the site's `apple-touch-icon.png`): an
    ///     absolute `http(s)` URL or a root-relative path, emitted verbatim as `AP_ICON`. `nil`
    ///     when the site has no image at all; the composed Worker's actor document then carries
    ///     no `icon` (`worker.ts`'s concern, not this function's). A root-relative value is
    ///     resolved against the serving origin at request time, so it stays valid even before
    ///     the site's public URL is known.
    ///   - alsoKnownAs: Actor IRIs of the owner's old Fediverse accounts (#2568,
    ///     ``MovedFromAccounts``) — emitted as a comma-joined `AP_ALSO_KNOWN_AS` var, filtered like
    ///     `moderators`. Empty omits the var, so the actor document of a site that doesn't use it
    ///     stays unchanged.
    ///   - apProfile: The bio, banner and links of the Fediverse profile (#2671,
    ///     ``FediverseProfile/variable(for:)``) as one JSON string, emitted as `AP_PROFILE`. `nil`
    ///     omits the var, and the actor keeps the Worker's own one-line bio.
    ///   - apActorSlug: The last part of the address of an actor that is older than the site's
    ///     Anglesite Worker (#2684, ``ActivityPubActor/configuredSlug(siteDirectory:)``), emitted as
    ///     `AP_ACTOR_SLUG`. `nil` omits the var, and the actor is at `/users/site`.
    ///   - apSharedInbox: Whether that actor keeps its shared inbox at `/inbox` (#2684), emitted as
    ///     `AP_SHARED_INBOX`. The catalog's `activitypub` entry already claims the path.
    ///   - bearerTokensSince: Since when apps that can't make a DPoP-bound token may use Micropub and
    ///     Microsub (#2686, ``PostingAppAccess``), emitted as `INDIEAUTH_BEARER_TOKENS_SINCE`.
    ///     Ignored when neither is active. `nil` omits the var, and every token is bound.
    ///   - mastodonWritesSince: Since when Mastodon apps may also post, follow and change the profile
    ///     (``MastodonAppAccess``), emitted as `MASTODON_API_WRITES_SINCE`. Ignored while the
    ///     Mastodon API is off. `nil` omits the var, and the API only reads.
    ///   - apPublished: The actor's join date (``ActivityPubActor/published(siteDirectory:)``),
    ///     emitted as `AP_PUBLISHED`. `nil` omits the var, and the actor has no date.
    ///   - experiments: The site's declared experiments (`DomainConfig.Experiments.active`,
    ///     #1270 slice 3) — only entries with `status == "running"` contribute anything. A
    ///     running experiment is Worker composition's third enabler (alongside
    ///     `hasSocialFeatures` and `inboxCaptureEnabled`): its tested `page`, a `"pageview"`
    ///     goal's `path`, and — when any running experiment observes a `"scroll"`/`"visible"`
    ///     goal — the shared `/x/goal` beacon endpoint all join `runWorkerFirst`,
    ///     validated via `WorkerRouteClaims.experimentPathProblem(_:)` (which, unlike
    ///     `pathProblem`, permits the bare root `/`) and checked for collisions against
    ///     `routeClaims`/the inbox-capture claim. A running experiment also binds
    ///     `EXPERIMENTS_DB` on the same shared
    ///     `"\(siteName)-social"` database. Defaults to `[]` (no experiments).
    ///   - mcpEnabled: The site's declared `experimental.mcp` flag (#1576) — Worker composition's
    ///     fourth enabler, alongside `hasSocialFeatures`, `inboxCaptureEnabled`, and a running
    ///     experiment: on its own (no active `workers`, no inbox capture, no experiment) it still
    ///     composes a Worker, claims `/mcp` in `runWorkerFirst` via `mcpRouteClaim`, and
    ///     emits the `SOCIAL_KV` binding the site's MCP rate limiter needs.
    ///     Defaults to `false` (inert).
    ///   - issuesProof: The Workers Issues relay domain proof (#2095 slice 5,
    ///     `WorkerIssuesProof.publishedValue`) — a 64-hex hash emitted as the
    ///     `ANGLESITE_ISSUES_PROOF` var, which the template Worker serves at
    ///     `issuesProofRouteClaim`. Emitted only alongside `issuesEnabled` on a composed Worker;
    ///     anything that isn't exactly 64 lowercase hex characters is dropped.
    ///   - issuesEnabled: Whether the composed Worker opts into Cloudflare Workers Issues (#2095,
    ///     `AppSettings.tracksWorkerIssues`) — sets `observability.issues`.
    ///     Only meaningful when a Worker is composed at all; a static-only site
    ///     ignores it. A deploy whose config omits the key turns Issues back *off*,
    ///     so this must be threaded on every deploy rather than set once. Defaults to `false`;
    ///     the local-dev path never passes it.
    ///   - host: Where the endpoints run (#2162). ``Host/staticAssets`` (the default) composes the
    ///     whole Worker; ``Host/emdash`` only the bindings, for `EmDashWorkerConfig` to merge.
    ///   - heldDurableObjectClasses: The classes Cloudflare holds this Worker's objects for (#2081).
    ///     Each stays declared, and the Worker's code with it, after its feature is turned off. One
    ///     that the template's Worker doesn't have is kept only for ``Host/staticAssets`` (#2685).
    /// - Returns: A ``Composition`` carrying the Worker, the resources it was composed with, and the
    ///   effective `runWorkerFirst` route set.
    /// - Throws: ``ConfigError/invalidSiteName(_:)`` if `siteName` fails Cloudflare's lowercase
    ///   rule, ``ConfigError/invalidR2BucketName(_:)`` if a bucket's name fails
    ///   Cloudflare's rule, or ``ConfigError/invalidRouteClaim(path:reason:)`` for a claim
    ///   that never passed `WorkerRouteClaims` validation, or
    ///   ``ConfigError/notComposableOnEmDash(_:)`` for a feature an EmDash site doesn't offer.
    public static func compose(
        siteName: String,
        workers: [WorkerDescriptor],
        routeClaims: [WorkerRouteClaim] = [],
        resources: ProvisionedResources = .init(),
        inboxCaptureEnabled: Bool = false,
        inboxKVNamespaceID: String? = nil,
        inboxForwardEmail: String? = nil,
        siteURL: String? = nil,
        displayName: String? = nil,
        activityPubActorType: String? = nil,
        moderators: [String]? = nil,
        apUsername: String? = nil,
        apIcon: String? = nil,
        alsoKnownAs: [String] = [],
        apProfile: String? = nil,
        apActorSlug: String? = nil,
        apSharedInbox: Bool = false,
        bearerTokensSince: String? = nil,
        mastodonWritesSince: String? = nil,
        apPublished: String? = nil,
        experiments: [DomainConfig.Experiments.Experiment] = [],
        mcpEnabled: Bool = false,
        issuesEnabled: Bool = false,
        issuesProof: String? = nil,
        host: Host = .staticAssets,
        heldDurableObjectClasses: [String] = []
    ) throws -> Composition {
        guard isValidSiteName(siteName) else {
            throw ConfigError.invalidSiteName(siteName)
        }
        if host == .emdash {
            if workers.contains(where: { $0.id == micropubWorkerID }) {
                throw ConfigError.notComposableOnEmDash(micropubWorkerID)
            }
            if experiments.contains(where: { $0.status == "running" }) {
                throw ConfigError.notComposableOnEmDash("experiments")
            }
            if mcpEnabled { throw ConfigError.notComposableOnEmDash("mcp") }
            if inboxCaptureEnabled { throw ConfigError.notComposableOnEmDash("inbox-capture") }
        }
        var patterns: Set<String> = []
        var effectiveClaims = routeClaims
        if inboxCaptureEnabled {
            effectiveClaims.append(inboxCaptureRouteClaim)
        }
        if mcpEnabled {
            effectiveClaims.append(mcpRouteClaim)
        }
        // Full single-claim validation (not just path syntax), so a future caller that skips
        // `WorkerRouteClaims.activeClaims` still can't emit an invalid claim. Cross-
        // claim overlap detection remains `activeClaims`'s job — it needs owner attribution
        // this signature doesn't carry.
        for claim in effectiveClaims {
            do {
                try WorkerRouteClaims.validate(claim, owner: "composition")
            } catch {
                throw ConfigError.invalidRouteClaim(path: claim.path, reason: "\(error)")
            }
        }
        // #1270 slice 3: a running experiment's tested page, its pageview-goal path, and (when a
        // running experiment observes a client-side goal) the shared beacon endpoint all bypass
        // asset-first serving too, so bucketing/goal-recording can never be shadowed by a static
        // file at that path. Draft experiments (not yet started) contribute nothing here — only
        // a "running" status reaches composition (design doc §3/§5); the pre-deploy gate is the
        // one place that validates a draft experiment's own path/goal completeness.
        let runningExperiments = experiments.filter { $0.status == "running" }
        let hasRunningExperiment = !runningExperiments.isEmpty
        var experimentRoutes: [(id: String, path: String)] = []
        for experiment in runningExperiments {
            if let problem = WorkerRouteClaims.experimentPathProblem(experiment.page) {
                throw ConfigError.invalidRouteClaim(
                    path: experiment.page, reason: "experiment \"\(experiment.id)\": \(problem)")
            }
            experimentRoutes.append((id: experiment.id, path: experiment.page))
            if experiment.goal.kind == "pageview", let goalPath = experiment.goal.path {
                if let problem = WorkerRouteClaims.experimentPathProblem(goalPath) {
                    throw ConfigError.invalidRouteClaim(
                        path: goalPath, reason: "experiment \"\(experiment.id)\" goal: \(problem)")
                }
                experimentRoutes.append((id: experiment.id, path: goalPath))
            }
        }
        // The shared client-side goal beacon endpoint (#1270 design doc §4) — one path serves
        // every running experiment's scroll/visibility goal, so it's added at most once.
        let hasClientSideGoal = runningExperiments.contains { $0.goal.kind == "scroll" || $0.goal.kind == "visible" }
        if hasClientSideGoal {
            experimentRoutes.append((id: "*", path: "/x/goal"))
        }
        // An experiment path can't sit on a claimed worker route (design doc §3: "an experiment
        // can't sit on /micropub") — checked against the same effective claim set (catalog routes
        // plus inbox-capture) already validated above.
        for route in experimentRoutes {
            let collides = effectiveClaims.contains { claim in
                claim.path == route.path
                    || (claim.match == .prefix && route.path.hasPrefix(claim.path + "/"))
            }
            if collides {
                throw ConfigError.invalidRouteClaim(
                    path: route.path,
                    reason: "experiment \"\(route.id)\" collides with an existing worker route claim")
            }
        }

        // @dwk/indieauth's binding name is part of its public composition contract (see the
        // AUTH_DB block below) — the one place composition keys off a specific catalog id rather
        // than generic resource flags.
        let hasIndieauth = workers.contains(where: { $0.id == indieauthWorkerID })
        let hasWebmentionReceive = workers.contains(where: { $0.id == webmentionWorkerID })
        let hasMicropub = workers.contains(where: { $0.id == micropubWorkerID })
        let hasActivityPub = workers.contains(where: { $0.id == activitypubWorkerID })
        let hasWebSub = workers.contains(where: { $0.id == websubWorkerID })
        let hasMicrosub = workers.contains(where: { $0.id == microsubWorkerID })
        let hasSolidPod = workers.contains(where: { $0.id == solidPodWorkerID })
        let hasWebdav = workers.contains(where: { $0.id == webdavWorkerID })

        var bindingSet = WorkerBindingSet()
        let socialDatabaseName = resources.d1DatabaseName ?? "\(siteName)-social"
        func recordD1(_ binding: String, migrationsDir: String? = nil) {
            bindingSet.add(binding, .d1(databaseName: socialDatabaseName, id: resources.d1DatabaseID))
            if let migrationsDir { bindingSet.d1MigrationsDirectories[binding] = migrationsDir }
        }
        func recordQueue(_ name: String, producerBinding: String) {
            bindingSet.add(producerBinding, .queue(queueName: name))
            bindingSet.queueConsumers.append(
                .init(queueName: name, maxBatchSize: 10, maxBatchTimeout: 30, maxRetries: 3))
        }

        let hasSocialFeatures = !workers.isEmpty
        // #1270 slice 3: a running experiment is the third enabler of Worker composition,
        // alongside an active catalog worker and inbox capture — a static-only site's first
        // running experiment gets a Worker for exactly its paths and nothing else (design §3).
        var activeClasses: Set<String> = []
        if hasActivityPub { activeClasses.insert("ActivityPubObject") }
        if hasSolidPod || hasWebdav { activeClasses.insert("SolidPodObject") }
        // A Worker that Anglesite took over can hold objects of a class that the template doesn't have
        // (#2685). A static site's publish adds that class to the Worker's code.
        let extraClasses = host == .staticAssets
            ? heldDurableObjectClasses.filter { !durableObjectClasses.contains($0) } : []
        let keptClasses = durableObjectClasses.filter {
            heldDurableObjectClasses.contains($0) && !activeClasses.contains($0)
        } + extraClasses
        let composesWorker = hasSocialFeatures || inboxCaptureEnabled || hasRunningExperiment || mcpEnabled
            || !keptClasses.isEmpty
        // An EmDash Worker's assets are the Cloudflare adapter's, and every social path reaches
        // that Worker: no static file sits at one, so there is nothing to route around.
        if host == .staticAssets, composesWorker {
            patterns = Set(WorkerRouteClaims.runWorkerFirstPatterns(effectiveClaims))
            patterns.formUnion(experimentRoutes.map(\.path))
        }

        if workers.contains(where: { $0.resources.needsD1 }), host == .staticAssets {
            recordD1("DB")
        }

        // The shared per-site D1 database, bound a fifth time under EXPERIMENTS_DB — the binding
        // name and migration file (`worker/migrations/0002_experiments.sql`) are already fixed by
        // slice 1. Unlike DB/AUTH_DB/WEBMENTION_INBOX/MICROPUB_DB, this one carries its own
        // migrations directory so a static-only site with no indieauth worker (and therefore no AUTH_DB
        // migrations-apply call) still gets the experiments schema applied.
        if hasRunningExperiment {
            recordD1("EXPERIMENTS_DB", migrationsDir: socialMigrationsDirectory)
        }

        // Keep the generic DB binding above for the other @dwk packages, while binding the same
        // per-site D1 database under AUTH_DB for authorization codes and issued-token state.
        if hasIndieauth {
            recordD1("AUTH_DB", migrationsDir: socialMigrationsDirectory)
        }

        // Same shared per-site D1 database as DB/AUTH_DB, bound a third time under
        // WEBMENTION_INBOX — @dwk/webmention's createD1Inbox creates its own `webmentions`
        // table on first use, so no separate database or migration is needed here.
        if hasWebmentionReceive {
            recordD1("WEBMENTION_INBOX")
        }

        // Same shared per-site D1 database as DB/AUTH_DB/WEBMENTION_INBOX, bound a fourth time
        // under MICROPUB_DB — @dwk/micropub creates its own tables on first use, so no separate
        // database or migration is needed here (matches the WEBMENTION_INBOX comment above).
        if hasMicropub {
            recordD1("MICROPUB_DB")
        }

        // Cloudflare Queue backing @dwk/webmention's async verify step. Queues are referenced by
        // name (not id), so — like r2BucketName — this falls back to a deterministic
        // `\(siteName)-webmention` placeholder before provisioning assigns the real one.
        if hasWebmentionReceive {
            let queueName = resources.queueName ?? "\(siteName)-webmention"
            recordQueue(queueName, producerBinding: "WEBMENTION_QUEUE")
        }

        // Same shared per-site D1 database, bound under WEBSUB_DB — @dwk/websub's
        // createD1SubscriptionStore creates its own `websub_subscriptions` table on first use,
        // so no separate database or migration is needed here.
        if hasWebSub {
            recordD1("WEBSUB_DB")
        }

        // Dedicated Cloudflare Queue for @dwk/websub's intent verification and per-subscriber
        // delivery fan-out. Deliberately separate from the Webmention queue: the composed
        // Worker's queue() handler dispatches on the queue-name suffix (`-websub`), and each
        // feature's retry traffic stays isolated from the other's.
        if hasWebSub {
            let websubQueueName = resources.websubQueueName ?? "\(siteName)-websub"
            recordQueue(websubQueueName, producerBinding: "WEBSUB_QUEUE")
        }

        // Same shared per-site D1 database, bound under MICROSUB_DB — @dwk/microsub creates its
        // own channels/follows/timeline-item tables on first use, so no separate database or
        // migration is needed here (matches the WEBSUB_DB comment above).
        if hasMicrosub {
            recordD1("MICROSUB_DB")
        }

        // Dedicated Cloudflare Queue for @dwk/microsub's feed-poll fan-out and retries.
        // Deliberately separate from the Webmention/WebSub queues: the composed Worker's
        // queue() handler dispatches on the queue-name suffix (`-microsub`).
        if hasMicrosub {
            let microsubQueueName = resources.microsubQueueName ?? "\(siteName)-microsub"
            recordQueue(microsubQueueName, producerBinding: "MICROSUB_QUEUE")
        }

        // @dwk/microsub's poller runs off the read path on a Cron Trigger, enqueuing one poll job
        // per followed feed (see `createMicrosubPoller` in the package README) — the read path
        // itself only ever serves stored entries.
        // @dwk/microsub's poller (feed-poll fan-out) and @dwk/solid-pod's GC (orphaned R2 blob
        // reclamation) each run off their own Cron Trigger schedule; `worker.ts`'s `scheduled()`
        // dispatches on `controller.cron` to tell them apart, mirroring how `queue()` dispatches
        // on the queue-name suffix.
        var cronSchedules: [String] = []
        // Hourly, because each run sends one message for each followed feed, and a message takes
        // about 3 of the 10,000 Queue operations a day that a Workers Free account has: about 138
        // feeds. Webmention and WebSub share that amount, across all the account's sites.
        if hasMicrosub { cronSchedules.append("0 * * * *") }
        if hasSolidPod { cronSchedules.append("*/5 * * * *") }

        if needsSocialKV(workers: workers, mcpEnabled: mcpEnabled) {
            bindingSet.add("SOCIAL_KV", .kv(id: resources.kvNamespaceID))
        }

        // On an EmDash site, `MEDIA` is EmDash's own bucket, and the pictures share it.
        if host == .staticAssets, needsMediaBucket(
            workers: workers, mastodonWritesSince: mastodonWritesSince, existing: resources.r2BucketName) {
            let bucketName = resources.r2BucketName ?? "\(siteName)-media"
            guard WorkerSiteName.isValidR2BucketName(bucketName) else {
                throw ConfigError.invalidR2BucketName(bucketName)
            }
            bindingSet.add("MEDIA", .r2(bucketName: bucketName))
        }

        // @dwk/solid-pod's own R2 bucket for blob bodies (binding BLOBS) — a distinct bucket
        // from Micropub's MEDIA, since they hold semantically different content. @dwk/webdav
        // reuses this same bucket (its catalog requires solid-pod), so it's gated on either.
        if hasSolidPod || hasWebdav {
            let bucketName = resources.podBlobsR2BucketName ?? "\(siteName)-pod-blobs"
            guard WorkerSiteName.isValidR2BucketName(bucketName) else {
                throw ConfigError.invalidR2BucketName(bucketName)
            }
            bindingSet.add("BLOBS", .r2(bucketName: bucketName))
        }

        if hasActivityPub {
            bindingSet.add("ACTOR", .durableObject(className: "ActivityPubObject"))
            bindingSet.durableObjectClasses.append("ActivityPubObject")
        }

        // @dwk/solid-pod's per-pod Durable Object. @dwk/webdav reuses this same object (its
        // catalog requires solid-pod), so it's gated on either.
        if hasSolidPod || hasWebdav {
            bindingSet.add("POD", .durableObject(className: "SolidPodObject"))
            bindingSet.durableObjectClasses.append("SolidPodObject")
        }
        // Declared with no binding, so the endpoints stay off and the owner's data stays.
        bindingSet.durableObjectClasses += keptClasses

        if inboxCaptureEnabled {
            bindingSet.add("INBOX_KV", .kv(id: inboxKVNamespaceID))
        }

        // #1570: /inbox submissions additionally forward to the owner's email — restricted to a
        // single `destinationAddress` (rather than left open) so the binding can never be used
        // to send anywhere but the owner's own configured address, verified separately via
        // Cloudflare Email Routing. `INBOX_FORWARD_EMAIL` below carries the same address into the
        // Worker as a var, since `EmailMessage`'s `to` must match it exactly at request time
        // (worker.ts's concern, not this function's).
        let hasInboxForwarding = inboxCaptureEnabled
            && (inboxForwardEmail.map(isPlausibleEmailAddress) ?? false)
        if hasInboxForwarding, let inboxForwardEmail {
            bindingSet.add("SEND_EMAIL", .sendEmail(destinationAddress: inboxForwardEmail))
        }

        // SITE_URL: the canonical origin the queue consumers key on — Webmention's verifier
        // scopes accepted targets with it, WebSub's consumer derives its topic URLs from it, and
        // Microsub's poller/queue consumer use it as their `baseUrl`/`me` (none of the three has
        // a request to derive an origin from). The AI catalog (#1661) builds its permanent
        // identifiers from it, so every site with a social feature gets it.
        if hasSocialFeatures, let siteURL, !siteURL.isEmpty, isSafeVarValue(siteURL) {
            bindingSet.add("SITE_URL", .text(siteURL))
        }
        if hasActivityPub, let displayName, !displayName.isEmpty, isSafeVarValue(displayName) {
            bindingSet.add("AP_DISPLAY_NAME", .text(displayName))
        }
        // AP_USERNAME (#1239): the WebFinger-visible handle override — omitted entirely when
        // unset, exactly like AP_DISPLAY_NAME, so the composed Worker falls back to deriving it
        // from the serving hostname.
        if hasActivityPub, let apUsername, !apUsername.isEmpty, isSafeVarValue(apUsername) {
            bindingSet.add("AP_USERNAME", .text(apUsername))
        }
        // AP_ICON (#1771): the actor's avatar — same "only emit when there's something to say"
        // convention; the composed Worker resolves a root-relative path against its own origin.
        if hasActivityPub, let apIcon, !apIcon.isEmpty, isSafeVarValue(apIcon) {
            bindingSet.add("AP_ICON", .text(apIcon))
        }
        // AP_ALSO_KNOWN_AS (#2568): the old accounts this actor may take followers from.
        let oldAccounts = commaJoinableIRIs(alsoKnownAs)
        if hasActivityPub, !oldAccounts.isEmpty {
            bindingSet.add("AP_ALSO_KNOWN_AS", .text(oldAccounts.joined(separator: ",")))
        }
        // AP_PROFILE (#2671): JSON, so unlike the vars above it always has quotes to escape.
        if hasActivityPub, let apProfile, !apProfile.isEmpty, !hasControlCharacter(apProfile) {
            bindingSet.add("AP_PROFILE", .text(apProfile))
        }
        // AP_ACTOR_SLUG and AP_SHARED_INBOX (#2684): the address and the shared inbox of an actor
        // that is older than this Worker.
        if hasActivityPub, let apActorSlug, !apActorSlug.isEmpty, isSafeVarValue(apActorSlug) {
            bindingSet.add("AP_ACTOR_SLUG", .text(apActorSlug))
        }
        if hasActivityPub, apSharedInbox {
            bindingSet.add("AP_SHARED_INBOX", .text("true"))
        }
        // MASTODON_API (#2687): every binding of the API is there for another feature too, so only
        // this tells the Worker that the owner turned it on.
        if hasActivityPub, workers.contains(where: { $0.id == mastodonApiWorkerID }) {
            bindingSet.add("MASTODON_API", .text("true"))
            if let mastodonWritesSince, isSafeVarValue(mastodonWritesSince) {
                bindingSet.add(MastodonAppAccess.configKey, .text(mastodonWritesSince))
            }
        }
        // ATPROTO_SIGN_IN (#1237): on only with the private posts that it opens.
        if hasMicropub, hasIndieauth, workers.contains(where: { $0.id == atprotoSignInWorkerID }) {
            bindingSet.add("ATPROTO_SIGN_IN", .text("true"))
        }
        if hasActivityPub, let apPublished, !apPublished.isEmpty, isSafeVarValue(apPublished) {
            bindingSet.add(ActivityPubActor.publishedKey, .text(apPublished))
        }
        // INDIEAUTH_BEARER_TOKENS_SINCE (#2686): the owner lets in apps that can't make a bound token.
        if hasMicropub || hasMicrosub, let bearerTokensSince, isSafeVarValue(bearerTokensSince) {
            bindingSet.add(PostingAppAccess.configKey, .text(bearerTokensSince))
        }
        // Group actor config (V-5.1b, #907, design doc §4.1 D3): only "Group" ever emits a var —
        // an ordinary Person actor (the overwhelming common case) leaves both vars out entirely,
        // matching AP_DISPLAY_NAME's "only emit when there's something to say" convention.
        if hasActivityPub, activityPubActorType == "Group" {
            bindingSet.add("AP_ACTOR_TYPE", .text("Group"))
            let safeModerators = commaJoinableIRIs(moderators ?? [])
            if !safeModerators.isEmpty {
                bindingSet.add("AP_MODERATORS", .text(safeModerators.joined(separator: ",")))
            }
        }
        // INBOX_FORWARD_EMAIL (#1570): the same address as the `SEND_EMAIL` binding's
        // `destinationAddress` above, threaded as a var too because `EmailMessage`'s `to`
        // argument is a runtime value the Worker must supply itself — the binding only *authorizes*
        // sending to this one address, it doesn't supply the recipient implicitly.
        if hasInboxForwarding, let inboxForwardEmail {
            bindingSet.add("INBOX_FORWARD_EMAIL", .text(inboxForwardEmail))
        }
        if issuesEnabled, composesWorker, let issuesProof, isIssuesProof(issuesProof) {
            bindingSet.add("ANGLESITE_ISSUES_PROOF", .text(issuesProof))
        }


        var staticSiteWorker: CloudflareConfigScript.Worker?
        if host == .staticAssets {
            // `bindings` leaves ASSETS out, because an EmDash Worker gets it from the adapter.
            let assets = WorkerBindingSet(env: composesWorker ? [.init(name: "ASSETS", binding: .assets)] : [])
            let entrypoint = extraClasses.isEmpty
                ? CloudflareConfigFile.staticSiteEntrypoint : CloudflareConfigFile.keptClassesEntrypoint
            staticSiteWorker = CloudflareConfigScript.Worker(
                name: siteName, compatibilityDate: compatibilityDate, compatibilityFlags: compatibilityFlags,
                entrypoint: composesWorker ? entrypoint : nil,
                workerFirstRoutes: patterns.sorted(),
                observability: composesWorker ? .init(recordsEveryRequest: true, issuesEnabled: issuesEnabled) : nil,
                cacheEnabled: nil, cronSchedules: cronSchedules, bindings: assets.merged(with: bindingSet))
        }
        return Composition(
            resources: resources,
            effectiveRoutes: patterns.sorted(),
            cronSchedules: cronSchedules,
            bindings: bindingSet,
            staticSiteWorker: staticSiteWorker)
    }

    /// Cloudflare's rule for a Worker's name (see ``WorkerSiteName/isValidWorkerName(_:)``) —
    /// lowercase is required (#1750). `WorkerNameRename` and `UntitledSitePropagation` gate on the
    /// same predicate so a name that would fail here never reaches `.site-config` either.
    static func isValidSiteName(_ siteName: String) -> Bool {
        WorkerSiteName.isValidWorkerName(siteName)
    }

    /// Whether `value` can be a var as it is: no double quote, backslash or control character,
    /// which none of these vars has a use for. `siteURL` is sourced from `.site-config`, which lives in
    /// the site's git-tracked `Source/` — externally clonable/editable content (CLAUDE.md's "Git
    /// is the source of truth"), so it must be treated the same as any other untrusted input.
    static func isSafeVarValue(_ value: String) -> Bool {
        !value.contains("\"") && !value.contains("\\")
            && !hasControlCharacter(value)
    }

    /// Whether `value` holds a control character, which no value here has a use for.
    private static func hasControlCharacter(_ value: String) -> Bool {
        value.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
    }

    /// The entries of `iris` that can go into a comma-joined var (a var has no list type). An IRI containing a literal comma — legal in a URL path/query per RFC 3986 — would
    /// silently collide with the delimiter and split into bogus entries downstream (`worker.ts`
    /// splits on `,`). Excluded entirely here, same as any other unsafe entry, rather than
    /// corrupting the join.
    private static func commaJoinableIRIs(_ iris: [String]) -> [String] {
        iris.filter { !$0.isEmpty && !$0.contains(",") && isSafeVarValue($0) }
    }

    /// A light plausibility check for `inboxForwardEmail` — not RFC 5322 validation (nothing
    /// else in this file validates `.site-config`-sourced strings that deeply either, see
    /// `resolveActivityPubUsername`'s doc comment for the precedent), just enough to keep an
    /// obviously-wrong value out of the generated configuration: non-empty, contains
    /// exactly one `@` with content on both sides, no whitespace, and safe to interpolate per
    /// `isSafeVarValue`. An implausible value degrades to omitting both the
    /// `SEND_EMAIL` binding and `INBOX_FORWARD_EMAIL` var, same as `nil`.
    static func isPlausibleEmailAddress(_ value: String) -> Bool {
        guard isSafeVarValue(value), !value.contains(where: \.isWhitespace) else { return false }
        let parts = value.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && !parts[0].isEmpty && !parts[1].isEmpty
    }
}
