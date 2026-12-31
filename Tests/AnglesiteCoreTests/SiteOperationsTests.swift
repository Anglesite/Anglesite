import Testing
import Foundation
@testable import AnglesiteCore

/// `SiteOperations` core + dialog mapping. The command actors are faked through their existing
/// closure seams, so these tests verify the Result→dialog behavior without spawning anything.
struct SiteOperationsTests {

    /// A backup whose `git` is scripted (via the `runner` seam) to land on a clean feature branch,
    /// so its result is `.noChanges`.
    private static func cleanBackup() -> BackupCommand {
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

    private func finding(_ severity: AuditReport.Finding.Severity) -> AuditReport.Finding {
        AuditReport.Finding(
            category: .seo, severity: severity, title: "t", detail: "d",
            remediation: nil, location: nil
        )
    }

    @Test("backup on a clean feature branch maps to a 'no changes' dialog")
    func backupNoChanges() async {
        let ops = SiteOperations(
            store: throwawayStore(), openSites: OpenSitePublisherRegistry(), backupCommand: Self.cleanBackup)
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

    @Test("a sign-in that can't be read points at the sign-in in Settings")
    func deployUnreadableSignInDialog() {
        let dialog = SiteOperations.dialog(
            forDeploy: .failed(reason: "couldn't read Cloudflare API token: keychain locked", exitCode: nil))
        #expect(dialog.contains("Sign in again in Settings ▸ Advanced"))
    }

    @Test("a sign-in that Cloudflare refused asks the owner to sign in, without the technical reason")
    func deployRefusedSignInDialog() {
        let dialog = SiteOperations.dialog(
            forDeploy: .failed(reason: "Cloudflare refused the saved sign-in: unauthorized", exitCode: nil))
        #expect(dialog.contains("Nothing was published"))
        #expect(dialog.hasSuffix("choose Publish Site to sign in."))
        #expect(!dialog.contains("unauthorized"))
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
}
