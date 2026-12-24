import Foundation
import Testing
@testable import AnglesiteCore
import AnglesiteSiteModel

/// Opens sites made from earlier templates with the app's own code, for
/// `scripts/check-older-sites.sh`, which makes them before this and builds them after (#2642). It
/// needs that script's folder, so it runs only where CI, or you, set `ANGLESITE_OLDER_SITES`.
@Suite struct OlderSitesUpdateTests {
    private static let directory = ProcessInfo.processInfo.environment["ANGLESITE_OLDER_SITES"]
        .map { URL(fileURLWithPath: $0, isDirectory: true) }

    @Test(.enabled(if: directory != nil)) func eachOlderSiteGetsTheAppsWorkerAndPackages() async throws {
        let directory = try #require(Self.directory)
        let template = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Template", isDirectory: true)
        let templatePackages = try PackageJSONDependencies.extract(
            from: String(contentsOf: template.appendingPathComponent("package.json"), encoding: .utf8))
        let sites = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        #expect(sites.count >= 3)

        for site in sites {
            let name = site.lastPathComponent
            let (package, _) = try AnglesitePackage.createSkeleton(
                at: site.appendingPathComponent("Site.anglesite", isDirectory: true), displayName: name, kind: .anglesite)
            let source = package.sourceURL
            try? FileManager.default.removeItem(at: source)
            try FileManager.default.moveItem(at: site.appendingPathComponent("files"), to: source)
            try FileManager.default.createDirectory(at: package.configURL, withIntermediateDirectories: true)
            // As the scaffolder leaves it: the packages it was made with, and a first commit.
            let packages = try PackageJSONDependencies.extract(
                from: String(contentsOf: source.appendingPathComponent("package.json"), encoding: .utf8))
            try DependencyBaseline.save(packages, to: package.configURL)
            for arguments in [
                ["init", "-q"], ["config", "user.name", "T"], ["config", "user.email", "t@example.com"],
                ["add", "-A"], ["commit", "-qm", "site"],
            ] { try PublishCheckoutTests.Fixture.git(arguments, in: source) }

            let report = await ExistingSiteMigration.runNoninteractively(
                sourceDirectory: source, configDirectory: package.configURL, templateDirectory: template,
                source: "test", logCenter: LogCenter())

            #expect(report.workerBlocker == nil, "\(name)")
            #expect(report.failedPaths.isEmpty, "\(name)")
            // Only app-owned files that no baseline or list of earlier copies covers may be here.
            #expect(!report.restoredPaths.contains { $0.hasPrefix("worker/") }, "\(name)")
            #expect(report.committed, "\(name)")
            #expect(try PublishCheckoutTests.Fixture.git(["status", "--porcelain"], in: source).isEmpty, "\(name)")
            let updated = try PackageJSONDependencies.extract(
                from: String(contentsOf: source.appendingPathComponent("package.json"), encoding: .utf8))
            #expect(updated == templatePackages.merging(packages) { new, _ in new }, "\(name)")
            #expect(await AppOwnedScriptsGate.enforce(
                sourceDirectory: source, configDirectory: package.configURL, templateDirectory: template,
                source: "test", logCenter: LogCenter()) == .intact, "\(name)")

            // The Worker config that a publish puts beside the build.
            let workers = [
                WorkerComposition.indieauthWorkerID, WorkerComposition.webmentionWorkerID,
                WorkerComposition.micropubWorkerID, WorkerComposition.activitypubWorkerID,
                WorkerComposition.websubWorkerID, WorkerComposition.microsubWorkerID,
            ].map {
                WorkerDescriptor(
                    id: $0, displayName: $0, description: $0, group: "social", binding: .settingsActivated,
                    resources: .init(needsD1: true, needsKV: true, needsR2: false))
            }
            var resources = WorkerComposition.ProvisionedResources()
            resources.d1DatabaseID = "0f2c1d3e-aaaa-bbbb-cccc-1234567890ab"
            resources.kvNamespaceID = "5a5b5c5d5e5f5a5b5c5d5e5f5a5b5c5d"
            let config = try WorkerComposition.generateWranglerToml(
                siteName: "older-site", workers: workers, resources: resources, siteURL: "https://example.com",
                mcpEnabled: true)
            try config.toml.write(to: source.appendingPathComponent("wrangler.toml"), atomically: true, encoding: .utf8)
        }
    }
}
