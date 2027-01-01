import Foundation

/// The deploy-orchestration business logic that used to live inside `DeployModel.runDeploy` — an
/// app-target `@MainActor` view model that can't be exercised by `swift test` on CI (only hosted
/// `xcodebuild test` can run it, and no CI lane does that; see this repo's
/// CLAUDE.md build notes). #825 pulls the pieces that are pure orchestration — no SwiftUI, no
/// observable state — out into this plain `AnglesiteCore` namespace so they get real
/// `AnglesiteCoreTests` coverage, mirroring how `TokenOnboarding` was extracted for the same reason.
///
/// `DeployModel` still owns: presenting the token/rename/blocked sheets, the log-line subscription
/// that drives the streaming drawer, phase transitions, and the failure-summary generation —
/// all of that is genuinely UI-state-shaped and stays app-side. The container-control threading
/// from #823 (`ContainerControlProvider`, resolved lazily at the moment a deploy actually runs)
/// also stays exactly where it is: this type has no opinion about how a deploy step gets executed,
/// only about the worker-composition inputs and the deploy-adjacent effects around it.
/// ``PublishSequence`` has the order of the steps, and uses the pieces here.
public enum DeployCoordinator {
    /// The effective active worker set for a deploy, plus the diff against the last-deployed
    /// baseline and the resolved `[WorkerDescriptor]`s `SocialWorkerProvisionCommand.provision`
    /// takes directly now that composition is descriptor-driven (#708).
    public struct WorkerActivationPlan: Sendable, Equatable {
        /// The worker ids that will actually deploy — explicit user activations plus
        /// content-triggered ones, per `WorkerActivation.effectiveActiveIDs`. The other three
        /// fields are all derived from this set; it's carried alongside them because it also
        /// becomes the *next* deploy's `lastDeployedWorkerIDs` baseline on success.
        public let effectiveActiveIDs: Set<String>
        /// Ids present in the previous deploy's baseline but not in `effectiveActiveIDs` — the
        /// caller decides whether/how to surface this (`PublishSequence` logs it to the debug pane).
        public let removedIDs: Set<String>
        /// `effectiveActiveIDs` resolved against `catalog`, sorted by id — what
        /// `WorkerComposition.compose` and `SocialWorkerProvisionCommand.provision`
        /// need (#708).
        public let workers: [WorkerDescriptor]
        /// Active ids `workers` couldn't resolve against the catalog — the caller decides whether
        /// to surface `WorkerActivation.missingDescriptorWarning` for this (`PublishSequence` logs it
        /// to the debug pane).
        public let unresolvedIDs: Set<String>
        /// Where the settings-activated ids in `effectiveActiveIDs` were resolved from (#1172) —
        /// the caller decides whether to surface `activeWorkerIDsFallbackNotice` for this, the
        /// same way it already does for `unresolvedIDs`.
        public let activeWorkerIDsSource: ActiveWorkerIDsSource

        /// Memberwise initializer — plans are normally produced by
        /// ``DeployCoordinator/planWorkerActivation(siteID:siteDirectory:settings:catalog:contentGraph:)``;
        /// this exists so tests can construct one directly.
        public init(
            effectiveActiveIDs: Set<String>, removedIDs: Set<String>,
            workers: [WorkerDescriptor], unresolvedIDs: Set<String>,
            activeWorkerIDsSource: ActiveWorkerIDsSource = .declared
        ) {
            self.effectiveActiveIDs = effectiveActiveIDs
            self.removedIDs = removedIDs
            self.workers = workers
            self.unresolvedIDs = unresolvedIDs
            self.activeWorkerIDsSource = activeWorkerIDsSource
        }
    }

    /// Where `resolveActiveWorkerIDs` sourced the settings-activated worker-id set from (#1172).
    public enum ActiveWorkerIDsSource: Sendable, Equatable {
        /// `Source/anglesite.json`'s `workers.active` declaration — current and trusted.
        case declared
        /// `Config/settings.plist`'s `activeWorkerIDs` — used because the declaration couldn't be
        /// trusted, per `reason`.
        case configFallback(reason: FallbackReason)

        public enum FallbackReason: Sendable, Equatable {
            /// `anglesite.json` exists but isn't valid JSON matching the schema.
            case unparsable
            /// `anglesite.json` is absent, or exists with no `workers.active` declared yet.
            case notDeclared
            /// `workers.active` is declared, but `Config/`'s current `activeWorkerIDs` no longer
            /// matches the snapshot recorded at the last successful sync — either the write-through
            /// failed partway, or something wrote `Config/` directly without going through it.
            case staleRelativeToConfig
        }
    }

    /// Resolves the settings-activated worker-id set for a deploy (#1172): prefers
    /// `Source/anglesite.json`'s `workers.active` declaration, falling back to `Config/`'s
    /// `activeWorkerIDs` whenever the declaration can't be trusted — absent, unparsable, or stale
    /// relative to `Config/`'s live state (owner decision: never fail or silently deploy a reduced
    /// worker set just because the migration hasn't caught up yet; see the timing investigation doc
    /// `docs/superpowers/specs/2026-07-31-worker-activation-timing-investigation.md` §7).
    ///
    /// "Stale" is a value comparison against `settings.activeWorkerIDsMigratedToAnglesiteJSON`, not
    /// a file-mtime one — `anglesite.json` also holds `domain`/`dns`/`edge`/`email` sections that
    /// change far more often than `workers.active`, so the whole-file mtime is a poor staleness
    /// proxy (see the investigation doc §5). This also self-heals: the next successful
    /// `setWorkers` call brings the recorded snapshot back in sync.
    public static func resolveActiveWorkerIDs(
        settings: SiteSettings, sourceDirectory: URL
    ) -> (ids: [String]?, source: ActiveWorkerIDsSource) {
        let domainConfig: DomainConfig
        do {
            domainConfig = try DomainConfigStore(sourceDirectory: sourceDirectory).load()
        } catch {
            return (settings.activeWorkerIDs, .configFallback(reason: .unparsable))
        }
        guard let declared = domainConfig.workers?.active else {
            return (settings.activeWorkerIDs, .configFallback(reason: .notDeclared))
        }
        guard settings.activeWorkerIDsMigratedToAnglesiteJSON == settings.activeWorkerIDs else {
            return (settings.activeWorkerIDs, .configFallback(reason: .staleRelativeToConfig))
        }
        return (declared, .declared)
    }

    /// The shared debug-pane notice text for a `configFallback` `ActiveWorkerIDsSource`, so the
    /// wording can't drift between `DeployModel.swift` and `SiteOperations.swift` — mirrors
    /// `WorkerActivation.missingDescriptorWarning`'s shared-text idiom (#708 review feedback).
    /// `nil` when `source` is `.declared` — nothing to report.
    public static func activeWorkerIDsFallbackNotice(source: ActiveWorkerIDsSource) -> String? {
        guard case .configFallback(let reason) = source else { return nil }
        let why: String
        switch reason {
        case .unparsable: why = "anglesite.json couldn't be parsed"
        case .notDeclared: why = "anglesite.json has no declared worker activation yet"
        case .staleRelativeToConfig: why = "anglesite.json's declared worker activation is behind Config/'s"
        }
        return "using Config/'s worker activation (\(why))"
    }

    /// The full active-worker-id set after applying one Settings-tab toggle (#1172 review
    /// follow-up), for `setWorkers` to write through unconditionally.
    ///
    /// Toggles from the *resolved* set (`resolveActiveWorkerIDs`), not `settings.activeWorkerIDs`
    /// directly: `resolveActiveWorkerIDs` trusts a hand-edited `anglesite.json` declaration
    /// whenever `Config/` hasn't drifted since the last sync, and `setWorkers`
    /// overwrites `workers.active` wholesale with whatever it's given — so toggling from
    /// `Config/`'s raw (narrower) value would silently drop any hand-added id the declaration was
    /// trusted to deploy on the very next toggle. Deliberately NOT a union of the two sets: a
    /// union can only add ids, so it would make deactivating an already-declared worker
    /// impossible — every toggle-off would be immediately re-added by the id still sitting in the
    /// declaration. Resolving to one base set and applying exactly one add/remove on top of it is
    /// what makes both directions (a hand-added id survives; an explicit deactivation sticks) work
    /// simultaneously.
    public static func toggledActiveWorkerIDs(
        workerID: String, isOn: Bool, settings: SiteSettings, sourceDirectory: URL
    ) -> [String] {
        let (resolved, _) = resolveActiveWorkerIDs(settings: settings, sourceDirectory: sourceDirectory)
        var ids = Set(resolved ?? [])
        if isOn { ids.insert(workerID) } else { ids.remove(workerID) }
        return ids.sorted()
    }

    /// Turns settings-activated workers on or off for a site (#1172): in `Config/settings.plist`'s
    /// `activeWorkerIDs`, and in `Source/anglesite.json`'s `workers.active` declaration.
    ///
    /// All of it is one ``SiteConfigStore/update(in:fileManager:_:)``: the read of what is on now,
    /// the declaration, and the snapshot that tells ``resolveActiveWorkerIDs(settings:sourceDirectory:)``
    /// that the two agree. Another switch, or a publish that reads the settings, never sees one
    /// without the others.
    ///
    /// The declaration is best-effort, like every other write to `anglesite.json`
    /// (`CustomDomainAttachCommand`, `HardenExecutor`, `EmailSetupExecutor`). When it can't be
    /// written, the snapshot is cleared, so `Config/` decides until the next call that works.
    ///
    /// - Parameters:
    ///   - workerIDs: The workers to change.
    ///   - isOn: Whether to turn them on or off.
    ///   - configDirectory: The site's `Config/` directory.
    ///   - sourceDirectory: The site's `Source/` directory.
    /// - Returns: The settings as saved.
    /// - Throws: What ``SiteConfigStore/update(in:fileManager:_:)`` throws when the settings can't be
    ///   saved. The workers are then as they were before.
    @discardableResult
    public static func setWorkers(
        _ workerIDs: [String], isOn: Bool, configDirectory: URL, sourceDirectory: URL
    ) async throws -> SiteSettings {
        func declare(_ ids: [String]) -> Bool {
            DomainConfigStore.update(sourceDirectory: sourceDirectory) { $0.workers = .init(active: ids) }
        }
        var declaredBefore: [String]?
        do {
            return try SiteConfigStore.update(in: configDirectory) { settings in
                let before = resolveActiveWorkerIDs(settings: settings, sourceDirectory: sourceDirectory).ids ?? []
                for id in workerIDs {
                    settings.activeWorkerIDs = toggledActiveWorkerIDs(
                        workerID: id, isOn: isOn, settings: settings, sourceDirectory: sourceDirectory)
                }
                let active = settings.activeWorkerIDs ?? []
                if declare(active) {
                    declaredBefore = before
                    settings.activeWorkerIDsMigratedToAnglesiteJSON = active
                } else {
                    settings.activeWorkerIDsMigratedToAnglesiteJSON = nil
                }
            }
        } catch {
            if let declaredBefore { _ = declare(declaredBefore) }
            throw error
        }
    }

    /// Builds a `SiteGraphExplorerSnapshot` for `siteID` only when `contentGraph` has actually
    /// been populated for it (a headless/never-opened site contributes nothing there, matching
    /// `ImpactAnalysis`'s "never invents, may under-report" bias — see `WorkerActivation`'s own
    /// doc comment), then computes the effective active worker-id set and its diff against
    /// `settings.lastDeployedWorkerIDs` (#709 design §4-5). These two steps are combined here
    /// because the snapshot only exists to feed `WorkerActivation.effectiveActiveIDs` — no other
    /// caller needs it standalone.
    public static func planWorkerActivation(
        siteID: String,
        siteDirectory: URL,
        settings: SiteSettings,
        catalog: [WorkerDescriptor],
        contentGraph: SiteContentGraph
    ) async -> WorkerActivationPlan {
        let snapshot: SiteGraphExplorerSnapshot?
        if await contentGraph.isPopulated(siteID: siteID) {
            snapshot = SiteGraphExplorer.build(
                projectRoot: siteDirectory,
                siteID: siteID,
                pages: await contentGraph.pages(for: siteID),
                posts: await contentGraph.posts(for: siteID),
                images: await contentGraph.images(for: siteID)
            )
        } else {
            snapshot = nil
        }
        let (resolvedActiveWorkerIDs, activeWorkerIDsSource) = resolveActiveWorkerIDs(
            settings: settings, sourceDirectory: siteDirectory
        )
        var effectiveSettings = settings
        effectiveSettings.activeWorkerIDs = resolvedActiveWorkerIDs
        let effectiveActiveIDs = WorkerActivation.effectiveActiveIDs(settings: effectiveSettings, catalog: catalog, graph: snapshot)
        let removedIDs = WorkerActivation.removedIDs(previous: Set(settings.lastDeployedWorkerIDs ?? []), next: effectiveActiveIDs)
        let workers = WorkerActivation.activeDescriptors(catalog: catalog, activeIDs: effectiveActiveIDs)
        let unresolvedIDs = WorkerActivation.unresolvedActiveIDs(activeIDs: effectiveActiveIDs, resolved: workers)
        return WorkerActivationPlan(
            effectiveActiveIDs: effectiveActiveIDs, removedIDs: removedIDs,
            workers: workers, unresolvedIDs: unresolvedIDs,
            activeWorkerIDsSource: activeWorkerIDsSource
        )
    }

    /// The `/.well-known/` routes that the Worker of the site's last publish serves, for the collision
    /// check of a build that is published with that Worker's settings (#2483). A publish of the
    /// site's current work uses the workers that are active now instead
    /// (``planWorkerActivation(siteID:siteDirectory:settings:catalog:contentGraph:)``).
    ///
    /// - Throws: ``WorkerRouteClaims/ValidationError`` when two of those workers claim the same route.
    public static func publishedWellKnownClaims(
        settings: SiteSettings, catalog: [WorkerDescriptor], issuesEnabled: Bool
    ) throws -> [WorkerRouteClaims.OwnedClaim] {
        let ids = Set(settings.lastDeployedWorkerIDs ?? [])
        let workers = WorkerActivation.activeDescriptors(catalog: catalog, activeIDs: ids)
        let claims = WorkerComposition.withIssuesProofClaim(
            WorkerComposition.withCatalogClaims(
                try WorkerRouteClaims.activeClaims(catalog: catalog, activeIDs: ids), workers: workers),
            workers: workers, enabled: issuesEnabled)
        return WorkerRouteClaims.wellKnownClaims(claims)
    }

    /// The `LogCenter` source tags whose lines feed the Deploy drawer's visible/copyable log
    /// (`DeployModel.logLines`, filtered from the shared subscription by `sources.contains`).
    /// Must list every source a deploy-time subprocess can log under, or its output is silently
    /// dropped from the debug pane — a `LogCenter.append` call still happens, it just never
    /// reaches this filtered view, which reads as "nothing was logged" (CLAUDE.md's "every
    /// spawned subprocess streams stdout+stderr into the debug pane" rule, violated by omission
    /// rather than a missing `append` call). `"worker-provision:<siteID>"` is
    /// `SocialWorkerProvisionCommand.provision`'s own `source` local — distinct from
    /// `DeployCommand`'s `"deploy:<siteID>"` family — tagging every `cf` call it makes (D1/KV/
    /// R2/Queue create, `d1 migrations apply`, ActivityPub secret pushes). Before this was added
    /// here, a D1/KV/R2/Queue provisioning failure's real `cf` output never appeared in the
    /// drawer even though the executor already streams it into
    /// `LogCenter` correctly — only unrelated `"deploy:<siteID>"`-tagged lines (e.g. the
    /// conformance advisory) were visible. `"emdash-provision:<siteID>"` is the same for an EmDash
    /// site (`EmDashDeployTarget`).
    public static func deployLogSources(siteID: String) -> Set<String> {
        Set(["deploy:\(siteID)", "deploy:\(siteID):build"] + setupLogSources(siteID: siteID))
    }

    /// The sources of ``deployLogSources(siteID:)`` for the setup on Cloudflare. Their names don't start
    /// with the deploy's, so a step of the deploy names them (`LogCenter.step`).
    static func setupLogSources(siteID: String) -> [String] {
        ["worker-provision:\(siteID)", "emdash-provision:\(siteID)"]
    }

    /// Worker-name resolution precedence (#740): prefer the site's already-established Worker name
    /// (`.site-config`'s `CF_PROJECT_NAME`, set when the site is made, by its first publish or by a
    /// worker-name-conflict rename) over re-deriving one from the site's display name. Falling back
    /// to re-derivation on every deploy would silently regenerate `cloudflare.config.ts` under the
    /// original (still-taken) name basis after a rename-and-retry, defeating the rename. Only a
    /// genuinely first-ever deploy (no candidate name recorded yet) falls through to the derived
    /// slug of `siteName ?? siteID` — via ``WorkerSiteName/derive(from:)``, the same derivation the
    /// local `cf dev` path runs the site id through (#1750), so a stock UUID never reaches
    /// Cloudflare in its raw uppercase form on either path.
    public static func resolveWorkerSiteName(siteDirectory: URL, siteID: String, siteName: String?) -> String {
        let existingConfig = (try? WebsiteAnalyticsAsset.loadConfig(siteDirectory: siteDirectory)) ?? ""
        return SiteConfigFile.value(forKey: "CF_PROJECT_NAME", in: existingConfig)
            ?? WorkerSiteName.derive(from: siteName ?? siteID)
    }

    /// Whether this site is a hosted community (V-5.1b, #907) — read from `.site-config`'s
    /// `SITE_TYPE`, the same key `SiteScaffolder.appendSiteConfig` writes from
    /// `NewSiteDraft.siteType` at creation time. There's no `SiteSettings` field for site kind
    /// (`SiteType` is a creation-time-only concept), so this is the one read-through-the-file
    /// check the deploy path needs to decide whether to compose a Group actor.
    public static func resolveIsHostedCommunity(siteDirectory: URL) -> Bool {
        let existingConfig = (try? WebsiteAnalyticsAsset.loadConfig(siteDirectory: siteDirectory)) ?? ""
        return SiteConfigFile.value(forKey: "SITE_TYPE", in: existingConfig) == SiteType.community.rawValue
    }

    /// The site's currently-declared running experiment(s) (`Source/anglesite.json`'s
    /// `experiments.active`, filtered to `status == "running"` — #1270 slice 3). Threaded into
    /// `SocialWorkerProvisionCommand.provision`/`WorkerComposition.compose` so a
    /// static-only site's first running experiment provisions the shared `{siteName}-social` D1
    /// database and composes a Worker for exactly its paths on the very next ordinary deploy —
    /// mirrors `resolveIsHostedCommunity`'s "read the declared config, default to the inert case
    /// on any failure" shape.
    public static func resolveRunningExperiments(sourceDirectory: URL) -> [DomainConfig.Experiments.Experiment] {
        let domainConfig = (try? DomainConfigStore(sourceDirectory: sourceDirectory).load()) ?? DomainConfig()
        return (domainConfig.experiments?.active ?? []).filter { $0.status == "running" }
    }

    /// Whether `Source/anglesite.json` declares `experimental.mcp: true` (#1576) — a fourth,
    /// independent enabler of Worker composition alongside an active catalog worker, inbox
    /// capture, and a running experiment (see `WorkerComposition.compose`'s
    /// `composesWorker`). Mirrors `resolveRunningExperiments`'s "read the declared config,
    /// default to the inert case on any failure" shape.
    public static func resolveMCPEnabled(sourceDirectory: URL) -> Bool {
        let domainConfig = (try? DomainConfigStore(sourceDirectory: sourceDirectory).load()) ?? DomainConfig()
        return domainConfig.experimental?.mcp ?? false
    }

    /// The owner's email address (#1570) for `WorkerComposition`'s `inboxForwardEmail` —
    /// `Source/anglesite.json`'s `email.inboxForwardAddress`, a dedicated field
    /// `PlistEditorModel.saveInboxForwardEmail` writes from the Workers tab's Inbox Capture
    /// section, deliberately distinct from `email.dmarcReportEmail` (see that field's doc
    /// comment for why reusing it would be a silent behavior change). `nil` until the owner
    /// explicitly opts in, mirroring `resolveRunningExperiments`'s "read the declared config,
    /// default to the inert case on any failure" shape — `WorkerComposition.compose`
    /// then omits the `[[send_email]]` binding entirely and `/inbox` capture stays KV/git-only.
    public static func resolveInboxForwardEmail(sourceDirectory: URL) -> String? {
        let domainConfig = (try? DomainConfigStore(sourceDirectory: sourceDirectory).load()) ?? DomainConfig()
        let email = domainConfig.email?.inboxForwardAddress?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (email?.isEmpty ?? true) ? nil : email
    }

    /// The site's best-known public URL for `WorkerComposition`'s `SITE_URL` var (#359) — the
    /// address the composed Worker uses for its own outbound requests, e.g. `CommunityMembershipClient`'s
    /// ActivityPub actor ID and outbox (#1085) — and for every app surface that shows or fetches
    /// the live site.
    ///
    /// The published address (``SiteAddress/published(in:)``) wins: the custom domain once it's
    /// confirmed attached, else the host the last deploy recorded. A `DOMAIN`/`SITE_DOMAIN` that
    /// isn't confirmed is never trusted over a known-working host, which would silently break
    /// federation until the domain resolves. It's used only as a last resort, before any deploy
    /// has ever recorded an address — the best guess available at that point. `nil` before any
    /// deploy has ever run and no custom domain is configured — the composed Worker degrades
    /// gracefully without it (worker.ts's queue consumer no-ops).
    public static func resolveSiteURL(siteDirectory: URL) -> String? {
        let config = (try? WebsiteAnalyticsAsset.loadConfig(siteDirectory: siteDirectory)) ?? ""
        if let address = SiteAddress.published(in: config) {
            return address
        }
        if let domain = WebsiteAnalyticsAsset.configValue("DOMAIN", in: config)
            ?? WebsiteAnalyticsAsset.configValue("SITE_DOMAIN", in: config) {
            let trimmed = domain.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : "https://\(trimmed)"
        }
        return nil
    }

    /// The site's ActivityPub handle override (`.site-config`'s `AP_USERNAME`, #1239, design doc
    /// `2026-08-04-fediverse-handle-design.md`) — git-visible, unlike `SiteSettings.displayName`,
    /// so the owner (or a hand edit outside the app) is the source of truth. `nil` when unset;
    /// `WorkerComposition.compose` then omits the `AP_USERNAME` var entirely and the
    /// composed Worker derives the handle from the serving hostname (`worker.ts`'s concern, not
    /// this function's). Read-through, unvalidated: a syntactically invalid value is threaded
    /// into the Worker config as-is and degrades to the hostname default at *request* time
    /// (`worker.ts`'s `resolvePreferredUsername`) — the same defense-in-depth posture
    /// `resolveSiteURL` and every other hand-editable `.site-config` value already follows here.
    public static func resolveActivityPubUsername(siteDirectory: URL) -> String? {
        let config = (try? WebsiteAnalyticsAsset.loadConfig(siteDirectory: siteDirectory)) ?? ""
        guard let value = WebsiteAnalyticsAsset.configValue("AP_USERNAME", in: config) else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// The ActivityPub actor's avatar for `WorkerComposition`'s `AP_ICON` var (#1771):
    /// `.site-config`'s `AP_ICON` when set — git-visible and hand-editable, exactly like
    /// `AP_USERNAME`; an absolute `http(s)` URL or a root-relative path — else
    /// `/apple-touch-icon.png` whenever the site's `public/` actually ships one. The template
    /// always does, and Settings ▸ Website Icon (`WebsiteIconInstaller`, #1525) overwrites that
    /// exact file in place, so the federated avatar tracks the owner's chosen icon with no extra
    /// setting to discover. `nil` only when neither exists; `WorkerComposition.compose`
    /// then omits the var and every platform shows its placeholder avatar. The default requires a
    /// non-empty file, not just an existing path — a 0-byte `apple-touch-icon.png` (an interrupted
    /// icon install) would otherwise advertise an avatar every peer fetches and fails to render; a
    /// corrupt-but-non-empty file is not detected here (this module has no image decoder and is
    /// portable). The override is read-through, unvalidated, same as
    /// ``DeployCoordinator/resolveActivityPubUsername(siteDirectory:)``: the root-relative default
    /// is resolved against the serving origin, and an unusable override (non-`http(s)`,
    /// unparseable) is dropped, at *request* time (`worker.ts`'s `resolveApIcon`).
    public static func resolveActivityPubIcon(siteDirectory: URL, fileManager: FileManager = .default) -> String? {
        let config = (try? WebsiteAnalyticsAsset.loadConfig(siteDirectory: siteDirectory, fileManager: fileManager)) ?? ""
        if let value = WebsiteAnalyticsAsset.configValue("AP_ICON", in: config) {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        let appleTouchIcon = siteDirectory
            .appendingPathComponent(WebsiteIconAsset.publicDirectoryRelativePath, isDirectory: true)
            .appendingPathComponent(WebsiteIconAsset.appleTouchIconName)
        let size = (try? fileManager.attributesOfItem(atPath: appleTouchIcon.path)[.size] as? NSNumber)?.intValue ?? 0
        return size > 0 ? "/\(WebsiteIconAsset.appleTouchIconName)" : nil
    }

    /// RFC 7565 `acct:` userpart ∩ Mastodon remote-username grammar (#1239, design doc
    /// §"Owner-chosen username") — the same rule `worker.ts`'s `isValidApUsername` re-checks at
    /// request time. Exposed here so the app's handle-entry field (Workers tab / first-deploy
    /// confirmation) can validate at entry, per the design doc, without duplicating the regex.
    public static func isValidActivityPubUsername(_ value: String) -> Bool {
        guard let regex = try? Regex("^[a-zA-Z0-9_]([a-zA-Z0-9_.-]*[a-zA-Z0-9_])?$") else { return false }
        return value.wholeMatch(of: regex) != nil
    }

    /// The default ActivityPub handle: the site's best-known serving hostname
    /// (``DeployCoordinator/resolveSiteURL(siteDirectory:)``) with a leading `www.` stripped —
    /// mirrors `worker.ts`'s `defaultApUsername` exactly, so the app's pre-filled handle field
    /// and rename-detection agree with what the composed Worker will actually serve. `nil`
    /// before any deploy has ever run and no custom domain is configured, same as
    /// ``DeployCoordinator/resolveSiteURL(siteDirectory:)``.
    public static func defaultActivityPubUsername(siteDirectory: URL) -> String? {
        guard let siteURL = resolveSiteURL(siteDirectory: siteDirectory), let host = WebAddress(siteURL)?.host else {
            return nil
        }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// The ActivityPub handle the composed Worker will actually serve for this site right now:
    /// ``DeployCoordinator/resolveActivityPubUsername(siteDirectory:)``'s override when set *and*
    /// syntactically valid, else ``DeployCoordinator/defaultActivityPubUsername(siteDirectory:)``
    /// — mirrors `worker.ts`'s `resolvePreferredUsername` exactly
    /// (including falling back on an invalid override and lowercasing a valid one — the grammar
    /// is case-insensitive, but WebFinger's local-part lookup is exact-match case-sensitive per
    /// RFC 7565, so a mixed-case override would otherwise only resolve at that exact casing), so
    /// the app's handle field default and rename-detection compare apples to apples with what a
    /// peer would actually see after the next deploy. `nil` only when neither a usable override
    /// nor a resolvable site URL exists yet (a site that has never deployed).
    public static func resolveEffectiveActivityPubUsername(siteDirectory: URL) -> String? {
        let fallback = defaultActivityPubUsername(siteDirectory: siteDirectory)
        guard let override = resolveActivityPubUsername(siteDirectory: siteDirectory),
            isValidActivityPubUsername(override)
        else {
            return fallback
        }
        return override.lowercased()
    }

    /// Whether this site's ActivityPub actor has already federated — the design doc's "lock
    /// signal" (#1239): a non-empty followers collection or a non-empty outbox ledger. Advisory
    /// only, like every other check derived from `Source/`'s hand-editable state (see CLAUDE.md
    /// "Git is the source of truth") —
    /// ``DeployCoordinator/activityPubHandleRenameNeedsConfirmation(lastDeployedUsername:resolvedUsername:isLocked:acknowledgedUsername:)``
    /// is the consumer, not an enforcement gate.
    ///
    /// `actorURL` is the site's actor. It is optional so the local, always-available outbox-ledger
    /// check still runs (and can still report `true`) even when the caller has no resolvable site URL yet — a caller
    /// with `lastDeployedAPUsername` set (the only way this function's result reaches the rename
    /// check at all) has necessarily deployed successfully before, so a `nil`/unparseable URL at
    /// *this* moment is a transient config gap, not evidence the actor never federated; treating
    /// it as an automatic "not locked" would silently skip the one signal (a populated ledger)
    /// that doesn't need a network round trip to answer. The network-only followers check is
    /// still best-effort: skipped entirely without a URL, and a transport failure reads as "not
    /// locked" rather than blocking the deploy flow on it.
    public static func isActivityPubHandleLocked(actorURL: URL?, configDirectory: URL) async -> Bool {
        let ledger = ActivityPubOutboxLedger.load(from: configDirectory) ?? ActivityPubOutboxLedger()
        if !ledger.entries.isEmpty { return true }
        guard let actorURL, let followers = try? await ActivityPubFollowersClient(actorURL: actorURL).collection() else {
            return false
        }
        return followers.totalItems > 0
    }

    /// Whether this deploy's resolved ActivityPub handle differs from the last-deployed baseline
    /// AND the actor has already federated (#1239, design doc §"Owner-chosen username" — the
    /// lock signal from ``DeployCoordinator/isActivityPubHandleLocked(actorURL:configDirectory:)``).
    /// A pre-federation handle change, or a first-ever deploy (`lastDeployedUsername` still
    /// `nil`), never triggers this — only a change that would actually strand existing followers
    /// does. `acknowledgedUsername` is the specific handle the owner already confirmed switching
    /// to (`DeployModel`'s "switch to `@new@…`" retry) — once set to exactly `resolvedUsername`,
    /// that one handle stops re-prompting, but a *different* subsequent change still does. Pure
    /// so it unit-tests without the network/disk calls
    /// ``DeployCoordinator/isActivityPubHandleLocked(actorURL:configDirectory:)`` needs; the caller
    /// (`DeployModel`) decides how to surface a `true` result — presenting the
    /// consequence-phrased confirmation sheet before proceeding, per the house rule on advisory
    /// questions.
    public static func activityPubHandleRenameNeedsConfirmation(
        lastDeployedUsername: String?, resolvedUsername: String?, isLocked: Bool, acknowledgedUsername: String? = nil
    ) -> Bool {
        guard isLocked, let lastDeployedUsername, let resolvedUsername else { return false }
        guard resolvedUsername != acknowledgedUsername else { return false }
        return lastDeployedUsername != resolvedUsername
    }

    /// The handle change this publish would make that the owner hasn't confirmed, or `nil` when it
    /// can go ahead — the disk and network half of
    /// ``DeployCoordinator/activityPubHandleRenameNeedsConfirmation(lastDeployedUsername:resolvedUsername:isLocked:acknowledgedUsername:)``.
    /// `DeployModel` asks the owner. Call it only when the ActivityPub worker is active. Followers are
    /// looked up only when the handle did change.
    public static func unconfirmedActivityPubHandleRename(
        settings: SiteSettings, siteDirectory: URL, configDirectory: URL
    ) async -> (from: String, to: String)? {
        let resolved = resolveEffectiveActivityPubUsername(siteDirectory: siteDirectory)
        guard let from = settings.lastDeployedAPUsername, let to = resolved,
            activityPubHandleRenameNeedsConfirmation(
                lastDeployedUsername: from, resolvedUsername: to, isLocked: true,
                acknowledgedUsername: settings.activityPubHandleRenameAcknowledged)
        else { return nil }
        // An unresolvable site URL doesn't skip the check — see `isActivityPubHandleLocked`.
        let actorURL = resolveSiteURL(siteDirectory: siteDirectory).flatMap(URL.init(string:))
            .map { ActivityPubActor.actorURL(siteURL: $0, siteDirectory: siteDirectory) }
        guard await isActivityPubHandleLocked(actorURL: actorURL, configDirectory: configDirectory) else { return nil }
        return (from: from, to: to)
    }

    /// Why this publish must not go ahead because of the actor's address, or `nil` when it can
    /// (#2684). Unlike a handle, an address can't be confirmed away: other servers save it, and the
    /// Worker stores the followers under it, so a new address is a new account with no followers.
    ///
    /// Stops for an address the Worker can't serve, and for one that differs from the last publish,
    /// unless the live site says that nobody follows it. So a first publish at the wrong address can
    /// be corrected, also when that publish put the site's posts in the outbox:
    /// `ActivityPubOutboxBackfill` puts them in the new actor's outbox again. The lookup runs only
    /// when the address did change. Call it only when the ActivityPub worker is active.
    public static func activityPubActorAddressProblem(
        settings: SiteSettings, siteDirectory: URL,
        followersTransport: @escaping ActivityPubFollowersClient.Transport = ActivityPubFollowersClient.defaultTransport
    ) async -> String? {
        let key = ActivityPubActor.slugKey
        let configured = ActivityPubActor.configuredSlug(siteDirectory: siteDirectory)
        if let configured, !isValidActivityPubUsername(configured) {
            return "\(key) in .site-config is “\(configured)”, which can't be part of your Fediverse account's address. It can contain only letters, numbers, underscores, periods, and hyphens, and it must start and end with a letter, number, or underscore. Correct it, then publish again."
        }
        let slug = configured ?? ActivityPubActor.defaultSlug
        // A site last published before the address could change was at the default one.
        guard let last = settings.lastDeployedAPActorSlug
            ?? (settings.lastDeployedAPUsername == nil ? nil : ActivityPubActor.defaultSlug),
            last != slug
        else { return nil }
        let change = "Your Fediverse account's address would change from /users/\(last) to /users/\(slug)"
        guard let siteURL = resolveSiteURL(siteDirectory: siteDirectory).flatMap(URL.init(string:)),
            let followers = try? await ActivityPubFollowersClient(
                actorURL: ActivityPubActor.actorURL(siteURL: siteURL, slug: last), transport: followersTransport
            ).collection()
        else {
            return "\(change). Anglesite couldn't check whether anyone follows the account at the old address, and they would be lost. Make sure that you and your site are online, then publish again. To keep the old address, set \(key) in .site-config to \(last)."
        }
        guard followers.totalItems > 0 else { return nil }
        return "\(change), and you would lose the people who follow you. Set \(key) in .site-config to \(last), then publish again."
    }

    /// Persists the newly-provisioned Cloudflare resources and advances the `lastDeployedWorkerIDs`
    /// baseline to `effectiveActiveIDs` (#709) after a successful provision — the diff baseline
    /// `WorkerActivation.removedIDs` compares the *next* deploy's plan against. Best-effort, like
    /// the rest of the deploy pipeline's post-success persistence (`DeployCommand.persistSiteURL`
    /// et al.): a settings-write failure must never turn an already-successful deploy into a
    /// failed one, so this never throws.
    public static func persistProvisionedResources(
        configStore: SiteConfigStore,
        effectiveActiveIDs: Set<String>,
        resources: WorkerComposition.ProvisionedResources,
        /// This deploy's resolved ActivityPub handle
        /// (``DeployCoordinator/resolveEffectiveActivityPubUsername(siteDirectory:)``, #1239) —
        /// advances `settings.lastDeployedAPUsername`, the baseline
        /// ``DeployCoordinator/activityPubHandleRenameNeedsConfirmation(lastDeployedUsername:resolvedUsername:isLocked:acknowledgedUsername:)``
        /// compares the *next* deploy against.
        /// `nil` when ActivityPub isn't active this deploy; leaves the baseline unchanged so a
        /// deactivated-then-reactivated actor is still compared against its real last-served
        /// handle rather than losing the baseline.
        apUsername: String? = nil,
        /// The last part of the actor's address in this deploy (`ActivityPubActor.slug`, #2684) —
        /// advances `settings.lastDeployedAPActorSlug`. `nil` when ActivityPub isn't active this
        /// deploy, which leaves the baseline unchanged like `apUsername`'s.
        apActorSlug: String? = nil,
        /// This deploy's resolved ActivityPub actor IRI (`ActivityPubActor.actorURL`),
        /// passed only when this site is a hosted community (V-5.1b, #907) whose Worker was just
        /// composed with a Group actor. Advances `settings.communityActorURL` — the field
        /// `CommunityMembersSync`/the Moderation section gate on — from inert to live. `nil` for
        /// every other site, leaving the field untouched (it's already `nil` there).
        communityActorURL: URL? = nil
    ) async {
        // Read-modify-write against the file's *current* contents, never a snapshot the caller
        // loaded at deploy start (#1960): the deploy target writes `workerDeployed`/
        // `workerProvisioned` and `deployedSourceBundleCommit` into the same plist while the
        // deploy runs, and saving a stale snapshot would silently drop them — which is why this
        // takes no `SiteSettings` parameter at all.
        do {
            try await configStore.update { current in
                current.lastDeployedWorkerIDs = Array(effectiveActiveIDs).sorted()
                current.provisionedWorkerResources = resources
                if let apUsername {
                    current.lastDeployedAPUsername = apUsername
                }
                if let apActorSlug {
                    current.lastDeployedAPActorSlug = apActorSlug
                }
                if let communityActorURL {
                    current.communityActorURL = communityActorURL
                }
            }
        } catch {
            // Best-effort, per the doc comment: never turn a successful deploy into a failed one.
        }
    }

    /// Runs the eight post-deploy passes — webmention-send, Standard.site record publish,
    /// blogroll graph-record publish, POSSE-syndication, WebSub publish-ping, ActivityPub outbox
    /// backfill, contacts-allowlist push, and Vouch trust-list push (`sendWebmentions`,
    /// `publishStandardSite`, `publishStandardSiteGraph`, `syndicate`, `notifySubscribers`,
    /// `backfillActivityPubOutbox`, `pushContactsAllowlist`, and `pushVouchTrustList` below) —
    /// in the fixed order the deploy pipeline has always used:
    /// Astro's build (already complete by the time this runs) regenerates the site's RSS/Atom/JSON
    /// feeds, so webmention discovery is ordered after the deployed canonical pages exist, and each
    /// subsequent pass is ordered after the ones before it (see each parameter's own doc comment for
    /// why). `onMilestone` fires immediately before each pass so a UI caller can surface progress
    /// (`DeployModel` wires it to the Dock-tile progress bar, #526) — the milestone always fires even
    /// if the caller-supplied closure for that pass turns out to be a no-op (e.g. no pending
    /// webmention targets). All eight passes are awaited sequentially, never concurrently, matching
    /// the historical behavior; none of the eight closures is expected to throw (the real commands
    /// they wrap are documented best-effort and never throw).
    ///
    /// Runs on the caller's actor, and so do the closures: `DeployModel` changes its progress state
    /// in `onMilestone`, which must happen on the main actor.
    public nonisolated(nonsending) static func runPostDeploySequencing(
        onMilestone: (OperationProgress) -> Void,
        sendWebmentions: nonisolated(nonsending) () async -> Void,
        /// Standard.site record publish pass (#1231, see ``StandardSitePublishCommand``). Ordered
        /// after webmentions, before POSSE: the site's `site.standard.publication`/
        /// `site.standard.document` records should exist by the time the POSSE cross-post lands
        /// so Bluesky's preview enhancement sees them. Best-effort and never throws, like every
        /// other step here. Callers without a Standard.site pass configured pass a no-op.
        publishStandardSite: nonisolated(nonsending) () async -> Void = {},
        /// Blogroll graph-record publish pass (#1483, see ``StandardSiteGraphPublishCommand``).
        /// Ordered immediately after the Standard.site document pass — both publish into the
        /// same PDS repo under the same session lifecycle family, and neither depends on the
        /// other's output. Callers without a blogroll pass configured pass a no-op. The command
        /// itself gates on credentials/`SITE_URL`/Settings the same way ``StandardSitePublishCommand``
        /// does, but always checks for stale ledger entries to unpublish even when the current
        /// blogroll is empty (deleting the *last* entry must still clean up its record).
        publishStandardSiteGraph: nonisolated(nonsending) () async -> Void = {},
        syndicate: nonisolated(nonsending) () async -> Void,
        /// WebSub publish pings (#361): tells the site's own hub the feeds changed so it fans
        /// the update out to subscribers. Ordered before the ActivityPub backfill below — the
        /// deployed feeds must exist before the hub fetches them, and (like the other passes)
        /// it's best-effort and never throws. Callers without the hub provisioned pass a no-op.
        notifySubscribers: nonisolated(nonsending) () async -> Void = {},
        /// ActivityPub outbox backfill (#926): syncs existing content into the site's actor's
        /// outbox. Ordered after `syndicate()`, before the final contacts-allowlist push — since
        /// POSSE write-back can change post frontmatter a backfill pass might otherwise read
        /// stale. Best-effort and never throws, like every other step here. Callers without
        /// ActivityPub provisioned pass a no-op.
        backfillActivityPubOutbox: nonisolated(nonsending) () async -> Void = {},
        /// Contacts allowlist push (#1567): pushes the site's current known me-URLs to the site's
        /// remote store. Ordered last — unrelated to every other pass here, and (unlike the
        /// others) it's a reconcile that only needs to run once per deploy, not depend on
        /// anything the earlier passes produced. Best-effort and never throws, like every other
        /// step here. Callers without contacts configured pass a no-op.
        pushContactsAllowlist: nonisolated(nonsending) () async -> Void = {},
        /// Vouch trust-list push (#1597): pushes the site's current blogroll domains to the
        /// site's remote store. Ordered last, alongside contacts-allowlist push — unrelated to
        /// every other pass here, and (like contacts) a reconcile that only needs to run once
        /// per deploy. Best-effort and never throws, like every other step here. Callers
        /// without a blogroll/SOCIAL_KV configured pass a no-op.
        pushVouchTrustList: nonisolated(nonsending) () async -> Void = {}
    ) async {
        onMilestone(.deployWebmentions)
        await sendWebmentions()
        onMilestone(.deployStandardSitePublishing)
        await publishStandardSite()
        onMilestone(.deployStandardSiteGraphPublishing)
        await publishStandardSiteGraph()
        onMilestone(.deploySyndicating)
        await syndicate()
        onMilestone(.deployNotifyingSubscribers)
        await notifySubscribers()
        onMilestone(.deployBackfillingActivityPub)
        await backfillActivityPubOutbox()
        onMilestone(.deployPushingContactsAllowlist)
        await pushContactsAllowlist()
        onMilestone(.deployPushingVouchTrustList)
        await pushVouchTrustList()
    }
}
