import Testing
import Foundation
import AnglesiteTestSupport
@testable import AnglesiteCore

/// `SiteOperations` core + dialog mapping. The command actors are faked through their existing
/// closure seams, so these tests verify the Result→dialog behavior without spawning anything.
struct SiteOperationsTests {

    /// A factory whose backup actor is scripted (via the git `runner` seam) to land on a
    /// clean feature branch → `.noChanges`. Deploy/audit aren't exercised here (their dialog
    /// mapping is tested directly against constructed `Result`s below).
    private struct FakeFactory: CommandFactory {
        func deploy() -> DeployCommand { DeployCommand() }
        func audit() -> AuditCommand { AuditCommand() }
        func socialWorkerProvision() -> SocialWorkerProvisionCommand {
            SocialWorkerProvisionCommand(tokenSource: { nil })
        }
        func backup() -> BackupCommand {
            BackupCommand(
                runner: { _, args in
                    switch args.first {
                    case "rev-parse":
                        // Serves both `--is-inside-work-tree` (exit 0 = repo) and
                        // `--abbrev-ref HEAD` (branch name → non-main so we proceed).
                        return .init(stdout: "feature\n", stderr: "", exitCode: 0)
                    case "remote":
                        return .init(stdout: "git@example.com:me/site.git\n", stderr: "", exitCode: 0)
                    case "status":
                        return .init(stdout: "", stderr: "", exitCode: 0) // clean → noChanges
                    default:
                        return .init(stdout: "", stderr: "unmocked git \(args.joined(separator: " "))", exitCode: 1)
                    }
                },
                streamer: { _, _, _ in (0, "") },
                clock: { Date(timeIntervalSince1970: 1_780_000_000) },
                gate: .passing
            )
        }
    }

    private func throwawayStore() -> SiteStore {
        SiteStore(persistenceURL: URL(fileURLWithPath: "/tmp/siteops-test-store.json"))
    }

    private func makeSite() -> SiteStore.Site {
        SiteStore.Site(
            id: "s1",
            name: "Portfolio",
            packageURL: URL(fileURLWithPath: NSTemporaryDirectory() + "portfolio.anglesite", isDirectory: true),
            isValid: true,
            missingSentinels: []
        )
    }

    private func makeSite(name: String, packageURL: URL) -> SiteStore.Site {
        SiteStore.Site(
            id: "s1",
            name: name,
            packageURL: packageURL,
            isValid: true,
            missingSentinels: []
        )
    }

    private func temporaryPackage() throws -> URL {
        let package = FileManager.default.temporaryDirectory
            .appendingPathComponent("SiteOperationsTests-\(UUID().uuidString).anglesite", isDirectory: true)
        try FileManager.default.createDirectory(
            at: package.appendingPathComponent("Source", isDirectory: true),
            withIntermediateDirectories: true
        )
        // A real marker: `DeployCommand` refuses a package whose site kind it can't confirm (#2050).
        try AnglesitePackage(url: package).writeMarker(AnglesitePackage.Marker(displayName: "Portfolio"))
        return package
    }

    /// A fixture `WorkerDescriptor` for the headless-deploy tests below — stands in for what
    /// `WorkerCatalogFetcher.cachedCatalog()` would return from a real on-disk cache, without
    /// touching the real `~/Library/Application Support/Anglesite/` cache file from a test.
    private func descriptor(id: String, d1: Bool = true, kv: Bool = true, r2: Bool = false) -> WorkerDescriptor {
        WorkerDescriptor(
            id: id, displayName: id, description: "test fixture", group: "social",
            binding: .settingsActivated, resources: .init(needsD1: d1, needsKV: kv, needsR2: r2)
        )
    }

    private func finding(_ severity: AuditReport.Finding.Severity) -> AuditReport.Finding {
        AuditReport.Finding(
            category: .seo, severity: severity, title: "t", detail: "d",
            remediation: nil, location: nil
        )
    }

    @Test("backup on a clean feature branch maps to a 'no changes' dialog")
    func backupNoChanges() async {
        let ops = SiteOperations(factory: FakeFactory(), store: throwawayStore())
        let result = await ops.backup(site: makeSite())
        #expect(result == .noChanges)
        #expect(SiteOperations.dialog(forBackup: result) == "No changes to back up.")
    }

    @Test("backup success dialog names the destination, not the commit or remote URL (#2291)")
    func backupSuccessDialog() {
        let result = BackupCommand.Result.succeeded(
            commitSHA: "abcdef1234567890", branch: "feature", remote: "git@example.com:me/site.git"
        )
        #expect(SiteOperations.dialog(forBackup: result) == "Backed up to example.com.")
        let github = BackupCommand.Result.succeeded(
            commitSHA: "abcdef1234567890", branch: "main", remote: "git@github.com:me/site.git"
        )
        #expect(SiteOperations.dialog(forBackup: github) == "Backed up to GitHub.")
    }

    @Test("audit dialog summarizes findings by severity")
    func auditDialog() {
        let report = AuditReport(
            findings: [finding(.critical), finding(.warning), finding(.warning)],
            runnersExecuted: [.seo], runnersSkipped: []
        )
        let dialog = SiteOperations.dialog(forAudit: .succeeded(report: report, duration: 1))
        #expect(dialog == "Anglesite found 3 problems. 1 is important.")
    }

    @Test("audit dialog counts problems and suggestions in the owner's words (#2756)", arguments: [
        ([], "Anglesite found no problems."),
        ([.warning], "Anglesite found 1 problem."),
        ([.critical], "Anglesite found 1 important problem."),
        ([.critical, .critical], "Anglesite found 2 problems. 2 are important."),
        ([.info], "Anglesite found no problems. It also has 1 suggestion."),
        ([.warning, .warning, .info, .info], "Anglesite found 2 problems. It also has 2 suggestions."),
    ] as [([AuditReport.Finding.Severity], String)])
    func auditDialogWords(severities: [AuditReport.Finding.Severity], expected: String) {
        let report = AuditReport(findings: severities.map { finding($0) }, runnersExecuted: [.seo], runnersSkipped: [])
        #expect(SiteOperations.dialog(forAudit: .succeeded(report: report, duration: 1)) == expected)
    }

    @Test("audit dialog says which checks couldn't run, and doesn't sound clean when none could (#2616)")
    func auditDialogSkippedChecks() {
        let skipped = [AuditReport.SkippedRunner(category: .performance, reason: "no output")]
        let some = AuditReport(findings: [], runnersExecuted: [.seo], runnersSkipped: skipped)
        #expect(SiteOperations.dialog(forAudit: .succeeded(report: some, duration: 1))
            == "Anglesite found no problems in the checks that ran. The performance check couldn't run.")
        let none = AuditReport(findings: [], runnersExecuted: [], runnersSkipped: skipped)
        #expect(SiteOperations.dialog(forAudit: .succeeded(report: none, duration: 1))
            == "Anglesite couldn't check this site: none of the checks could run. Open the site in Anglesite and choose Audit to see why.")
    }

    @Test("audit dialog says what to do when the site doesn't build (#2616)")
    func auditDialogBuildFailed() {
        let result = AuditCommand.Result.failed(reason: AuditCommand.buildFailedReason, exitCode: 1, logTail: [])
        #expect(SiteOperations.dialog(forAudit: result)
            == "Anglesite couldn't check this site, because it didn't build. Open it in Anglesite and choose Audit to see why.")
    }

    @Test("deploy success dialog shows the published address")
    func deploySuccessDialog() {
        let url = URL(string: "https://portfolio.example.workers.dev")!
        #expect(
            SiteOperations.dialog(forDeploy: .succeeded(url: url, duration: 2))
                == "Published to https://portfolio.example.workers.dev."
        )
    }

    @Test("deploy blocked dialog reports the issue count and never offers an override")
    func deployBlockedDialog() {
        let failure = PreDeployCheck.ScanFailure(
            category: .exposedToken, message: "API key committed", file: "src/index.md", remediation: "Remove it"
        )
        let dialog = SiteOperations.dialog(forDeploy: .blocked(failures: [failure], warnings: []))
        #expect(dialog == "Publishing stopped: Anglesite's safety check found 1 issue to fix first. Open the site in Anglesite to see them.")
        #expect(!dialog.lowercased().contains("force"))
        #expect(!dialog.lowercased().contains("override"))
    }

    @Test("deploy failure dialog surfaces the reason")
    func deployFailureDialog() {
        let dialog = SiteOperations.dialog(forDeploy: .failed(reason: "network down", exitCode: 1))
        #expect(dialog == "Publishing failed: network down")
    }

    @Test("a site that doesn't build gets a next step, not the build tool's words (#2616)")
    func deployBuildFailedDialog() {
        let dialog = SiteOperations.dialog(forDeploy: .failed(reason: "npm run build failed (exit 1)", exitCode: 1))
        #expect(dialog == "Anglesite couldn't build this site. Nothing was published, and your edits are saved. Open the site in Anglesite and choose Publish Site to see why.")
    }

    @Test("a sign-in that can't be read points at Sign Out and Publish Site")
    func deployUnreadableSignInDialog() {
        let dialog = SiteOperations.dialog(
            forDeploy: .failed(reason: "couldn't read Cloudflare API token: keychain locked", exitCode: nil))
        #expect(dialog.contains("Sign out of Cloudflare in Settings, then choose Publish Site"))
    }

    @Test("an upload Cloudflare refused isn't reported in cf's words (#2616)")
    func deployRejectedDialog() {
        let dialog = SiteOperations.dialog(forDeploy: .failed(reason: "cf deploy exited with code 1", exitCode: 1))
        #expect(dialog.hasPrefix("Cloudflare didn't accept this publish."))
        #expect(!dialog.contains("cf deploy"))
    }

    @Test("a name check that Cloudflare didn't answer says what to do, without the technical reason (#2771)")
    func deployNameCheckDialog() {
        let dialog = SiteOperations.dialog(forDeploy: .failed(
            reason: "couldn't check the Worker name my-site: http(status: 500)", exitCode: nil))
        #expect(dialog.contains("Nothing was published"))
        #expect(dialog.hasSuffix("then publish again."))
        #expect(!dialog.contains("500"))
    }

    @Test("an upload Anglesite couldn't confirm says it may have succeeded (#2616)")
    func deployUnconfirmedDialog() {
        let dialog = SiteOperations.dialog(forDeploy: .failed(
            reason: "cf deploy exited successfully (code 0), but no deployed URL could be found in its output — the deploy likely succeeded; check the deploy log for the URL",
            exitCode: 0))
        #expect(dialog.contains("it may have already succeeded"))
        #expect(!dialog.contains("failed"))
    }

    @Test("a publish the owner canceled isn't called a failure (#2616)")
    func deployCanceledDialog() {
        let dialog = SiteOperations.dialog(
            forDeploy: .failed(reason: PublishCancellation.canceledReason, exitCode: nil))
        #expect(dialog == "Publishing was canceled. Your live site didn't change.")
    }

    @Test("deploy name-clash dialog names the taken name and says Anglesite picks a free one (#2291)")
    func deployWorkerNameConflictDialog() {
        let dialog = SiteOperations.dialog(forDeploy: .workerNameConflict(name: "taken-name"))
        #expect(dialog.contains("taken-name"))
        #expect(dialog.contains("Anglesite will choose a free name"))
        #expect(!dialog.contains("Worker"))
    }

    @Test("deploy drift dialog agrees in number (#2291)")
    func deployDriftDialogGrammar() {
        let finding = DomainConfigAudit.Finding(
            category: .dns, title: "Missing managed DNS record", detail: "detail", remediation: .informational)
        let one = SiteOperations.dialog(forDeploy: .domainConfigDrift(findings: [finding]))
        #expect(one.contains("1 of your address's setting on Cloudflare doesn't match"))
        let two = SiteOperations.dialog(forDeploy: .domainConfigDrift(findings: [finding, finding]))
        #expect(two.contains("2 of your address's settings on Cloudflare don't match"))
    }

    @Test("social worker provisioning runs through SiteOperations and slugifies the worker name")
    func socialWorkerProvisionOperation() async throws {
        let package = try temporaryPackage()
        defer { try? FileManager.default.removeItem(at: package) }
        let site = makeSite(name: "Blue Bottle Cafe", packageURL: package)
        let recorder = SocialWorkerRecorder()
        let ops = SiteOperations(factory: SocialWorkerFactory(recorder: recorder), store: throwawayStore())

        let result = await ops.provisionSocialWorker(site: site)

        guard case .succeeded(_, let resources, _) = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        // The fixed V-2 starter pack's "webmention" worker also receives, so it gets a Queue.
        // Queues are free on Cloudflare, so nothing stops to ask first.
        #expect(await recorder.arguments.prefix(3) == [
            ["d1", "create", "--name", "blue-bottle-cafe-social"],
            ["kv", "namespaces", "create", "--title", "blue-bottle-cafe-social"],
            ["queues", "create", "--queue-name", "blue-bottle-cafe-webmention"],
        ])
        #expect(await recorder.ran(.deploy))
        #expect(resources.d1DatabaseID == "d1-id")
        #expect(resources.kvNamespaceID == "kv-id")
        #expect(resources.queueName == "blue-bottle-cafe-webmention")
    }

    @Test("provisionSocialWorker's fixed V-2 starter pack (webmention + indieauth) restores the pre-#708 Feature.v2 default")
    func provisionSocialWorkerRestoresV2Default() async throws {
        // provisionSocialWorker never accepted a workers/features parameter and always relied on
        // provision(...)'s default value — Feature.v2 pre-#708, now the fixed v2StarterWorkers
        // constant. This asserts every observable trace of that default's composition: D1 create
        // (both webmention and indieauth need it), KV create (same), and the AUTH_DB migration
        // step that only runs when "indieauth" specifically is among the composed workers.
        let package = try temporaryPackage()
        defer { try? FileManager.default.removeItem(at: package) }
        let site = makeSite(name: "Blue Bottle Cafe", packageURL: package)
        let recorder = SocialWorkerRecorder()
        let ops = SiteOperations(factory: SocialWorkerFactory(recorder: recorder), store: throwawayStore())

        let result = await ops.provisionSocialWorker(site: site)

        guard case .succeeded = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        let arguments = await recorder.arguments
        #expect(arguments.contains(["d1", "create", "--name", "blue-bottle-cafe-social"]))
        #expect(arguments.contains(["kv", "namespaces", "create", "--title", "blue-bottle-cafe-social"]))
        #expect(arguments.contains(["d1", "migrations", "apply", "d1-id", "--dir", "worker/migrations"]))
        let script = try String(
            contentsOf: package.appendingPathComponent("Config/cloudflare.config.ts"), encoding: .utf8)
        #expect(!script.contains("bindings.r2("))
    }

    @Test("provisionSocialWorker moves a site's deploy markers out of the repo before provisioning (#1960)")
    func provisionSocialWorkerMigratesDeployMarkers() async throws {
        // Regression for the review finding on #1976: `provisionSocialWorker` (the headless "turn
        // on social basics" App Intent/Shortcut) never ran `ExistingSiteMigration.runNoninteractively`
        // before provisioning, unlike `deploy(site:)`, so a site touched only through this Shortcut
        // kept its markers in `Source/`, where nothing reads them.
        let package = try temporaryPackage()
        defer { try? FileManager.default.removeItem(at: package) }
        let site = makeSite(name: "Blue Bottle Cafe", packageURL: package)
        let siteConfig = site.sourceDirectory.appendingPathComponent(".site-config")
        try "CF_WORKER_DEPLOYED=true\n".write(to: siteConfig, atomically: true, encoding: .utf8)
        let recorder = SocialWorkerRecorder()
        let ops = SiteOperations(factory: SocialWorkerFactory(recorder: recorder), store: throwawayStore())

        _ = await ops.provisionSocialWorker(site: site)

        #expect(try !String(contentsOf: siteConfig, encoding: .utf8).contains("CF_WORKER_DEPLOYED"))
        #expect(try SiteConfigStore.read(from: site.configDirectory).workerDeployed == true)
    }

    @Test("social worker provisioning maps missing folder grants to failed results")
    func socialWorkerProvisionNoGrant() async {
        let site = makeSite()
        let ops = SiteOperations(
            factory: SocialWorkerFactory(recorder: SocialWorkerRecorder()),
            store: throwawayStore(),
            socialWorkerAccess: { _, _, _ in
                throw SiteAccess.AccessError.noGrant("Portfolio has no folder grant.")
            }
        )

        let result = await ops.provisionSocialWorker(site: site)

        #expect(result == .failed(reason: "Portfolio has no folder grant.", exitCode: nil, resources: .init()))
    }

    @Test("social worker provisioning maps unexpected access errors to failed results")
    func socialWorkerProvisionGenericAccessError() async {
        let site = makeSite()
        let ops = SiteOperations(
            factory: SocialWorkerFactory(recorder: SocialWorkerRecorder()),
            store: throwawayStore(),
            socialWorkerAccess: { _, _, _ in
                throw TestAccessError()
            }
        )

        let result = await ops.provisionSocialWorker(site: site)

        #expect(result == .failed(reason: "could not resolve site access", exitCode: nil, resources: .init()))
    }

    @Test("social worker provisioning dialog reports success and resources")
    func socialWorkerProvisionSuccessDialog() {
        let result = SocialWorkerProvisionCommand.Result.succeeded(
            url: URL(string: "https://site.example.workers.dev")!,
            resources: .init(d1DatabaseID: "d1", kvNamespaceID: "kv"),
            duration: 1
        )
        #expect(
            SiteOperations.dialog(forSocialWorkerProvision: result)
                == "Social features are set up. Your site is at https://site.example.workers.dev. Already created on your Cloudflare account: a database and a data store."
        )
    }

    @Test("social worker provisioning blocked dialog preserves security gate wording")
    func socialWorkerProvisionBlockedDialog() {
        let failure = PreDeployCheck.ScanFailure(
            category: .exposedToken,
            message: "API key committed",
            file: "dist/index.html",
            remediation: "Remove it"
        )
        let result = SocialWorkerProvisionCommand.Result.blocked(
            failures: [failure],
            warnings: [],
            resources: .init(d1DatabaseID: "d1", kvNamespaceID: "kv", r2BucketName: "media")
        )
        let dialog = SiteOperations.dialog(forSocialWorkerProvision: result)
        #expect(dialog == "Setting up social features stopped: Anglesite's safety check found 1 issue to fix first. Already created on your Cloudflare account: a database, a data store, and file storage.")
        #expect(!dialog.lowercased().contains("force"))
        #expect(!dialog.lowercased().contains("override"))
    }

    @Test("social worker provisioning name-clash dialog names the taken name (#2291)")
    func socialWorkerProvisionWorkerNameConflictDialog() {
        let result = SocialWorkerProvisionCommand.Result.workerNameConflict(
            name: "taken-name", resources: .init(d1DatabaseID: "d1")
        )
        let dialog = SiteOperations.dialog(forSocialWorkerProvision: result)
        #expect(dialog.contains("taken-name"))
        #expect(dialog.contains("Anglesite will choose a free name"))
        #expect(dialog.contains("Already created on your Cloudflare account: a database."))
    }

    @Test("social worker provisioning failure dialog includes partial resources")
    func socialWorkerProvisionFailureDialog() {
        let result = SocialWorkerProvisionCommand.Result.failed(
            reason: "KV failed",
            exitCode: 1,
            resources: .init(d1DatabaseID: "d1")
        )
        #expect(
            SiteOperations.dialog(forSocialWorkerProvision: result)
                == "Setting up social features failed: KV failed. Already created on your Cloudflare account: a database."
        )
    }

    @Test("backup failure dialog surfaces the reason")
    func backupFailureDialog() {
        let dialog = SiteOperations.dialog(forBackup: .failed(reason: "push rejected", exitCode: 1))
        #expect(dialog == "Backup failed: push rejected")
    }

    @Test("audit failure dialog surfaces the reason")
    func auditFailureDialog() {
        let dialog = SiteOperations.dialog(forAudit: .failed(reason: "config missing", exitCode: 1, logTail: []))
        #expect(dialog == "Anglesite couldn't check this site: config missing")
    }

    @Test("headless deploy with a settings-activated worker routes through provision and persists lastDeployedWorkerIDs")
    func headlessDeployWithActiveWorkerPersistsState() async throws {
        let package = try temporaryPackage()
        defer { try? FileManager.default.removeItem(at: package) }
        let site = makeSite(name: "Blue Bottle Cafe", packageURL: package)
        let configStore = SiteConfigStore(configDirectory: site.configDirectory)
        try await configStore.save(SiteSettings(activeWorkerIDs: ["indieauth"]))

        let recorder = SocialWorkerRecorder()
        let ops = SiteOperations(factory: SocialWorkerFactory(recorder: recorder), store: throwawayStore())

        let result = await ops.deploy(site: site)

        guard case .succeeded = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        let saved = try await configStore.load()
        #expect(saved.lastDeployedWorkerIDs == ["indieauth"])
    }

    /// #1263 final review finding 1: this headless path (App Intents/Shortcuts/Siri) used to call
    /// `provision()` with no `activityPubActorType`/`moderators` at all — since `persistConfig`
    /// regenerates `cloudflare.config.ts` from scratch on every deploy, a community correctly deployed
    /// once via the GUI then re-deployed headlessly silently reverted to a Person actor with no
    /// moderators, and `communityActorURL` was never written by this path either. Confirms both
    /// are now threaded through, mirroring `DeployModel.runDeploy`'s GUI-path wiring.
    /// Also covers the "Moved from" list (#2568), which this path reads from `.site-config` itself.
    @Test("headless deploy of a hosted community composes a Group actor with moderators and persists communityActorURL")
    func headlessDeployOfHostedCommunityComposesGroupActor() async throws {
        let package = try temporaryPackage()
        defer { try? FileManager.default.removeItem(at: package) }
        let site = makeSite(name: "Birding Club", packageURL: package)
        let configStore = SiteConfigStore(configDirectory: site.configDirectory)
        try await configStore.save(SiteSettings(
            activeWorkerIDs: ["activitypub"],
            moderators: ["https://mastodon.social/users/mod"]
        ))
        let siteConfigContents = SiteConfigFile.upsert([
            ("SITE_TYPE", SiteType.community.rawValue),
            (MovedFromAccounts.configKey, "https://old.example/users/club"),
        ], into: "")
        try siteConfigContents.write(
            to: site.sourceDirectory.appendingPathComponent(WebsiteAnalyticsAsset.configRelativePath),
            atomically: true,
            encoding: .utf8
        )

        let recorder = SocialWorkerRecorder()
        let ops = SiteOperations(
            factory: SocialWorkerFactory(recorder: recorder),
            store: throwawayStore(),
            socialWorkerAccess: { site, store, body in try await SiteAccess.withScopedAccess(to: site, in: store, body) },
            cachedWorkerCatalog: { [self.descriptor(id: "activitypub")] }
        )

        let result = await ops.deploy(site: site)

        guard case .succeeded = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        let workerConfig = try String(
            contentsOf: site.configDirectory.appendingPathComponent("cloudflare.config.ts"), encoding: .utf8)
        #expect(workerConfig.contains(#"AP_ACTOR_TYPE: bindings.text("Group")"#))
        #expect(workerConfig.contains(#"AP_MODERATORS: bindings.text("https://mastodon.social/users/mod")"#))
        #expect(workerConfig.contains(#"AP_ALSO_KNOWN_AS: bindings.text("https://old.example/users/club")"#))

        let saved = try await configStore.load()
        #expect(saved.communityActorURL == URL(string: "https://blue-bottle-cafe.example.workers.dev/users/site"))
    }

    /// #2606: `SiteOperations.deploy` (Shortcuts, Siri, AppleScript) did not pass the settings below,
    /// so a publish that finished on this path would remove them from the live Worker.
    @Test("headless deploy publishes the site's Fediverse, address and inbox settings (#2606)")
    func headlessDeployPublishesPerSiteSettings() async throws {
        let package = try temporaryPackage()
        defer { try? FileManager.default.removeItem(at: package) }
        let site = makeSite(name: "Blue Bottle Cafe", packageURL: package)
        let configStore = SiteConfigStore(configDirectory: site.configDirectory)
        try await configStore.save(SiteSettings(
            displayName: "Alice's Cafe",
            activeWorkerIDs: ["activitypub", "webmention", "micropub"],
            provisionedWorkerResources: .init(
                d1DatabaseID: "d1-id", kvNamespaceID: "kv-id", r2BucketName: "cafe-media", queueName: "cafe-webmention",
                inboxKVNamespaceID: "inbox-kv-id", inboxAccountID: "account-id"),
            inboxCaptureEnabled: true
        ))
        try """
        SITE_URL=https://cafe.example
        AP_USERNAME=alice
        AP_ICON=/images/alice.jpg
        AP_ACTOR_SLUG=amy
        AP_SHARED_INBOX=true
        INDIEAUTH_BEARER_TOKENS_SINCE=2026-12-23T23:45:00Z
        AP_PUBLISHED=2020-10-21T00:00:00Z

        """.write(
            to: site.sourceDirectory.appendingPathComponent(WebsiteAnalyticsAsset.configRelativePath),
            atomically: true, encoding: .utf8)
        try DomainConfigStore(sourceDirectory: site.sourceDirectory).save(
            DomainConfig(email: .init(inboxForwardAddress: "alice@cafe.example")))
        let ops = SiteOperations(
            factory: SocialWorkerFactory(recorder: SocialWorkerRecorder()),
            store: throwawayStore(),
            socialWorkerAccess: { site, store, body in try await SiteAccess.withScopedAccess(to: site, in: store, body) },
            cachedWorkerCatalog: {
                ["activitypub", "webmention", "micropub"].map { self.descriptor(id: $0) }
            }
        )

        let result = await ops.deploy(site: site)

        guard case .succeeded = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        let script = try String(
            contentsOf: site.configDirectory.appendingPathComponent("cloudflare.config.ts"), encoding: .utf8)
        #expect(script.contains(#"AP_USERNAME: bindings.text("alice")"#))
        #expect(script.contains(#"AP_DISPLAY_NAME: bindings.text("Alice's Cafe")"#))
        #expect(script.contains(#"AP_ICON: bindings.text("/images/alice.jpg")"#))
        #expect(script.contains(#"AP_ACTOR_SLUG: bindings.text("amy")"#))
        #expect(script.contains(#"AP_SHARED_INBOX: bindings.text("true")"#))
        #expect(script.contains(#"INDIEAUTH_BEARER_TOKENS_SINCE: bindings.text("2026-12-23T23:45:00Z")"#))
        #expect(script.contains(#"AP_PUBLISHED: bindings.text("2020-10-21T00:00:00Z")"#))
        #expect(script.contains(#"SITE_URL: bindings.text("https://cafe.example")"#))
        #expect(script.contains("inbox-kv-id"))
        #expect(script.contains(#"INBOX_FORWARD_EMAIL: bindings.text("alice@cafe.example")"#))
        // The baselines the next publish compares the handle and the address against.
        #expect(try await configStore.load().lastDeployedAPUsername == "alice")
        #expect(try await configStore.load().lastDeployedAPActorSlug == "amy")
    }

    @Test("headless deploy creates the webmention Queue")
    func headlessDeployCreatesWebmentionQueue() async throws {
        let package = try temporaryPackage()
        defer { try? FileManager.default.removeItem(at: package) }
        let site = makeSite(name: "Blue Bottle Cafe", packageURL: package)
        let configStore = SiteConfigStore(configDirectory: site.configDirectory)
        try await configStore.save(SiteSettings(activeWorkerIDs: ["webmention"]))
        let recorder = SocialWorkerRecorder()
        let ops = SiteOperations(
            factory: SocialWorkerFactory(recorder: recorder),
            store: throwawayStore(),
            socialWorkerAccess: { site, store, body in try await SiteAccess.withScopedAccess(to: site, in: store, body) },
            cachedWorkerCatalog: { [self.descriptor(id: "webmention")] }
        )

        let result = await ops.deploy(site: site)

        guard case .succeeded = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        #expect(await recorder.arguments.contains(["queues", "create", "--queue-name", "blue-bottle-cafe-webmention"]))
    }

    @Test("headless deploy stops before a handle change that would disconnect followers (#2606)")
    func headlessDeployStopsAtUnconfirmedHandleChange() async throws {
        let package = try temporaryPackage()
        defer { try? FileManager.default.removeItem(at: package) }
        let site = makeSite(name: "Blue Bottle Cafe", packageURL: package)
        let configStore = SiteConfigStore(configDirectory: site.configDirectory)
        try await configStore.save(SiteSettings(activeWorkerIDs: ["activitypub"], lastDeployedAPUsername: "alice"))
        // A synced post means the actor has federated, with no network lookup.
        try ActivityPubOutboxLedger(entries: [
            .init(canonicalURL: "https://cafe.example/hello/", activityID: "a1", syncedAt: Date(timeIntervalSince1970: 0)),
        ]).save(to: site.configDirectory)
        let siteConfig = site.sourceDirectory.appendingPathComponent(WebsiteAnalyticsAsset.configRelativePath)
        try "AP_USERNAME=bob\n".write(to: siteConfig, atomically: true, encoding: .utf8)
        let recorder = SocialWorkerRecorder()
        let ops = SiteOperations(
            factory: SocialWorkerFactory(recorder: recorder),
            store: throwawayStore(),
            socialWorkerAccess: { site, store, body in try await SiteAccess.withScopedAccess(to: site, in: store, body) },
            cachedWorkerCatalog: { [self.descriptor(id: "activitypub", d1: false, kv: false)] }
        )

        guard case .failed(let reason, _) = await ops.deploy(site: site) else {
            Issue.record("expected the publish to stop")
            return
        }
        #expect(reason.contains("from @alice to @bob"))
        #expect(await recorder.ran(.build) == false)

        // The owner confirmed this change in the app, so the same publish goes ahead.
        try await configStore.update { $0.activityPubHandleRenameAcknowledged = "bob" }
        guard case .succeeded = await ops.deploy(site: site) else {
            Issue.record("expected success after the owner confirmed the change")
            return
        }
        #expect(try await configStore.load().lastDeployedAPUsername == "bob")
    }

    @Test("headless deploy stops before a change of the actor's address (#2684)")
    func headlessDeployStopsAtActorAddressChange() async throws {
        let package = try temporaryPackage()
        defer { try? FileManager.default.removeItem(at: package) }
        let site = makeSite(name: "Blue Bottle Cafe", packageURL: package)
        try await SiteConfigStore(configDirectory: site.configDirectory).save(SiteSettings(
            activeWorkerIDs: ["activitypub"], lastDeployedAPUsername: "alice", lastDeployedAPActorSlug: "alice"))
        // With no known site address the followers can't be looked up, so it stops without a network.
        try "AP_USERNAME=alice\n".write(
            to: site.sourceDirectory.appendingPathComponent(WebsiteAnalyticsAsset.configRelativePath),
            atomically: true, encoding: .utf8)
        let recorder = SocialWorkerRecorder()
        let ops = SiteOperations(
            factory: SocialWorkerFactory(recorder: recorder),
            store: throwawayStore(),
            socialWorkerAccess: { site, store, body in try await SiteAccess.withScopedAccess(to: site, in: store, body) },
            cachedWorkerCatalog: { [self.descriptor(id: "activitypub", d1: false, kv: false)] }
        )

        guard case .failed(let reason, _) = await ops.deploy(site: site) else {
            Issue.record("expected the publish to stop")
            return
        }
        #expect(reason.contains("from /users/alice to /users/site"))
        #expect(await recorder.ran(.build) == false)
    }

    @Test("headless deploy resolves the Worker name from CF_PROJECT_NAME before deriving from the site's display name")
    func headlessDeployUsesConfiguredProjectNameOverDerivedSlug() async throws {
        let package = try temporaryPackage()
        defer { try? FileManager.default.removeItem(at: package) }
        let site = makeSite(name: "Blue Bottle Cafe", packageURL: package)
        let configStore = SiteConfigStore(configDirectory: site.configDirectory)
        try await configStore.save(SiteSettings(activeWorkerIDs: ["indieauth"]))

        // Simulate a #740 worker-name-conflict rename: `.site-config` already records a Worker
        // name that differs from what `SiteSlug.derive(from: site.name)` would produce. A naive
        // re-derivation would silently revert the rename on every subsequent deploy.
        let siteConfigContents = SiteConfigFile.upsert([("CF_PROJECT_NAME", "renamed-worker")], into: "")
        try siteConfigContents.write(
            to: site.sourceDirectory.appendingPathComponent(WebsiteAnalyticsAsset.configRelativePath),
            atomically: true,
            encoding: .utf8
        )

        let recorder = SocialWorkerRecorder()
        let ops = SiteOperations(
            factory: SocialWorkerFactory(recorder: recorder),
            store: throwawayStore(),
            socialWorkerAccess: { site, store, body in try await SiteAccess.withScopedAccess(to: site, in: store, body) },
            cachedWorkerCatalog: { [self.descriptor(id: "indieauth")] }
        )

        let result = await ops.deploy(site: site)

        guard case .succeeded = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        #expect(await recorder.arguments == [
            ["d1", "create", "--name", "renamed-worker-social"],
            ["kv", "namespaces", "create", "--title", "renamed-worker-social"],
            ["workers", "secrets", "list", "--worker", "renamed-worker"],
            ["d1", "migrations", "apply", "d1-id", "--dir", "worker/migrations"],
        ])
    }

    @Test("headless deploy forwards active /.well-known/ route claims into the deploy spine's collision check (#934)")
    func headlessDeployForwardsWellKnownDynamicClaimsToDeployer() async throws {
        // `wellKnownDynamicClaims` is consumed entirely inside `DeployCommand.deploy`'s own #744
        // collision merge — it's never threaded into anything the executor's `run(step:...)` can
        // observe directly (there's no separate "deploy call" to record anymore now that
        // `provision()` drives a real `DeployCommand` spine). So the only way to prove the
        // headless path (App Intents/Shortcuts/Siri, #934) actually forwards the active worker's
        // route claim — matching `DeployModel.runDeploy`'s GUI-path wiring (#744/#746) — is to
        // plant a colliding runtime reservation at the exact same suffix and confirm the deploy
        // blocks: that's only possible if the claim genuinely reached the merge. Mirrors
        // `DeployCommandTests.wellKnownDynamicRuntimeCollisionBlocks` and
        // `SocialWorkerProvisionCommandTests.forwardsWellKnownDynamicClaimsToDeployer`, which use
        // the same technique for the same reason.
        let package = try temporaryPackage()
        defer { try? FileManager.default.removeItem(at: package) }
        let site = makeSite(name: "Blue Bottle Cafe", packageURL: package)
        let configStore = SiteConfigStore(configDirectory: site.configDirectory)
        try await configStore.save(SiteSettings(activeWorkerIDs: ["webfinger"]))

        let webfingerRoute = WorkerRouteClaim(
            path: "/.well-known/webfinger", match: .exact, methods: ["GET"], handler: "webfinger")
        let webfingerWorker = WorkerDescriptor(
            id: "webfinger", displayName: "webfinger", description: "test fixture", group: "social",
            binding: .settingsActivated, resources: .init(needsD1: false, needsKV: false, needsR2: false),
            routes: [webfingerRoute]
        )

        let recorder = SocialWorkerRecorder()
        await recorder.withRuntimeClaims([RuntimeOwnedPathClaim(
            id: "webfinger-collision", owner: "some-other-owner", path: "webfinger", match: .exact,
            capability: "test collision")])
        let ops = SiteOperations(
            factory: SocialWorkerFactory(recorder: recorder),
            store: throwawayStore(),
            socialWorkerAccess: { site, store, body in try await SiteAccess.withScopedAccess(to: site, in: store, body) },
            cachedWorkerCatalog: { [webfingerWorker] }
        )

        let result = await ops.deploy(site: site)

        guard case .blocked(let failures, _) = result else {
            Issue.record("expected .blocked once the forwarded webfinger claim collides with the planted runtime reservation, got \(result)")
            return
        }
        #expect(failures.first?.category == .wellKnownCollision)
        #expect(await recorder.ran(.build) == false, "the collision must block before any build/provisioning work runs")
    }

    @Test("headless deploy with no activated workers still deploys through the plain static path")
    func headlessDeployWithNoActiveWorkers() async throws {
        let package = try temporaryPackage()
        defer { try? FileManager.default.removeItem(at: package) }
        let site = makeSite(name: "Blue Bottle Cafe", packageURL: package)
        let recorder = SocialWorkerRecorder()
        let ops = SiteOperations(factory: SocialWorkerFactory(recorder: recorder), store: throwawayStore())

        let result = await ops.deploy(site: site)

        guard case .succeeded = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        #expect(await recorder.arguments.isEmpty)
    }

    @Test("a headless publish over an earlier version is recorded, so the site stops counting as gone back (#2604)")
    func headlessDeployAfterGoingBackIsRecorded() async throws {
        let package = try temporaryPackage()
        defer { try? FileManager.default.removeItem(at: package) }
        let site = makeSite(name: "Blue Bottle Cafe", packageURL: package)
        try FileManager.default.createDirectory(at: site.configDirectory, withIntermediateDirectories: true)
        let queue = InvisiblePublishQueue(
            configDirectory: site.configDirectory, publisher: { .deferred(reason: "not in this test") })
        await queue.start(isOnline: false)
        await queue.pause()
        let history = PublishHistoryStore(configDirectory: site.configDirectory)
        let earlier = Date(timeIntervalSince1970: 1_700_000_000)
        try await history.append(PublishHistoryEntry(
            versionID: "v1", deploymentID: "d-v1", publishedAt: earlier, origin: .edit))
        try await history.append(PublishHistoryEntry(
            versionID: "v2", deploymentID: "d-v2", publishedAt: earlier + 60, origin: .wentBack, restoredFrom: "v1"))
        let publishHistoryRecorder = PublishHistoryRecorder(
            latestDeployment: { _, _, _ in
                WorkerDeploymentSummary(deploymentID: "d-v3", versionID: "v3", createdOn: Date())
            },
            sessionNeedsFiles: { _, _, _, _ in false },
            sleep: { _ in })
        let ops = SiteOperations(
            factory: SocialWorkerFactory(
                recorder: SocialWorkerRecorder(), publishHistoryRecorder: publishHistoryRecorder),
            store: throwawayStore())
        #expect(await ops.earlierVersionOnShow(site: site) != nil)

        let result = await ops.deploy(site: site)

        guard case .succeeded = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        // Read from disk again: the publish wrote through its own store.
        let newest = await PublishHistoryStore(configDirectory: site.configDirectory).entries().last
        #expect(newest?.versionID == "v3")
        #expect(newest?.origin == .manual)
        #expect(await ops.earlierVersionOnShow(site: site) == nil)
    }

    @Test("the live factory's publishes are recorded in the publish history (#2604)")
    func liveFactoryRecordsPublishes() {
        #expect(LiveCommandFactory().socialWorkerProvision().publishHistoryRecorder != nil)
        // The same goes for the old posts at their old address (#2693).
        #expect(LiveCommandFactory().socialWorkerProvision().oldAddressPublisher != nil)
    }

    @Test("headless deploy backfills SECURITY_TXT_MODE before the deploy proceeds (#745)")
    func headlessDeployBackfillsSecurityTxtMode() async throws {
        let package = try temporaryPackage()
        defer { try? FileManager.default.removeItem(at: package) }
        let site = makeSite(name: "Blue Bottle Cafe", packageURL: package)
        try "SECURITY_CONTACT=security@example.com\n".write(
            to: site.sourceDirectory.appendingPathComponent(".site-config"),
            atomically: true, encoding: .utf8
        )
        let ops = SiteOperations(factory: SocialWorkerFactory(recorder: SocialWorkerRecorder()), store: throwawayStore())

        let result = await ops.deploy(site: site)

        guard case .succeeded = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        let config = try String(contentsOf: site.sourceDirectory.appendingPathComponent(".site-config"), encoding: .utf8)
        #expect(config.contains("SECURITY_TXT_MODE=generated"))
    }

    @Test("#1821 final review finding 1: a partial provisioning failure persists resources so a retry doesn't re-create them")
    func partialProvisioningFailurePersistsResourcesForResumableRetry() async throws {
        // Root cause: `SiteSettings.provisionedWorkerResources` used to be persisted only on
        // `.succeeded`. That setting is the ONLY source
        // of truth for "what's already been created" — so a KV-create failure after D1 succeeded
        // used to leave nothing persisted, and a retry would re-issue `d1 create` against a
        // database that already exists on the account.
        let package = try temporaryPackage()
        defer { try? FileManager.default.removeItem(at: package) }
        let site = makeSite(name: "Blue Bottle Cafe", packageURL: package)
        let configStore = SiteConfigStore(configDirectory: site.configDirectory)
        try await configStore.save(SiteSettings(activeWorkerIDs: ["indieauth"]))

        let recorder = FlakyKVRecorder()
        let ops = SiteOperations(
            factory: FlakyKVFactory(recorder: recorder),
            store: throwawayStore(),
            socialWorkerAccess: { site, store, body in try await SiteAccess.withScopedAccess(to: site, in: store, body) },
            cachedWorkerCatalog: { [self.descriptor(id: "indieauth")] }
        )

        // First attempt: D1 create succeeds, KV create fails (a transient cf error) — the
        // exact partial-failure shape this finding is about.
        let firstResult = await ops.deploy(site: site)
        guard case .failed = firstResult else {
            Issue.record("expected the first attempt to fail at the KV step, got \(firstResult)")
            return
        }
        let afterFirstAttempt = try await configStore.load()
        #expect(
            afterFirstAttempt.provisionedWorkerResources?.d1DatabaseID == "d1-id",
            "the D1 id created before the KV failure must survive the failed outcome"
        )
        #expect(afterFirstAttempt.provisionedWorkerResources?.kvNamespaceID == nil)

        // Second attempt (a retry, e.g. the owner pressing Deploy again): must resume from the
        // persisted D1 id rather than re-issuing `d1 create` against a database that already
        // exists on the Cloudflare account.
        let secondResult = await ops.deploy(site: site)
        guard case .succeeded = secondResult else {
            Issue.record("expected the retry to succeed once KV create stops failing, got \(secondResult)")
            return
        }
        let d1CreateCalls = await recorder.arguments.filter { $0 == ["d1", "create", "--name", "blue-bottle-cafe-social"] }
        #expect(d1CreateCalls.count == 1, "a resumed retry must not re-issue `d1 create` for a resource already known")
        let kvCreateCalls = await recorder.arguments.filter { $0 == ["kv", "namespaces", "create", "--title", "blue-bottle-cafe-social"] }
        #expect(kvCreateCalls.count == 2, "KV create is retried since it never succeeded on the first attempt")

        let afterSecondAttempt = try await configStore.load()
        #expect(afterSecondAttempt.provisionedWorkerResources?.d1DatabaseID == "d1-id")
        #expect(afterSecondAttempt.provisionedWorkerResources?.kvNamespaceID == "kv-id")
    }

    @Test("headless deploy still reports coarse progress milestones through onProgress")
    func headlessDeployReportsProgress() async throws {
        let package = try temporaryPackage()
        defer { try? FileManager.default.removeItem(at: package) }
        let site = makeSite(name: "Blue Bottle Cafe", packageURL: package)
        let ops = SiteOperations(factory: SocialWorkerFactory(recorder: SocialWorkerRecorder()), store: throwawayStore())
        let seen = HeadlessDeployProgressRecorder()

        _ = await ops.deploy(site: site, onProgress: { progress in Task { await seen.record(progress) } })
        // onProgress fires synchronously inside deployWithWorkerComposition, but the recorder hop
        // above is async — give it a beat to land before asserting.
        while await seen.progresses.count < 2 { await Task.yield() }

        let progresses = await seen.progresses
        #expect(progresses.contains(.deployBuilding))
        #expect(progresses.contains(.deployDeploying))
    }
}

/// Fakes `SocialWorkerProvisionCommand`'s `executor:` seam directly (rather than the old
/// `runner:`/`deployer:` closures) so the many `deploy()`/`provisionSocialWorker()` tests above
/// that share this recorder keep observing the same `d1`/`kv` argv, now
/// exercised through the real `DeployCommand` spine (`.build`/`.preflight`/`.deploy` all run
/// for real, scripted here to succeed) instead of a canned deployer closure.
private actor SocialWorkerRecorder: DeployExecutor {
    private var seenArguments: [[String]] = []
    private var seenSteps: [String] = []
    private var runtimeClaims: [RuntimeOwnedPathClaim] = []

    var arguments: [[String]] { seenArguments }

    /// Plants a runtime-reported `.well-known` ownership claim `reportOwnedPathClaims()` returns
    /// on every subsequent call — lets a test prove a dynamic claim genuinely reached
    /// `DeployCommand.deploy`'s #744 collision merge by colliding it against a claim at the same
    /// path (mirrors `DeployCommandTests.swift`'s `FakeExecutor.withRuntimeClaims`).
    func withRuntimeClaims(_ claims: [RuntimeOwnedPathClaim]) {
        runtimeClaims = claims
    }

    func reportOwnedPathClaims() async -> [RuntimeOwnedPathClaim] {
        runtimeClaims
    }

    private func key(_ step: DeployStep) -> String {
        switch step {
        case .build: return "build"
        case .preflight: return "preflight"
        case .deploy: return "deploy"
        case .bundleUpload: return "bundleUpload"
        case .githubPagesPublish: return "githubPagesPublish"
        case .cfSubcommand(let args): return "cfSubcommand:\(args.joined(separator: " "))"
        }
    }

    /// Whether `step` actually ran through `run(step:...)` — used where a test needs to confirm
    /// the deploy stage was (or wasn't) reached, the equivalent of the old `deployCalls.isEmpty`
    /// check against a fake `deployer` closure.
    func ran(_ step: DeployStep) -> Bool {
        seenSteps.contains(key(step))
    }

    func run(step: DeployStep, siteDirectory: URL, environment: [String: String], source: String) async -> DeployStepResult {
        seenSteps.append(key(step))
        switch step {
        case .build:
            return DeployStepResult(exitCode: 0, output: "")
        case .preflight:
            return DeployStepResult(exitCode: 0, output: #"{"version":1,"ok":true,"failures":[],"warnings":[]}"#)
        case .deploy:
            return DeployStepResult(exitCode: 0, output: "Published site (0.1 sec)\n  https://blue-bottle-cafe.example.workers.dev")
        case .bundleUpload, .githubPagesPublish:
            return DeployStepResult(exitCode: 0, output: "")
        case .cfSubcommand(let args):
            seenArguments.append(args)
            if args.first == "d1" {
                return DeployStepResult(exitCode: 0, output: #"{"uuid":"d1-id"}"#)
            }
            if args.first == "kv" {
                return DeployStepResult(exitCode: 0, output: #"{"id":"kv-id"}"#)
            }
            if args.first == "queues" {
                return DeployStepResult(exitCode: 0, output: "")
            }
            if args.prefix(3) == ["workers", "secrets", "list"] {
                // The Worker already has the secrets for signing in (#2707).
                return DeployStepResult(
                    exitCode: 0, output: #"[{"name":"TOKEN_SIGNING_KEY"},{"name":"INDIEAUTH_OWNER_PASSWORD"}]"#)
            }
            return DeployStepResult(exitCode: 127, output: "unexpected arguments \(args)")
        }
    }
}

/// Fakes `SocialWorkerProvisionCommand`'s `executor:` seam so `partialProvisioningFailurePersistsResourcesForResumableRetry`
/// can script a KV-namespace-create failure on its first attempt only, succeeding on any later
/// attempt — reproducing the exact partial-provisioning-failure shape #1821's final review
/// finding 1 is about (D1 already created, KV still pending).
private actor FlakyKVRecorder: DeployExecutor {
    private var kvAttempts = 0
    private var seenArguments: [[String]] = []

    var arguments: [[String]] { seenArguments }

    func reportOwnedPathClaims() async -> [RuntimeOwnedPathClaim] { [] }

    func run(step: DeployStep, siteDirectory: URL, environment: [String: String], source: String) async -> DeployStepResult {
        switch step {
        case .build:
            return DeployStepResult(exitCode: 0, output: "")
        case .preflight:
            return DeployStepResult(exitCode: 0, output: #"{"version":1,"ok":true,"failures":[],"warnings":[]}"#)
        case .deploy:
            return DeployStepResult(exitCode: 0, output: "Published site (0.1 sec)\n  https://blue-bottle-cafe.example.workers.dev")
        case .bundleUpload, .githubPagesPublish:
            return DeployStepResult(exitCode: 0, output: "")
        case .cfSubcommand(let args):
            seenArguments.append(args)
            if args.first == "d1" {
                if args.dropFirst().first == "create" {
                    return DeployStepResult(exitCode: 0, output: #"{"uuid":"d1-id"}"#)
                }
                // AUTH_DB migration — always succeeds once reached.
                return DeployStepResult(exitCode: 0, output: "")
            }
            if args.first == "kv" {
                kvAttempts += 1
                if kvAttempts == 1 {
                    return DeployStepResult(exitCode: 1, output: "kv namespace create: transient network error")
                }
                return DeployStepResult(exitCode: 0, output: #"{"id":"kv-id"}"#)
            }
            if args.prefix(3) == ["workers", "secrets", "list"] {
                // The Worker already has the secrets for signing in (#2707).
                return DeployStepResult(
                    exitCode: 0, output: #"[{"name":"TOKEN_SIGNING_KEY"},{"name":"INDIEAUTH_OWNER_PASSWORD"}]"#)
            }
            return DeployStepResult(exitCode: 127, output: "unexpected arguments \(args)")
        }
    }
}

private struct FlakyKVFactory: CommandFactory {
    let recorder: FlakyKVRecorder

    func deploy() -> DeployCommand { DeployCommand() }
    func backup() -> BackupCommand { BackupCommand(runner: { _, _ in .init(stdout: "", stderr: "", exitCode: 1) }, streamer: { _, _, _ in (1, "") }, gate: .passing) }
    func audit() -> AuditCommand {
        AuditCommand(
            executor: HostAuditExecutor(resolveCommand: { _ in { _ in .unavailable(reason: "noop") } }),
            runners: []
        )
    }
    func socialWorkerProvision() -> SocialWorkerProvisionCommand {
        SocialWorkerProvisionCommand(tokenSource: { "token" }, executor: recorder, signInSecretStore: InMemorySecretStore(), workerScriptNamesSource: { _ in [] })
    }
}

private struct TestAccessError: LocalizedError, Sendable {
    var errorDescription: String? { "could not resolve site access" }
}

// Named distinctly from `DeployCommandProgressTests.ProgressRecorder` (an internal,
// non-private, lock-based type in the same test target) to avoid a same-module name clash.
private actor HeadlessDeployProgressRecorder {
    private(set) var progresses: [OperationProgress] = []
    func record(_ progress: OperationProgress) { progresses.append(progress) }
}

private struct SocialWorkerFactory: CommandFactory {
    let recorder: SocialWorkerRecorder
    /// `nil` records nothing, as in every test that isn't about the publish history.
    var publishHistoryRecorder: PublishHistoryRecorder?

    func deploy() -> DeployCommand { DeployCommand() }
    func backup() -> BackupCommand { BackupCommand(runner: { _, _ in .init(stdout: "", stderr: "", exitCode: 1) }, streamer: { _, _, _ in (1, "") }, gate: .passing) }
    func audit() -> AuditCommand {
        AuditCommand(
            executor: HostAuditExecutor(resolveCommand: { _ in { _ in .unavailable(reason: "noop") } }),
            runners: []
        )
    }
    func socialWorkerProvision() -> SocialWorkerProvisionCommand {
        SocialWorkerProvisionCommand(
            tokenSource: { "token" },
            executor: recorder,
            signInSecretStore: InMemorySecretStore(),
            workerScriptNamesSource: { _ in [] },
            // The recorder needs an account; no test here should ask Cloudflare for one.
            accountIDSource: publishHistoryRecorder == nil
                ? SocialWorkerProvisionCommand.defaultAccountIDSource : { _ in "account" },
            publishHistoryRecorder: publishHistoryRecorder
        )
    }
}
