import Foundation
import Testing
import AnglesiteCore
@testable import AnglesiteAppCore

/// The app-side half of #1963 (D1): every owner-facing summary `OwnerFacingCopy` produces must
/// be free of the vocabulary `scripts/check-localization-catalog.sh` forbids, and the raw
/// reason must survive in `detail` for the Details disclosure.
@Suite("OwnerFacingCopy")
struct OwnerFacingCopyTests {
    /// Mirrors OWNER_VOCABULARY in scripts/check-localization-catalog.sh.
    private static let forbidden = try! NSRegularExpression(
        pattern: #"\bgit\b|\bcommit(?:s|ted|ting)?\b|\bpush(?:es|ed|ing)?\b|\bpull(?:s|ed|ing)?\b|\bbranch(?:es)?\b|\bSHA\b|packfile|\bbundles?\b|\bnpm\b|\bsemver\b|package\.json|\bwrangler\b|\bMCP\b|\bdev[ -]server\b|\bAstro\b|\.git\b|\.json\b|\.toml\b|\bSource/|\bConfig/|\bexit code\b|\(exit "#,
        options: [.caseInsensitive]
    )

    private static func usesForbiddenVocabulary(_ text: String) -> Bool {
        forbidden.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static let syncReasons = [
        "waiting for iCloud to finish syncing this site's history before pushing.",
        "this site has no commits yet — nothing to sync.",
        "the working tree has uncommitted changes — commit them before syncing.",
        "the repo is in a detached-HEAD state — check out a branch before syncing.",
        "couldn't merge sync/main into main: conflicts",
        "the artifact's packfile is corrupt: missing the packfile's \"PACK\" signature",
        "couldn't write the sync artifact into the package: disk full",
        "couldn't fetch the synced history: timeout",
        "something entirely new happened",
    ]

    @Test("sync summaries never use tool vocabulary and keep the raw reason as detail", arguments: syncReasons)
    func syncSummaryIsOwnerPhrased(reason: String) {
        let failure = OwnerFacingCopy.sync(reason: reason)
        #expect(!failure.summary.isEmpty)
        #expect(!Self.usesForbiddenVocabulary(failure.summary), "summary leaked vocabulary: \(failure.summary)")
        #expect(failure.detail == reason)
    }

    private static let backupReasons: [(String, Int32?)] = [
        ("this site isn't a git repository — run `git init` and add an `origin` remote", nil),
        ("`git push` failed (exit 128): fatal: unable to access", 128),
        ("`git commit` failed (exit 128): Author identity unknown", 128),
        ("`git status` exited 128", 128),
        ("backup canceled", nil),
        ("mystery", 7),
    ]

    @Test("backup summaries never use tool vocabulary; the exit code moves to detail", arguments: backupReasons)
    func backupSummaryIsOwnerPhrased(reason: String, exitCode: Int32?) throws {
        let failure = OwnerFacingCopy.backup(reason: reason, exitCode: exitCode)
        #expect(!failure.summary.isEmpty)
        #expect(!Self.usesForbiddenVocabulary(failure.summary), "summary leaked vocabulary: \(failure.summary)")
        if reason == "backup canceled" {
            #expect(failure.detail == nil)
        } else {
            let detail = try #require(failure.detail)
            #expect(detail.hasPrefix(reason))
            if let exitCode, !reason.contains("\(exitCode)") {
                #expect(detail.contains("exit code \(exitCode)"))
            }
        }
    }

    @Test("operation summaries translate the build/deploy shapes and pass owner-phrased reasons through")
    func operationSummaries() {
        let build = OwnerFacingCopy.operation(reason: "npm run build failed (exit 1)", exitCode: 1)
        #expect(!Self.usesForbiddenVocabulary(build.summary))
        #expect(build.detail == "npm run build failed (exit 1)")

        let deploy = OwnerFacingCopy.operation(reason: "cf deploy exited with code 1", exitCode: 1)
        #expect(!Self.usesForbiddenVocabulary(deploy.summary))
        #expect(deploy.detail == "cf deploy exited with code 1")

        // Regression (#1963 review): a "the deploy likely succeeded" outcome must not read as a
        // rejection on the primary surface.
        let unconfirmedReason = "cf deploy exited successfully (code 0), but no deployed URL could be found in its output — the deploy likely succeeded; check the deploy log for the URL"
        let unconfirmed = OwnerFacingCopy.operation(reason: unconfirmedReason, exitCode: 0)
        #expect(!Self.usesForbiddenVocabulary(unconfirmed.summary))
        #expect(!unconfirmed.summary.localizedCaseInsensitiveContains("didn't accept"))
        #expect(unconfirmed.detail == unconfirmedReason)

        let owner = "Worker name \"site\" is already in use on your Cloudflare account — rename it in the app and publish again."
        let passthrough = OwnerFacingCopy.operation(reason: owner, exitCode: nil)
        #expect(passthrough.summary == owner)
        #expect(passthrough.detail == nil, "nothing was hidden, so there's nothing to disclose")

        let withExit = OwnerFacingCopy.operation(reason: "audit runner crashed", exitCode: 3)
        #expect(withExit.summary == "audit runner crashed")
        #expect(withExit.detail == "audit runner crashed (exit code 3)")
    }

    // MARK: Any thrown error (#2292)

    private struct PathError: LocalizedError {
        var errorDescription: String? { "“settings.plist” couldn’t be saved in the folder “Config”." }
    }

    @Test("failure(_:safe:next:error:) keeps the thrown error out of the summary")
    func failureKeepsErrorInDetail() throws {
        let failure = OwnerFacingCopy.failure(
            "Anglesite couldn't save your answer.",
            safe: "Nothing was published.",
            next: "Try again.",
            error: PathError())
        #expect(failure.summary == "Anglesite couldn't save your answer. Nothing was published. Try again.")
        #expect(!failure.summary.contains("Config"))
        let detail = try #require(failure.detail)
        #expect(detail.contains("settings.plist"))
    }

    @Test("a page inspector save failure says what is safe and keeps the error in detail (#2292)")
    func pageSaveFailure() throws {
        let failure = OwnerFacingCopy.pageSaveFailure(PathError())
        #expect(failure.summary == "Anglesite couldn't save your changes to this page. Your published site is unchanged.")
        #expect(!failure.summary.contains("settings.plist"))
        let detail = try #require(failure.detail)
        #expect(detail.contains("settings.plist"))
    }

    @Test("failure(_:) with no error has nothing to disclose")
    func failureWithoutError() {
        let failure = OwnerFacingCopy.failure("Nothing is waiting to publish.")
        #expect(failure.summary == "Nothing is waiting to publish.")
        #expect(failure.detail == nil)
    }

    @Test("publish and build failures say what is safe")
    func operationSummariesSayWhatIsSafe() {
        for reason in ["npm run build failed (exit 1)", "cf deploy exited with code 1",
                       "couldn't check the Worker name my-site: http(status: 500)",
                       "Cloudflare refused the saved sign-in: unauthorized",
                       "couldn't set up this site on Cloudflare: [10000] Authentication error",
                       "couldn't get the site's saved history ready to publish: exit 128",
                       "couldn't prepare ActivityPub signing key: denied",
                       "couldn't write the Worker's configuration: disk full",
                       "invalid Worker name: -", "worker route claims are invalid: overlap"] {
            let summary = OwnerFacingCopy.operation(reason: reason, exitCode: 1).summary
            #expect(summary.contains("your edits are saved"), "no safe statement: \(summary)")
            #expect(!Self.usesForbiddenVocabulary(summary), "summary leaked vocabulary: \(summary)")
        }
    }

    @Test("backup destination is the host the owner knows")
    func backupDestination() {
        #expect(OwnerFacingCopy.backupDestination(remote: "https://github.com/me/site.git") == "GitHub")
    }

    // MARK: Safety check (#2211)

    /// Output paths and scan vocabulary the primary lines of the blocked-publish sheet must not
    /// show — they belong under Show Details.
    private static func leaksScanWording(_ text: String) -> Bool {
        ["dist/", "_headers", ".gitignore", ".html", "CSP", "PII", "Content-Security-Policy"]
            .contains { text.contains($0) }
    }

    @Test("every blocker reads in the owner's terms and keeps the scan's wording as detail",
          arguments: PreDeployCheck.ScanFailure.Category.allCases.filter { $0 != .appOwnedScriptRestored })
    func gateFailureIsOwnerPhrased(category: PreDeployCheck.ScanFailure.Category) {
        let failure = PreDeployCheck.ScanFailure(
            category: category,
            message: "dist/_headers has no Content-Security-Policy.",
            file: "dist/contact/index.html",
            remediation: "Add .env to .gitignore before publishing."
        )
        let finding = OwnerFacingCopy.gate(failure)
        #expect(!finding.title.isEmpty)
        #expect(!finding.consequence.isEmpty)
        for line in [finding.title, finding.consequence] {
            #expect(!Self.usesForbiddenVocabulary(line), "leaked vocabulary: \(line)")
            #expect(!Self.leaksScanWording(line), "leaked scan wording: \(line)")
        }
        #expect(finding.page == "/contact/")
        let detail = finding.detail
        #expect(detail?.contains(failure.message) == true)
        #expect(detail?.contains("Add .env to .gitignore") == true)
        #expect(detail?.contains("dist/contact/index.html") == true)
    }

    @Test("every warning reads in the owner's terms and keeps the scan's wording as detail",
          arguments: PreDeployCheck.ScanWarning.Category.allCases)
    func gateWarningIsOwnerPhrased(category: PreDeployCheck.ScanWarning.Category) {
        let warning = PreDeployCheck.ScanWarning(category: category, message: "dist/blog/index.html lacks og:image", file: "dist/blog/index.html")
        let finding = OwnerFacingCopy.gate(warning)
        for line in [finding.title, finding.consequence] {
            #expect(!line.isEmpty)
            #expect(!Self.usesForbiddenVocabulary(line), "leaked vocabulary: \(line)")
            #expect(!Self.leaksScanWording(line), "leaked scan wording: \(line)")
        }
        #expect(finding.page == "/blog/")
        #expect(finding.detail?.contains(warning.message) == true)
    }

    @Test("the opt-in punctuation advisory offers Fix Punctuation for its Markdown file (#2557)")
    func gateTypographySourceOffersRepair() {
        let warning = PreDeployCheck.ScanWarning(
            category: .typographySource,
            message: "src/content/blog/hello.md has 3 punctuation marks the build fixes when it publishes, starting at line 4 (\" → “).",
            file: "src/content/blog/hello.md",
            remediation: "Run npm run typography:fix -- src/content/blog/hello.md to fix the file itself.",
            location: .init(line: 4, column: 10, excerpt: "\" → “"),
            fix: .typesetSource)
        let finding = OwnerFacingCopy.gate(warning)
        #expect(finding.title == String(localized: "Plain quotes in your writing"))
        #expect(finding.consequence.contains("Visitors already see"))
        #expect(finding.page == nil)
        #expect(finding.repair == .typesetSource(path: "src/content/blog/hello.md"))
        #expect(finding.detail?.contains("src/content/blog/hello.md:4:10") == true)

        // No fix, or a path outside src/, offers no button.
        let noFix = PreDeployCheck.ScanWarning(category: .typographySource, message: "m", file: "src/content/blog/hello.md")
        #expect(OwnerFacingCopy.gate(noFix).repair == nil)
        let outside = PreDeployCheck.ScanWarning(category: .typographySource, message: "m", file: "README.md", fix: .typesetSource)
        #expect(OwnerFacingCopy.gate(outside).repair == nil)
    }

    @Test("a restored safety check leads with the scan's owner-phrased message and hides paths")
    func gateRestoredScriptLeadsWithMessage() {
        let failure = PreDeployCheck.ScanFailure(
            category: .appOwnedScriptRestored,
            message: "Your site's safety check had been changed, so Anglesite restored it.",
            file: "scripts/pre-deploy-check.ts",
            detail: "scripts/pre-deploy-check.ts"
        )
        let finding = OwnerFacingCopy.gate(failure)
        #expect(finding.consequence == failure.message)
        #expect(finding.page == nil)
        #expect(finding.detail == "scripts/pre-deploy-check.ts")
    }

    @Test("a finding off any page has no address, and an empty scan gives no detail")
    func gateFindingWithoutPage() {
        let finding = OwnerFacingCopy.gate(PreDeployCheck.ScanFailure(category: .other, message: "  ", file: nil))
        #expect(finding.page == nil)
        #expect(finding.detail == nil)
    }

    /// #2291: the domain tools' shared Cloudflare messages name the owner's address and sign-in,
    /// never the zone, API token or permission names they used to.
    private static let cloudflareJargon = try! NSRegularExpression(
        pattern: #"\bzone\b|\bAPI\b|\btoken\b|\bpermissions?\b|\bHTTP\b|\bDNS\b|\bWorker\b"#,
        options: [.caseInsensitive]
    )

    private static func usesCloudflareJargon(_ text: String) -> Bool {
        cloudflareJargon.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    @Test("the address-not-on-account message names the address and no machinery (#2291)")
    func addressNotOnAccount() {
        let failure = OwnerFacingCopy.addressNotOnAccount("example.com")
        #expect(failure.summary.contains("example.com"))
        #expect(!Self.usesForbiddenVocabulary(failure.summary))
        #expect(!Self.usesCloudflareJargon(failure.summary), "leaked jargon: \(failure.summary)")
        // The technical reading survives for the Details disclosure.
        #expect(failure.detail?.contains("zone") == true)
    }

    @Test("a step's 'what is safe' goes between what happened and the next step; the detail is unchanged")
    func addressNotOnAccountWithSafe() {
        let plain = OwnerFacingCopy.addressNotOnAccount("example.com")
        let withSafe = OwnerFacingCopy.addressNotOnAccount("example.com", safe: "Nothing was changed.")
        #expect(plain.summary == "Anglesite can't find example.com in your Cloudflare account. Check the spelling. If the address is new, add it to Cloudflare first. If it's in another Cloudflare account, sign in to that account in Settings ▸ Hosting.")
        #expect(withSafe.summary == "Anglesite can't find example.com in your Cloudflare account. Nothing was changed. Check the spelling. If the address is new, add it to Cloudflare first. If it's in another Cloudflare account, sign in to that account in Settings ▸ Hosting.")
        #expect(withSafe.detail == plain.detail)
    }

    @Test("Cloudflare errors read in owner terms, with the technical reason kept as detail (#2291)",
          arguments: [CloudflareError.unauthorized, .http(status: 503), .api(message: "Invalid zone identifier"), .malformedResponse])
    func cloudflareErrors(_ error: CloudflareError) {
        let failure = OwnerFacingCopy.cloudflare(error)
        #expect(!failure.summary.isEmpty)
        #expect(!Self.usesForbiddenVocabulary(failure.summary))
        #expect(!Self.usesCloudflareJargon(failure.summary), "leaked jargon: \(failure.summary)")
        #expect(!failure.summary.contains("Invalid zone identifier"), "Cloudflare's own wording belongs in detail")
        #expect(failure.detail?.isEmpty == false)
    }

    @Test("Cloudflare's own API message and HTTP status land in detail (#2291)")
    func cloudflareDetailKeepsTechnicalReason() {
        #expect(OwnerFacingCopy.cloudflare(.api(message: "Invalid zone identifier")).detail?.contains("Invalid zone identifier") == true)
        #expect(OwnerFacingCopy.cloudflare(.http(status: 503)).detail?.contains("503") == true)
    }

    @Test("a refused Cloudflare credential sends the owner to sign in again, never to token permissions (#2291, #2292)")
    @MainActor
    func refusedCredentialStepsNameTheSignIn() {
        let steps = [
            CloudflareFailureCopy.signInAgainStep,
            CloudflareFailureCopy.nextStep(forCloudflare: .unauthorized, tokenStep: CloudflareFailureCopy.signInAgainStep),
            CloudflareApplyFailure.applyTokenStep,
            CloudflareApplyFailure.readTokenStep,
            DomainFailureCopy.dnsTokenStep,
            AISearchModel.lookupTokenStep,
            AISearchModel.provisionTokenStep,
            AgentReadinessFailure.scan(CloudflareError.unauthorized).summary,
        ]
        for step in steps {
            #expect(!Self.usesCloudflareJargon(step), "leaked jargon: \(step)")
            #expect(!Self.usesForbiddenVocabulary(step), "leaked vocabulary: \(step)")
        }
        // Agrees with the domain tools' shared unauthorized copy.
        #expect(OwnerFacingCopy.cloudflare(.unauthorized).summary == CloudflareFailureCopy.signInAgainStep)
    }

    // MARK: Preview (#2292)

    private static let previewMessages = [
        "\(PreviewFailureText.imageUnavailable): ghcr.io/anglesite/dev:latest not found",
        "\(PreviewFailureText.localStartFailed): guest process launch failed: timed out",
        "\(PreviewFailureText.cloneFailed): fatal: not a git repository",
        "\(PreviewFailureText.handshakeFailed) (protocol 3). If you're developing this app, the bundled container image may be out of date for this build's MCP protocol — run scripts/vendor-container-image.sh to rebuild it.",
        "\(PreviewFailureText.localStartFailed): The macOS vmnet service reported \(PreviewFailureText.networkingMarker) (1002).",
        "\(PreviewFailureText.dependencyConflict): @astrojs/mdx needs a different version of astro than the site now has.",
        "\(PreviewFailureText.cloudflareUnreachable): The Internet connection appears to be offline.",
        "\(PreviewFailureText.remoteStartFailed): HTTP 500",
        "\(PreviewFailureText.signInRejected) Reconnect your account.",
        "\(PreviewFailureText.runtimeUnavailable), but it is not available yet (no host runtime fallback; local container unavailable: image missing).",
    ]

    @Test("preview summaries hide the runtime's message and keep it as detail", arguments: previewMessages)
    func previewSummaryIsOwnerPhrased(message: String) {
        let failure = OwnerFacingCopy.preview(message: message)
        #expect(OwnerPhrasing.previewKind(for: message) != .unknown)
        #expect(!Self.usesForbiddenVocabulary(failure.summary), "summary leaked vocabulary: \(failure.summary)")
        #expect(!failure.summary.contains(":"), "summary quoted the message: \(failure.summary)")
        #expect(failure.summary.contains("Your site is unchanged."))
        #expect(failure.detail == message)
    }

    @Test("an unrecognized preview message is shown as-is, with no detail")
    func previewUnknownPassesThrough() {
        let message = "Editing from this device isn't available yet."
        #expect(OwnerFacingCopy.preview(message: message) == .init(summary: message, detail: nil))
    }

    @Test("a stuck-networking failure names the Restart Networking button the pane shows")
    func previewNetworkingNamesTheButton() {
        let message = "\(PreviewFailureText.localStartFailed): reported \(PreviewFailureText.networkingMarker) (1002)."
        #expect(VmnetFailureRecovery.isRecoverable(failureMessage: message))
        #expect(OwnerFacingCopy.preview(message: message).summary.contains("Restart Networking & Retry"))
    }
}
