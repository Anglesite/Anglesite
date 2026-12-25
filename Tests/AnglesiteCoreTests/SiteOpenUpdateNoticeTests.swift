import Testing
import Foundation
@testable import AnglesiteCore

/// #1962: the non-blocking site-open notice replaces the "Site Scripts Customized" and
/// "Dependency Updates Available" sheets. Its primary line is phrased about the site; raw paths
/// and semver ranges only ever appear under Details, and even there only as plain-language names.
@Suite struct SiteOpenUpdateNoticeTests {
    private func heldAstro() -> DependencyHeldUpdate {
        DependencyHeldUpdate(
            offer: DependencyUpdateOffer(name: "astro", currentRange: "^6.2.0", offeredRange: "^7.1.3"),
            blockers: [DependencyPeerBlocker(dependentName: "@astrojs/cloudflare", requiredRange: "^6.3.0")]
        )
    }

    private func report(_ offers: DependencySyncOffers) -> ExistingSiteMigration.Report {
        var report = ExistingSiteMigration.Report()
        report.dependencyOffers = offers
        return report
    }

    @Test func nothingToTellYieldsNoNotice() {
        #expect(SiteOpenUpdateNotice.build(migration: .init()) == nil)
        #expect(SiteOpenUpdateNotice.build(migration: report(DependencySyncOffers())) == nil)
    }

    /// #2642: visitors get new server code only when the site is published.
    @Test func aServerCodeUpdateAsksForAPublishUntilThereIsOne() throws {
        var worker = ExistingSiteMigration.Report()
        worker.refreshedPaths = ["worker/worker.ts"]
        var emdash = ExistingSiteMigration.Report()
        emdash.refreshedPaths = ["src/middleware.ts"]
        let packages = report(DependencySyncOffers(updates: [
            DependencyUpdateOffer(name: "@dwk/micropub", currentRange: "1.0.0-beta.9", offeredRange: "1.0.0-beta.18"),
        ]))
        let updatedAt = Date(timeIntervalSince1970: 1_000)
        for var report in [worker, emdash, packages] {
            let notice = try #require(SiteOpenUpdateNotice.build(migration: report, runsServerCode: true))
            #expect(notice.publishMessage
                == "Anglesite updated this site's server code. Publish the site to put it online.")
            #expect(notice.asksToPublish(lastPublished: updatedAt - 1, hasPublishedBefore: true, updatedAt: updatedAt))
            // Published by an app that kept no date.
            #expect(notice.asksToPublish(lastPublished: nil, hasPublishedBefore: true, updatedAt: updatedAt))
            #expect(!notice.asksToPublish(lastPublished: updatedAt + 1, hasPublishedBefore: true, updatedAt: updatedAt))
            #expect(!notice.asksToPublish(lastPublished: nil, hasPublishedBefore: false, updatedAt: updatedAt))

            // A site with only files online has no server code to replace.
            let filesOnly = try #require(SiteOpenUpdateNotice.build(migration: report, runsServerCode: false))
            #expect(filesOnly.publishMessage == nil)
            // A publish wouldn't have the update yet.
            report.committed = false
            let uncommitted = try #require(SiteOpenUpdateNotice.build(migration: report, runsServerCode: true))
            #expect(uncommitted.publishMessage == nil)
        }

        var other = ExistingSiteMigration.Report()
        other.refreshedPaths = [
            "scripts/pre-deploy-check.ts", "worker/worker.test.ts", "worker/astro-content.d.ts", "worker/tsconfig.json",
        ]
        other.dependencyOffers = DependencySyncOffers(updates: [
            DependencyUpdateOffer(name: "astro", currentRange: "^6.2.0", offeredRange: "^7.1.3"),
        ])
        let notice = try #require(SiteOpenUpdateNotice.build(migration: other, runsServerCode: true))
        #expect(!notice.asksToPublish(lastPublished: nil, hasPublishedBefore: true, updatedAt: updatedAt))
    }

    @Test func scriptUpdatesProduceASiteFramedMessageWithNoPathsOnThePrimaryLine() {
        var report = ExistingSiteMigration.Report()
        report.refreshedPaths = ["scripts/pre-deploy-check.ts", "src/lib/rsl.ts"]
        let notice = try! #require(SiteOpenUpdateNotice.build(migration: report))

        #expect(notice.message == "Anglesite updated the parts of this site it maintains.")
        for noun in ["scripts/", "src/lib", ".ts", "git", "npm", "package.json", "semver"] {
            #expect(!notice.message.contains(noun), "primary line leaked \(noun)")
        }
        #expect(notice.details == ["Updated: Security check, 1 site framework file."])
    }

    @Test func aRestoredFileIsNamedAsRestoredNotMerelyUpdated() {
        var report = ExistingSiteMigration.Report()
        report.restoredPaths = ["scripts/pre-deploy-check.ts"]
        let notice = try! #require(SiteOpenUpdateNotice.build(migration: report))

        #expect(notice.details.first?.hasPrefix("Restored, because this copy had been changed: Security check") == true)
    }

    @Test func appliedDependencyUpdatesSayTheSiteWillRebuild() {
        let offers = DependencySyncOffers(
            updates: [DependencyUpdateOffer(name: "typescript", currentRange: "^5.8.0", offeredRange: "^5.9.3")],
            additions: [DependencyAdditionOffer(name: "pagefind", offeredRange: "^1.3.0", section: .devDependencies)]
        )
        let notice = try! #require(SiteOpenUpdateNotice.build(migration: report(offers)))

        #expect(notice.message == "Anglesite updated the parts of this site it maintains. Your site will rebuild.")
        #expect(notice.details == ["Updated the site's building blocks: pagefind, typescript."])
        #expect(!notice.details.joined().contains("^5.9.3"))
    }

    /// #2673: an override alone still changes what the site is built from. It is named once, by
    /// its package, never as `ws@8`.
    @Test func appliedOverridesAreReportedByPackageName() {
        let offers = DependencySyncOffers(
            additions: [DependencyAdditionOffer(name: "ws", offeredRange: "^8.0.0", section: .dependencies)],
            overrides: [
                DependencyOverrideOffer(key: "ws@8", value: .range("^8.23.1")),
                DependencyOverrideOffer(key: "@astroanimate/core", value: .nested(["astro": .range("$astro")])),
            ])
        let notice = try! #require(SiteOpenUpdateNotice.build(migration: report(offers)))

        #expect(notice.message == "Anglesite updated the parts of this site it maintains. Your site will rebuild.")
        #expect(notice.details == ["Updated the site's building blocks: @astroanimate/core, ws."])
    }

    @Test func heldBackOnlyOffersProduceAKeptAsIsNoticeWithTheConsequenceUnderDetails() {
        let offers = DependencySyncOffers(heldUpdates: [heldAstro()])
        let notice = try! #require(SiteOpenUpdateNotice.build(migration: report(offers)))

        #expect(notice.message == "Anglesite kept part of this site as it is — see Details.")
        #expect(notice.details.count == 1)
        #expect(notice.details[0].contains("@astrojs/cloudflare"))
        #expect(!notice.details[0].contains("^6.3.0"))
    }

    /// #2776
    @Test func aPackageThatWasNotAddedIsReportedWithTheReason() {
        let offers = DependencySyncOffers(heldAdditions: [DependencyHeldAddition(
            offer: DependencyAdditionOffer(name: "astro-seo-schema", offeredRange: "^7.0.2", section: .dependencies),
            blockers: [DependencyPeerBlocker(dependentName: "schema-dts", requiredRange: "^1.1.0")])])
        let notice = try! #require(SiteOpenUpdateNotice.build(migration: report(offers)))

        #expect(notice.message == "Anglesite kept part of this site as it is — see Details.")
        #expect(notice.details == [
            "Anglesite didn't add astro-seo-schema, because it doesn't work with this site's version of schema-dts. "
                + "With both, the site's preview couldn't open.",
        ])
    }

    @Test func failuresAndAnUncommittedPassAreDisclosed() {
        var report = ExistingSiteMigration.Report()
        report.refreshedPaths = ["scripts/csp.ts"]
        report.failedPaths = ["scripts/redirects.ts"]
        report.committed = false
        let notice = try! #require(SiteOpenUpdateNotice.build(migration: report))

        #expect(notice.details.contains("1 file couldn't be updated and will be retried the next time this site opens."))
        #expect(notice.details.contains { $0.contains("couldn't be recorded in the site's history yet") })
    }

    @Test func aPreservedSecurityTxtIsMentionedAsTheOwners() {
        var report = ExistingSiteMigration.Report()
        report.otherTouchedPaths = [".site-config"]
        report.securityTxtPreserved = true
        let notice = try! #require(SiteOpenUpdateNotice.build(migration: report))

        #expect(notice.details.contains("Your hand-written security contact file was left as yours to maintain."))
    }

    /// #1975 review: a silent security.txt backfill/adopt (or a `.gitignore`/`.site-config`
    /// touch riding along with it) only ever lands in `otherTouchedPaths` — never
    /// `refreshedPaths`/`restoredPaths` — so it must still produce a Details line on its own,
    /// or the banner claims something was updated with nothing behind Details to show for it.
    @Test func silentOtherTouchedPathsStillProduceADetailsLine() {
        var report = ExistingSiteMigration.Report()
        report.otherTouchedPaths = [".gitignore"]
        let notice = try! #require(SiteOpenUpdateNotice.build(migration: report))

        #expect(notice.message == "Anglesite updated the parts of this site it maintains.")
        #expect(!notice.details.isEmpty)
    }

    /// #1975 review: a genuine write failure (`failedPaths` non-empty, nothing else written)
    /// must not be masked by the more benign "kept as it is" wording just because a held-back
    /// dependency bump also happens to be present in the same open.
    @Test func aRealFailureIsNotMaskedByACoincidentalHeldBackBump() {
        var report = ExistingSiteMigration.Report()
        report.failedPaths = ["scripts/redirects.ts"]
        report.dependencyOffers = DependencySyncOffers(heldUpdates: [heldAstro()])
        let notice = try! #require(SiteOpenUpdateNotice.build(migration: report))

        #expect(notice.message == "Anglesite couldn't update part of this site; it will try again next time.")
    }

    @Test func appOwnedFileSummaryNamesKnownFilesAndRollsUpTheRest() {
        let lines = AppOwnedFileDescription.summary(for: [
            "src/lib/rsl.ts", "scripts/edge-artifacts.ts", "scripts/embeds/adapters.ts", "scripts/pre-deploy-check.ts",
        ])
        #expect(lines == ["AI-crawler and content-licensing signals", "Security check", "2 site framework files"])
    }
}
