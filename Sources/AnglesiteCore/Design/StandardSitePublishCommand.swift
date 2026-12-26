import Foundation

/// Best-effort post-deploy pass that publishes `site.standard.publication`/`site.standard.document`
/// records to the Atmosphere (#1231) — see `docs/superpowers/specs/2026-08-04-atproto-standard-site-design.md`.
/// Modeled on ``POSSESyndicationCommand``: never throws into the deploy result, ledgers in
/// `Config/`, logs to the debug pane under a `standardsite:` source.
///
/// Reuses the site's Bluesky POSSE credential — zero new onboarding. No credential, or no real
/// deployed `SITE_URL` yet, and the pass silently no-ops, matching how the POSSE pass skips
/// unconfigured platforms.
///
/// Because rkeys are deterministic (`ATProtoRecordKey`) and writes go through
/// ``AtprotoPutRecordClient/put(collection:rkey:record:credentials:transport:)`` (create-or-update),
/// there is no ledger-gated skip: every
/// eligible post's record is re-put on every run, so a content edit's next deploy always converges
/// the record to match — "Updates are free" per the design doc. The ledger exists for debug-pane
/// history and to find the records to delete, not as a dedup gate.
///
/// An EmDash site is the exception to both. Its articles are read from the site after the deploy
/// (``EmDashArticleListing``), and one whose record would come out the same is not written again:
/// such a site can hold thousands of articles, and a PDS limits how many records an account may
/// write in an hour. When the articles can't be read, their records are left as they are.
public actor StandardSitePublishCommand {
    private struct InFlight {
        let id: UUID
        let task: Task<Void, Never>
    }

    /// `.site-config` key the session DID is persisted under — needed by increment 2's build-time
    /// well-known/link-tag emission, so ``prepareIdentity(siteID:siteDirectory:configDirectory:)``
    /// writes it before the build. `ContainerDeployExecutor` stages both keys into that build.
    static let didConfigKey = "ATPROTO_DID"
    /// `.site-config` key `siteID` is persisted under alongside the DID. Increment 2's template
    /// generators make the same rkeys at build time with no network — the publication's comes from
    /// the site UUID (`siteID`), so both must be on disk before the template can reconstruct a
    /// document's or the publication's at-URI.
    ///
    /// A site that had a publication record before it came to Anglesite can have that record's key
    /// here in place of the UUID. It stays, and ``publicationKey(siteID:config:)`` returns it.
    static let siteIDConfigKey = "ATPROTO_SITE_ID"
    /// Optional `.site-config` escape hatch for a site description; nothing writes it yet (no
    /// Settings field exists for it), but the app already treats `.site-config` as hand-editable
    /// (git is the source of truth), so an owner can set it today and have it picked up here.
    static let descriptionConfigKey = "SITE_DESCRIPTION"

    private let credentials: POSSECredentialResolver.Provider
    private let transport: POSSEHTTPTransport
    private let articleTransport: POSSEHTTPTransport
    private let logCenter: LogCenter
    private let now: @Sendable () -> Date
    private var inFlight: [String: InFlight] = [:]

    var activeSiteCount: Int { inFlight.count }

    /// Creates the command actor. Every dependency is injectable — credentials, HTTP transport,
    /// log sink, and clock — so tests can drive a full publish pass with no network, secret
    /// store, or real time; the defaults wire up production behavior. `transport` talks to the
    /// owner's PDS, and `articleTransport` reads an EmDash site's articles from the site.
    public init(
        credentials: @escaping POSSECredentialResolver.Provider = POSSECredentialResolver.provider(),
        transport: @escaping POSSEHTTPTransport = POSSESyndicationCommand.defaultTransport,
        articleTransport: @escaping POSSEHTTPTransport = EmDashArticleListing.defaultTransport,
        logCenter: LogCenter = .shared,
        now: @escaping @Sendable () -> Date = { Date.now }
    ) {
        self.credentials = credentials
        self.transport = transport
        self.articleTransport = articleTransport
        self.logCenter = logCenter
        self.now = now
    }

    /// Runs one post-deploy Standard.site publish pass for a site. Runs per site are serialized (a
    /// newer call chains behind the in-flight one) so two overlapping deploys can't race the
    /// ledger or `.site-config`; distinct sites proceed concurrently.
    ///
    /// Never throws: every per-entry failure is logged and skipped, and the pass as a whole no-ops
    /// when the site has no Bluesky credential or no real deployed `SITE_URL` yet.
    public func publish(siteID: String, siteDirectory: URL, configDirectory: URL) async {
        let previous = inFlight[siteID]?.task
        let id = UUID()
        let task = Task<Void, Never> { [weak self] in
            _ = await previous?.value
            await self?.perform(siteID: siteID, siteDirectory: siteDirectory, configDirectory: configDirectory)
        }
        inFlight[siteID] = InFlight(id: id, task: task)
        await task.value
        if inFlight[siteID]?.id == id {
            inFlight[siteID] = nil
        }
    }

    /// Finds out which Bluesky account the site publishes to and records it in `.site-config`,
    /// before the build, so the first publish after connecting an account already carries the
    /// verification links its records need. Without this, they'd appear one publish later.
    ///
    /// Signs in only when the account is new or has changed. Best-effort, like
    /// ``publish(siteID:siteDirectory:configDirectory:)``: a failure is logged and the publish
    /// goes on. Does nothing without a Bluesky credential, or when "Publish posts to the
    /// Atmosphere" is off.
    public func prepareIdentity(siteID: String, siteDirectory: URL, configDirectory: URL) async {
        _ = await inFlight[siteID]?.task.value
        guard let bluesky = credentials(siteID, configDirectory).bluesky else { return }
        let settings = (try? SiteConfigStore.read(from: configDirectory)) ?? SiteSettings()
        guard settings.publishToAtmosphere ?? true else { return }

        let config = (try? WebsiteAnalyticsAsset.loadConfig(siteDirectory: siteDirectory)) ?? ""
        var ledger = StandardSitePublishLog.load(from: configDirectory) ?? StandardSitePublishLog()
        let account = StandardSitePublishLog.accountKey(for: bluesky)
        let isKnown = nonBlank(SiteConfigFile.value(forKey: Self.didConfigKey, in: config)) != nil
            && Self.namesPublication(config, siteID: siteID)
            && ledger.account == account
        guard !isKnown else { return }

        do {
            let session = try await AtprotoPutRecordClient.createSession(credentials: bluesky, transport: transport)
            persistIdentity(did: session.did, siteID: siteID, siteDirectory: siteDirectory)
            ledger.account = account
            // If this is lost, the next publish signs in again.
            try? ledger.save(to: configDirectory)
        } catch {
            await logError(
                "couldn't look up the Bluesky account before the build, so this version may lack its verification links: "
                    + error.localizedDescription,
                source: "standardsite:\(siteID)")
        }
    }

    /// The documents one pass writes, or why it leaves the site's records alone.
    private enum Documents {
        /// `skipsUnchanged`: don't rewrite a record that would come out the same.
        case plan(StandardSiteDocumentPlan.Plan, skipsUnchanged: Bool)
        case unavailable(reason: String)
    }

    /// The site's published documents: its content files, or its articles in EmDash.
    private func documents(siteDirectory: URL, siteURL: URL) async -> Documents {
        let surfaces = SiteEditingSurfaces.forSourceDirectory(siteDirectory)
        if surfaces.externalContentEditor == .emdash {
            do {
                return .plan(
                    .init(entries: try await EmDashArticleListing.entries(siteURL: siteURL, transport: articleTransport)),
                    skipsUnchanged: true)
            } catch {
                return .unavailable(reason: "couldn't read the site's articles: \(error.localizedDescription)")
            }
        }
        // A package whose kind can't be read may be an EmDash site, whose files hold no articles:
        // planning from them would take down every record it has.
        guard surfaces.typedContent else {
            return .unavailable(reason: "couldn't confirm where the site keeps its posts")
        }
        return .plan(
            StandardSiteDocumentPlan.build(projectRoot: siteDirectory, referenceDate: now()), skipsUnchanged: false)
    }

    /// Identifies a record's exact content. It covers the record's own references too, so another
    /// Bluesky account gets its own copy.
    private func fingerprint(of document: StandardSiteDocumentRecord) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(document) else { return nil }
        return POSSEStableKey.make(String(decoding: data, as: UTF8.self))
    }

    /// The key of the site's publication record: the one that `config` (the site's `.site-config`)
    /// has under ``siteIDConfigKey``, or else one from the site's ID. The template makes the same one
    /// (`standardSitePublicationRkey` in `scripts/standard-site.ts`).
    static func publicationKey(siteID: String, config: String = "") -> String {
        if let key = SiteConfigFile.value(forKey: siteIDConfigKey, in: config), ATProtoRecordKey.isValid(key) {
            return key
        }
        return ATProtoRecordKey.make(seed: siteID)
    }

    /// Whether `config` has all that the template needs to make the publication's key.
    private static func namesPublication(_ config: String, siteID: String) -> Bool {
        guard let value = SiteConfigFile.value(forKey: siteIDConfigKey, in: config) else { return false }
        return value == siteID || ATProtoRecordKey.isValid(value)
    }

    /// The key of an entry's document record. The template makes the same one from the page's own
    /// address and date (`standardSiteDocumentRkey` in `scripts/standard-site.ts`).
    ///
    /// The publication's key is a part of it, so that two sites on one account can't replace each
    /// other's records.
    static func documentKey(publicationKey: String, entry: StandardSiteDocumentPlan.Entry) -> String {
        let seed = "\(publicationKey)\n\(entry.addressPath)"
        return entry.isDated
            ? ATProtoRecordKey.make(date: entry.publishedAt, seed: seed) : ATProtoRecordKey.make(seed: seed)
    }

    private func perform(siteID: String, siteDirectory: URL, configDirectory: URL) async {
        let source = "standardsite:\(siteID)"
        guard let bluesky = credentials(siteID, configDirectory).bluesky else { return }
        guard let siteURLString = DeployCoordinator.resolveSiteURL(siteDirectory: siteDirectory),
              siteURLString != "https://example.com",
              let siteURL = URL(string: siteURLString) else { return }

        // Unlike the two gates above (not yet configured — nothing for the owner to act on),
        // this one is a deliberate choice made in Site Settings (#1233), so skipping it is
        // logged rather than silent: "logs are sacred, no silent drops."
        let settings = (try? SiteConfigStore.read(from: configDirectory)) ?? SiteSettings()
        guard settings.publishToAtmosphere ?? true else {
            await logCenter.append(
                source: source, stream: .stdout,
                text: "standardsite: skipped — \"Publish posts to the Atmosphere\" is off in Site Settings"
            )
            return
        }

        var ledger = StandardSitePublishLog.load(from: configDirectory) ?? StandardSitePublishLog()
        let config = (try? WebsiteAnalyticsAsset.loadConfig(siteDirectory: siteDirectory)) ?? ""
        let siteName = SiteConfigValues.siteName(sourceDirectory: siteDirectory) ?? siteID
        let description = nonBlank(SiteConfigFile.value(forKey: Self.descriptionConfigKey, in: config))

        let iconFileURL = siteDirectory
            .appendingPathComponent(WebsiteIconAsset.publicDirectoryRelativePath, isDirectory: true)
            .appendingPathComponent(WebsiteIconAsset.icon512Name)

        // One login for the whole run: every record write below reuses this session instead of
        // creating a fresh one per `putRecord` call, which would otherwise be N+1 separate
        // app-password logins against the PDS for N posts in a single deploy.
        let session: AtprotoPutRecordClient.Session
        do {
            session = try await AtprotoPutRecordClient.createSession(credentials: bluesky, transport: transport)
        } catch {
            await logError("couldn't sign in to publish: \(error.localizedDescription)", source: source)
            return
        }

        let icon = await prepareImageBlob(
            fileURL: iconFileURL, label: "site icon", pdsURL: bluesky.pdsURL, session: session, source: source
        )
        let publication = StandardSitePublicationRecord(
            name: siteName, url: siteURL.absoluteString, description: description, icon: icon,
            basicTheme: StandardSiteBasicTheme.theme(siteDirectory: siteDirectory)
        )

        let publicationKey = Self.publicationKey(siteID: siteID, config: config)
        let publicationResult: AtprotoPutRecordClient.Result
        do {
            publicationResult = try await AtprotoPutRecordClient.putRecord(
                collection: "site.standard.publication", rkey: publicationKey, record: publication,
                pdsURL: bluesky.pdsURL, session: session, transport: transport
            )
        } catch {
            await logError("couldn't publish site.standard.publication: \(error.localizedDescription)", source: source)
            return
        }
        persistIdentity(did: publicationResult.did, siteID: siteID, siteDirectory: siteDirectory)
        // A publication under an earlier key (#2819) stays until every document names the new one, and
        // in the ledger until then, so that a later pass can finish this.
        let replacedPublication = ledger.publicationURI.flatMap { uri in
            uri == publicationResult.uri ? nil : ATProtoRecordAddress(uri)
        }.flatMap { $0.account == session.did ? $0 : nil }
        if replacedPublication == nil { ledger.publicationURI = publicationResult.uri }
        ledger.account = StandardSitePublishLog.accountKey(for: bluesky)
        try? ledger.save(to: configDirectory)

        let plan: StandardSiteDocumentPlan.Plan
        let skipsUnchanged: Bool
        switch await documents(siteDirectory: siteDirectory, siteURL: siteURL) {
        case .plan(let found, let skips):
            plan = found
            skipsUnchanged = skips
        case .unavailable(let reason):
            await logError("\(reason). Its existing records are unchanged; the next publish tries again.", source: source)
            return
        }

        let entries = plan.entries
        for (file, path) in plan.heldPaths.sorted(by: { $0.key < $1.key }) {
            let outcome = ledger.entries.contains { $0.path == path } ? "its record is unchanged" : "it isn't published"
            await logError(
                "couldn't read the date of \(file), so \(outcome). Write the date like 2026-07-08", source: source)
        }

        // The address of each document's record, by path, for the records that this pass wrote or
        // found up to date.
        var currentURIs: [String: String] = [:]

        // Debug-pane visibility into the pass as a whole (#1233), not just each record — "logs
        // are sacred, no silent drops" extends to the shape of a successful run, not only its
        // failures.
        var publishedCount = 0
        var updatedCount = 0
        var unchangedCount = 0
        var failedCount = 0
        var isRateLimited = false

        // Loaded once for the whole pass: every entry's `bskyPostRef` lookup below reads this
        // same snapshot rather than re-loading per document.
        let posseLedger = POSSESyndicationLog.load(from: configDirectory)

        for entry in entries {
            let documentRkey = Self.documentKey(publicationKey: publicationKey, entry: entry)
            let documentURI = "at://\(session.did)/site.standard.document/\(documentRkey)"
            let isLedgered = ledger.entries.contains { $0.path == entry.path }
            let bskyPostRef = await resolveBskyPostRef(
                entry: entry, siteID: siteID, posseLedger: posseLedger,
                bluesky: bluesky, session: session
            )
            let coverImage = await resolveCoverImage(
                entry: entry, siteDirectory: siteDirectory, pdsURL: bluesky.pdsURL, session: session, source: source
            )
            let document = StandardSiteDocumentRecord(
                site: publicationResult.uri,
                title: entry.title,
                description: entry.description,
                path: entry.addressPath,
                publishedAt: iso8601(entry.publishedAt),
                updatedAt: entry.updatedAt.map(iso8601),
                tags: entry.tags,
                textContent: entry.textContent,
                bskyPostRef: bskyPostRef,
                coverImage: coverImage
            )
            let documentFingerprint = skipsUnchanged ? fingerprint(of: document) : nil
            if let documentFingerprint,
               ledger.entries.first(where: { $0.uri == documentURI })?.fingerprint == documentFingerprint {
                currentURIs[entry.path] = documentURI
                unchangedCount += 1
                continue
            }
            let documentResult: AtprotoPutRecordClient.Result
            do {
                documentResult = try await AtprotoPutRecordClient.putRecord(
                    collection: "site.standard.document", rkey: documentRkey, record: document,
                    pdsURL: bluesky.pdsURL, session: session, transport: transport
                )
            } catch {
                failedCount += 1
                await logError("couldn't publish \(entry.path): \(error.localizedDescription)", source: source)
                if case POSSEClientError.rejected(platform: _, status: 429) = error {
                    isRateLimited = true
                    break
                }
                continue
            }
            currentURIs[entry.path] = documentResult.uri
            // The record write above already succeeded — a failure past this point is a local
            // ledger/logging problem, not a publish failure, so it gets its own message rather
            // than falling into a shared catch that would misreport a live record as unpublished.
            ledger.record(StandardSitePublishLog.Entry(
                path: entry.path, uri: documentResult.uri,
                publishedAt: entry.publishedAt, lastPublishedAt: now(), fingerprint: documentFingerprint
            ))
            do {
                try ledger.save(to: configDirectory)
            } catch {
                failedCount += 1
                await logError(
                    "published \(entry.path) as \(documentResult.uri), but its ledger update failed: \(error.localizedDescription)",
                    source: source
                )
                continue
            }
            if isLedgered {
                updatedCount += 1
                await logCenter.append(
                    source: source, stream: .stdout,
                    text: "standardsite: updated \(entry.path) as \(documentResult.uri)"
                )
            } else {
                publishedCount += 1
                await logCenter.append(
                    source: source, stream: .stdout,
                    text: "standardsite: published \(entry.path) as \(documentResult.uri)"
                )
            }
        }

        // Every further write would be refused too, deletions included.
        if isRateLimited {
            // Only a pass that skips unchanged records picks up where this one stopped. A site
            // whose posts are files starts from the first post every time.
            let outcome = skipsUnchanged
                ? "the next publish writes the rest"
                : "the remaining posts weren't written this time"
            await logCenter.append(
                source: source, stream: .stdout,
                text: "standardsite: the account reached its limit on record writes for now; \(outcome)"
            )
        }

        // Unpublish (v1.1, #1234): a ledgered document whose path no longer appears in the
        // current plan means its source post was deleted, or renamed — deterministic rkeys are
        // keyed on path, so a rename orphans the old record the same way a deletion does (see the
        // design doc's open questions). A new publish date gives a new key too (#2819), so the
        // record that this pass wrote replaced an earlier one with the same path. Diff first,
        // delete after, so a `deleteRecord` failure leaves the ledger entry in place for the next
        // pass to retry rather than losing track of a record that's still live. A post whose new
        // record couldn't be written keeps its earlier one.
        // A post whose date can't be read is still there, so its record stays (#2811).
        let heldPaths = Set(plan.heldPaths.values)
        let currentPaths = Set(entries.map(\.path)).union(heldPaths)
        let staleEntries = isRateLimited ? [] : ledger.entries.filter { entry in
            if let currentURI = currentURIs[entry.path] { return entry.uri != currentURI }
            return !currentPaths.contains(entry.path)
        }
        var unpublishedCount = 0
        for staleEntry in staleEntries {
            guard let address = ATProtoRecordAddress(staleEntry.uri) else { continue }
            do {
                // A record in another account can't be deleted from here, and this account can have
                // one with the same key.
                if address.account == session.did {
                    try await AtprotoPutRecordClient.deleteRecord(
                        collection: "site.standard.document", rkey: address.key,
                        pdsURL: bluesky.pdsURL, session: session, transport: transport
                    )
                }
            } catch {
                failedCount += 1
                await logError("couldn't unpublish \(staleEntry.path): \(error.localizedDescription)", source: source)
                continue
            }
            ledger.entries.removeAll { $0.uri == staleEntry.uri }
            do {
                try ledger.save(to: configDirectory)
            } catch {
                await logError(
                    "unpublished \(staleEntry.path), but its ledger update failed: \(error.localizedDescription)",
                    source: source
                )
                continue
            }
            if let currentURI = currentURIs[staleEntry.path] {
                await logCenter.append(
                    source: source, stream: .stdout,
                    text: "standardsite: replaced \(staleEntry.uri) with \(currentURI)"
                )
                continue
            }
            unpublishedCount += 1
            await logCenter.append(
                source: source, stream: .stdout, text: "standardsite: unpublished \(staleEntry.path)"
            )
        }

        // The record of a post that waits for a date still names the earlier publication.
        let hasHeldRecord = ledger.entries.contains { heldPaths.contains($0.path) }
        if let replacedPublication, !isRateLimited, failedCount == 0, !hasHeldRecord {
            do {
                try await AtprotoPutRecordClient.deleteRecord(
                    collection: "site.standard.publication", rkey: replacedPublication.key,
                    pdsURL: bluesky.pdsURL, session: session, transport: transport
                )
                ledger.publicationURI = publicationResult.uri
                try ledger.save(to: configDirectory)
                await logCenter.append(
                    source: source, stream: .stdout,
                    text: "standardsite: replaced the site's earlier publication record with \(publicationResult.uri)"
                )
            } catch {
                failedCount += 1
                await logError(
                    "couldn't remove the site's earlier publication record: \(error.localizedDescription)", source: source)
            }
        }

        // A site whose articles are files has no "unchanged" count on purpose: deterministic rkeys
        // mean every eligible document is always re-put ("updates are free," per the design doc),
        // so each entry lands in exactly one of the other counts. A document being excluded
        // from the entries in the first place (draft, future-dated) isn't a skip *this pass*
        // made — `StandardSiteDocumentPlan` never considered it eligible to begin with. The one
        // real skip concept — the whole pass not running at all — gets its own distinct log line
        // above ("skipped — ...") rather than a count folded into this summary.
        await logCenter.append(
            source: source, stream: .stdout,
            text: "standardsite: done — published \(publishedCount), updated \(updatedCount), "
                + "unpublished \(unpublishedCount), failed \(failedCount)"
                + (skipsUnchanged ? ", unchanged \(unchangedCount)" : "")
        )
    }

    /// Resolves the strong reference to link `entry`'s document to the Bluesky post it was
    /// cross-posted as (v1.1, #1234), or `nil` when there is none yet. Independent of
    /// `POSSESyndicationCommand`/`BlueskyPOSSEClient` by design: the ledgered `bsky.app` URL ends
    /// with the post's rkey, and both authenticate the same Bluesky account, so the post's at-URI
    /// is known without any coordination — only its `cid` needs a lookup. Because
    /// `publishStandardSite` runs *before* `syndicate` in `runPostDeploySequencing`, the earliest
    /// a document can carry its `bskyPostRef` is the deploy *after* the one that first
    /// cross-posted it — this reads whatever `POSSESyndicationLog` a prior deploy already wrote.
    private func resolveBskyPostRef(
        entry: StandardSiteDocumentPlan.Entry,
        siteID: String,
        posseLedger: POSSESyndicationLog?,
        bluesky: POSSECredentials.Bluesky,
        session: AtprotoPutRecordClient.Session
    ) async -> AtprotoPutRecordClient.StrongRef? {
        // From the post's own URL, not made again here: the key's inputs include an address that can
        // differ from the site's today (#2602, #2680).
        guard let posted = posseLedger?.entry(path: entry.path, platform: "bluesky")
            ?? posseLedger?.entry(sourceFile: entry.sourceFile, platform: "bluesky") else { return nil }
        let rkey = posted.syndicationURL.lastPathComponent
        // Best-effort: a lookup failure (network hiccup, the post since deleted) just means no
        // linkage this pass, not a publish failure — the next pass tries again.
        guard let ref = try? await AtprotoPutRecordClient.getRecord(
            collection: "app.bsky.feed.post", repo: session.did, rkey: rkey,
            pdsURL: bluesky.pdsURL, session: session, transport: transport
        ) else { return nil }
        return ref
    }

    /// Resolves `entry`'s frontmatter `image` field to an uploaded cover-image blob (v1.1,
    /// #1234), or `nil` when the post has none. Only a root-relative path (`/uploads/hero.jpg` —
    /// Astro's `public/` served at the site root, the same convention `LogoAsset`/`WebsiteIconAsset`
    /// use) resolves to a local file; anything else (an external URL, a colocated-asset relative
    /// path) is left unresolved rather than guessed at.
    private func resolveCoverImage(
        entry: StandardSiteDocumentPlan.Entry,
        siteDirectory: URL,
        pdsURL: URL,
        session: AtprotoPutRecordClient.Session,
        source: String
    ) async -> AtprotoPutRecordClient.BlobRef? {
        guard let sourcePath = entry.coverImageSourcePath, sourcePath.hasPrefix("/") else { return nil }
        let fileURL = siteDirectory
            .appendingPathComponent(WebsiteIconAsset.publicDirectoryRelativePath, isDirectory: true)
            .appendingPathComponent(String(sourcePath.dropFirst()))
        return await prepareImageBlob(
            fileURL: fileURL, label: "\(entry.path) cover image", pdsURL: pdsURL, session: session, source: source
        )
    }

    /// Reads and uploads one local image as a Standard.site blob field (v1.1, #1234) — shared by
    /// the publication `icon` and each document's `coverImage`. Never throws: a missing file, an
    /// unsupported extension, or an oversize image (see ``StandardSiteImageBlob`` — no
    /// downscaling yet) all degrade to "no blob for this field" rather than failing the pass.
    /// `.fileNotFound` stays silent — the common case is simply no icon/cover image configured,
    /// nothing for the owner to act on — but the other two skip reasons mean the owner *did* set
    /// something (an oversize file, or an extension this doesn't recognize) that's silently not
    /// showing up on the Atmosphere side, so both are worth a log line.
    private func prepareImageBlob(
        fileURL: URL,
        label: String,
        pdsURL: URL,
        session: AtprotoPutRecordClient.Session,
        source: String
    ) async -> AtprotoPutRecordClient.BlobRef? {
        switch StandardSiteImageBlob.prepare(fileURL: fileURL) {
        case .success(let prepared):
            do {
                return try await AtprotoPutRecordClient.uploadBlob(
                    data: prepared.data, mimeType: prepared.mimeType,
                    pdsURL: pdsURL, session: session, transport: transport
                )
            } catch {
                await logError("couldn't upload \(label): \(error.localizedDescription)", source: source)
                return nil
            }
        case .failure(.tooLarge(let bytes)):
            await logCenter.append(
                source: source, stream: .stdout,
                text: "standardsite: skipped \(label) — \(bytes) bytes exceeds the 1 MB limit (no downscaling yet)"
            )
            return nil
        case .failure(.unsupportedExtension(let ext)):
            await logCenter.append(
                source: source, stream: .stdout,
                text: "standardsite: skipped \(label) — unrecognized image extension \"\(ext)\""
            )
            return nil
        case .failure(.fileNotFound):
            return nil
        }
    }

    /// Persists the session DID and site UUID into `.site-config` (`ATPROTO_DID`/`ATPROTO_SITE_ID`),
    /// before the build and again on a successful publish — needed by increment 2's build-time
    /// well-known/link-tag emission, which must reconstruct the same rkeys with no network. Best-effort,
    /// like every other write-through call site — a write failure must never turn a successful
    /// publish pass into a failed one. Each key is skipped once its recorded value already
    /// matches, mirroring `DeployCommand.persistWorkerDeployed`'s idempotent-write shape.
    private func persistIdentity(did: String, siteID: String, siteDirectory: URL) {
        let configURL = siteDirectory.appendingPathComponent(WebsiteAnalyticsAsset.configRelativePath)
        let config = (try? String(contentsOf: configURL, encoding: .utf8)) ?? ""
        var updates: [(String, String)] = []
        if SiteConfigFile.value(forKey: Self.didConfigKey, in: config) != did {
            updates.append((Self.didConfigKey, did))
        }
        if !Self.namesPublication(config, siteID: siteID) {
            updates.append((Self.siteIDConfigKey, siteID))
        }
        guard !updates.isEmpty else { return }
        let updated = SiteConfigFile.upsert(updates, into: config)
        try? updated.write(to: configURL, atomically: true, encoding: .utf8)
    }

    private func iso8601(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    private func nonBlank(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private func logError(_ message: String, source: String) async {
        await logCenter.append(source: source, stream: .stderr, text: "standardsite: \(message)")
    }
}
