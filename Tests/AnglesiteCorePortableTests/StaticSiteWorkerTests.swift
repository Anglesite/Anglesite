import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteCore
import AnglesiteSiteModel

/// #2642: a static site's Worker code follows the template's, together with the packages and the
/// settings it needs, or not at all.
@Suite struct StaticSiteWorkerTests {
    private static let template = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/Template", isDirectory: true)

    /// A site as the app made it in the summer of 2026, with a real git history: the template's
    /// files today, less what that version didn't have.
    private struct OlderSite {
        let source: URL
        let config: URL

        /// - Parameter changes: Files to have in place of those, by path. One that is `nil` is left out.
        init(_ changes: [String: String?] = [:]) throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("older-worker-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let (package, _) = try AnglesitePackage.createSkeleton(
                at: root.appendingPathComponent("Site.anglesite", isDirectory: true), displayName: "Site", kind: .anglesite)
            source = package.sourceURL
            config = package.configURL
            for directory in [source, config] {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            let current = try String(contentsOf: template.appendingPathComponent("package.json"), encoding: .utf8)
            var files: [String: String?] = [
                ".site-config": "SECURITY_TXT_MODE=disabled\nANGLESITE_VERSION=0.1.0\n",
                ".gitignore": "node_modules/\n",
                "tsconfig.json": "{\n  \"extends\": \"astro/tsconfigs/strict\"\n}\n",
                "package.json": try Self.older(current),
                "worker/worker.ts": "// the owner's change\n",
                "worker/workers-version.json": StaticSiteWorkerTests.earlierVersionFile,
                "worker/subscribe-worker.js": "// an integration's\n",
            ]
            files.merge(changes) { _, new in new }
            for case (let path, let text?) in files { try PublishCheckoutTests.Fixture.write(text, source, path) }
            for arguments in [
                ["init", "-q"], ["config", "user.email", "t@example.com"], ["config", "user.name", "T"],
                ["add", "-A"], ["commit", "-qm", "site"],
            ] { try git(arguments) }
        }

        /// A copy of `site`, history and all.
        init(copying site: OlderSite) throws {
            let package = site.source.deletingLastPathComponent()
            let copy = FileManager.default.temporaryDirectory
                .appendingPathComponent("older-worker-\(UUID().uuidString).anglesite", isDirectory: true)
            try FileManager.default.copyItem(at: package, to: copy)
            source = copy.appendingPathComponent(site.source.lastPathComponent, isDirectory: true)
            config = copy.appendingPathComponent(site.config.lastPathComponent, isDirectory: true)
        }

        /// The packages and the `prebuild` script of July 2026.
        private static func older(_ package: String) throws -> String {
            let indieauth = try #require(PackageJSONDependencies.extract(from: package)["@dwk/indieauth"])
            return package
                .replacingOccurrences(of: "\"@dwk/indieauth\": \"\(indieauth)\"", with: "\"@dwk/indieauth\": \"1.0.0-beta.1\"")
                .replacingOccurrences(
                    of: " && npx tsx scripts/experiments-artifact.ts && npx tsx scripts/mcp-artifact.ts\",\n    \"build\"",
                    with: "\",\n    \"build\"")
        }

        @discardableResult
        func git(_ arguments: [String]) throws -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["git"] + arguments
            process.currentDirectoryURL = source
            let output = Pipe()
            process.standardOutput = output
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            try #require(process.terminationStatus == 0)
            return String(decoding: data, as: UTF8.self)
        }

        func read(_ path: String) -> String? {
            try? String(contentsOf: source.appendingPathComponent(path), encoding: .utf8)
        }

        func migrate() async -> ExistingSiteMigration.Report {
            await ExistingSiteMigration.runNoninteractively(
                sourceDirectory: source, configDirectory: config, templateDirectory: template,
                source: "test", logCenter: LogCenter())
        }

        func gate() async -> AppOwnedScriptsGate.Outcome {
            await AppOwnedScriptsGate.enforce(
                sourceDirectory: source, configDirectory: config, templateDirectory: template,
                source: "test", logCenter: LogCenter())
        }
    }

    /// `worker/workers-version.json` as the template had it once.
    private static let earlierVersionFile = """
        {
          "$schema": "https://json-schema.org/draft/2020-12/schema",
          "description": "Pinned @dwk/workers version range for this template. Read by Anglesite during scaffold and social-feature enablement. Updated when a new @dwk/workers release ships.",
          "version": "0.0.0",
          "range": "^0.0.0",
          "note": "@dwk/workers is pre-release (0.0.0). Social features (V-2+) are gated on conformance; this pin tracks the monorepo version the template was tested against.",
          "packages": {
            "@dwk/indieauth": "^0.0.0",
            "@dwk/webmention": "^0.0.0",
            "@dwk/micropub": "^0.0.0",
            "@dwk/websub": "^0.0.0",
            "@dwk/microsub": "^0.0.0",
            "@dwk/webfinger": "^0.0.0",
            "@dwk/activitypub": "^0.0.0"
          }
        }

        """

    private static func current(_ path: String) throws -> String {
        try String(contentsOf: template.appendingPathComponent(path), encoding: .utf8)
    }

    /// `worker/tsconfig.json` names the packages its types come from, and the build stops when one
    /// isn't installed (#2081).
    @Test func theWorkerNeedsEveryPackageItsTypesComeFrom() throws {
        // Not JSONSerialization: the file has comments.
        let settings = try Self.current("worker/tsconfig.json")
        let types = try #require(settings.components(separatedBy: "\"types\": [").last?.components(separatedBy: "]").first)
        let packages = types.components(separatedBy: ",").map { entry in
            entry.trimmingCharacters(in: CharacterSet(charactersIn: " \"\n"))
                .split(separator: "/").prefix(2).joined(separator: "/")
        }
        #expect(Set(packages) == StaticSiteWorker.typePackages)
        let template = try PackageJSONDependencies.extract(from: Self.current("package.json"))
        #expect(StaticSiteWorker.typePackages.isSubset(of: template.keys))
    }

    /// A site from before the template's test package changed its name (#2081) has the Worker's
    /// other packages already. It gets the new one with the Worker code, and the old one goes.
    @Test func aSiteWithTheOldTestPackageGetsTheNewOneAndTheTemplatesLockfile() async throws {
        let new = "@cloudflare/vitest-plugin", old = "@cloudflare/vitest-pool-workers"
        let package = try Self.current("package.json").replacingOccurrences(
            of: #""\#(new)": "[^"]+","#, with: "\"\(old)\": \"0.23.0\",", options: .regularExpression)
        let before = try PackageJSONDependencies.extract(from: package)
        try #require(before[new] == nil && before[old] != nil)
        let site = try OlderSite([
            "package.json": package, "package-lock.json": "{}\n", "tsconfig.json": try Self.current("tsconfig.json"),
            "utm-codes.json": "[]\n", "forms.json": "[]\n",
        ])
        #expect(!StaticSiteWorker.isAppOwned(sourceDirectory: site.source, templateRoot: Self.template))

        let report = await site.migrate()

        #expect(report.workerBlocker == nil)
        let ranges = try PackageJSONDependencies.extract(from: try #require(site.read("package.json")))
        let template = try PackageJSONDependencies.extract(from: Self.current("package.json"))
        #expect(ranges == template)
        #expect(site.read("package-lock.json") == (try Self.current("package-lock.json")))
        #expect(site.read("worker/tsconfig.json") == (try Self.current("worker/tsconfig.json")))
        #expect(StaticSiteWorker.isAppOwned(sourceDirectory: site.source, templateRoot: Self.template))
    }

    @Test func anOlderSiteGetsTheWorkerCodeAndAllItNeedsInOneCommit() async throws {
        let site = try OlderSite()
        // Not in the history yet: the owner saved it in another app.
        try PublishCheckoutTests.Fixture.write("// the owner's last change\n", site.source, "worker/worker.ts")

        let report = await site.migrate()

        #expect(report.failedPaths.isEmpty)
        #expect(report.workerBlocker == nil)
        #expect(site.read("worker/worker.ts") == (try Self.current("worker/worker.ts")))
        #expect(site.read("worker/migrations/0003_mcp_dpop_replay.sql") != nil)
        #expect(site.read("package.json") == (try Self.current("package.json")))
        #expect(StaticSiteWorker.excludesWorker(try #require(site.read("tsconfig.json"))))
        #expect(site.read("utm-codes.json") == "[]\n")
        #expect(site.read("forms.json") == "[]\n")
        #expect(site.read(".gitignore")?.contains("\nworker/experiments.json\n") == true)
        #expect(site.read("worker/subscribe-worker.js") == "// an integration's\n")
        // Only the file that the owner changed is reported as changed.
        #expect(report.restoredPaths == ["worker/worker.ts"])
        #expect(report.refreshedPaths.contains("worker/workers-version.json"))
        let notice = try #require(SiteOpenUpdateNotice.build(migration: report))
        #expect(notice.details.first == "Restored, because this copy had been changed: Server code.")

        // The owner's text is in the history, under the one commit that has everything else.
        #expect(try site.git(["show", "HEAD~1:worker/worker.ts"]) == "// the owner's last change\n")
        #expect(try site.git(["rev-list", "--count", "HEAD"]) == "3\n")
        #expect(try site.git(["status", "--porcelain"]).isEmpty)

        #expect(await site.migrate().isEmpty)
        #expect(await site.gate() == .intact)
    }

    @Test func theNextTemplateRefreshesTheCodeAndThePublishCheckKeepsIt() async throws {
        let site = try OlderSite()
        _ = await site.migrate()
        try PublishCheckoutTests.Fixture.write("// changed again\n", site.source, "worker/worker.ts")

        let outcome = await site.gate()

        #expect(outcome == .blocked(restored: ["worker/worker.ts"], unrestorable: [], committed: true))
        #expect(site.read("worker/worker.ts") == (try Self.current("worker/worker.ts")))
        #expect(try site.git(["show", "HEAD~1:worker/worker.ts"]) == "// changed again\n")
        #expect(AppOwnedScriptsGate.scanFailure(for: outcome)?.message
            == "This site's server code had been changed. Anglesite keeps it up to date, so it has put its own copy back.")
    }

    /// Today's code doesn't build with these, so the site keeps what works.
    @Test(arguments: [
        ("package.json", #""@dwk/indieauth": "1.0.0-beta.1""#, #""@dwk/indieauth": "file:../mine""#,
         StaticSiteWorker.Blocker.packages(["@dwk/indieauth"])),
        ("tsconfig.json", "{\n", "{ \"exclude\": \"packs\",\n", .typeScriptSettings),
        ("package.json", #""prebuild": ""#, #""prebuild": 1, "before": ""#, .buildScript),
    ])
    func aSiteThatIsNotReadyKeepsItsCodeAndItsPackages(
        path: String, old: String, new: String, blocker: StaticSiteWorker.Blocker
    ) async throws {
        let site = try OlderSite()
        let changed = try #require(site.read(path)).replacingOccurrences(of: old, with: new)
        #expect(changed != site.read(path))
        try PublishCheckoutTests.Fixture.write(changed, site.source, path)
        // Not the Worker's, and scripts/ and src/lib/ need it.
        let current = try PackageJSONDependencies.extract(from: Self.current("package.json"))
        let astro = try #require(current["astro"]), older = "\"astro\": \"^7.0.0\""
        try PublishCheckoutTests.Fixture.write(
            try #require(site.read("package.json")).replacingOccurrences(of: "\"astro\": \"\(astro)\"", with: older),
            site.source, "package.json")
        let package = try #require(site.read("package.json"))
        #expect(package.contains(older))

        let report = await site.migrate()

        #expect(report.workerBlocker == blocker)
        #expect(report.dependencyOffers?.updates.map(\.name) == ["astro"])
        #expect(site.read("worker/worker.ts") == "// the owner's change\n")
        #expect(site.read("package.json") == package.replacingOccurrences(of: older, with: "\"astro\": \"\(astro)\""))
        #expect(site.read("scripts/pre-deploy-check.ts") != nil)
        #expect(SiteOpenUpdateNotice.build(migration: report)?.details
            .contains { $0.hasPrefix("Kept this site's server code") } == true)
        // Said once, and the publish check leaves the site's code alone too.
        #expect(await site.migrate().workerBlocker == nil)
        #expect(await site.gate() == .intact)
    }

    /// Every site publishes with `cf` (#2081), also one that keeps its own Worker code.
    @Test func aSiteThatKeepsItsCodeStillGetsWhatItPublishesWith() async throws {
        let site = try OlderSite()
        let lines = try #require(site.read("package.json"))
            .replacingOccurrences(of: #""@dwk/indieauth": "1.0.0-beta.1""#, with: #""@dwk/indieauth": "file:../mine""#)
            .components(separatedBy: "\n")
        let package = lines.filter { line in
            !StaticSiteWorker.publishPackages.contains { line.contains("\"\($0)\":") }
        }
        #expect(lines.count - package.count == StaticSiteWorker.publishPackages.count)
        try PublishCheckoutTests.Fixture.write(package.joined(separator: "\n"), site.source, "package.json")

        let report = await site.migrate()

        #expect(report.workerBlocker == .packages(["@dwk/indieauth"]))
        #expect(Set(report.dependencyOffers?.additions.map(\.name) ?? []) == StaticSiteWorker.publishPackages)
    }

    /// #2776: that site keeps its test tool too, and `html-validate` doesn't work with one that old.
    @Test func aNewPackageMustFitTheOlderPackagesOfASiteThatKeepsItsCode() async throws {
        let site = try OlderSite()
        let current = try #require(site.read("package.json"))
        let vitest = try #require(PackageJSONDependencies.extract(from: current)["vitest"])
        let package = current
            .replacingOccurrences(of: #""@dwk/indieauth": "1.0.0-beta.1""#, with: #""@dwk/indieauth": "file:../mine""#)
            .replacingOccurrences(of: "\"vitest\": \"\(vitest)\"", with: #""vitest": "2.1.9""#)
            .components(separatedBy: "\n").filter { !$0.contains("\"html-validate\":") }
        try PublishCheckoutTests.Fixture.write(package.joined(separator: "\n"), site.source, "package.json")

        let offers = try #require(await site.migrate().dependencyOffers)

        #expect(offers.updates.isEmpty && offers.additions.isEmpty)
        #expect(offers.heldAdditions.map(\.offer.name) == ["html-validate"])
        #expect(offers.heldAdditions.first?.blockers.map(\.dependentName) == ["vitest"])
    }

    /// The commit that saves the owner's text can fail, for example while another app holds the
    /// repository. The text must then outlive the next open too.
    @Test func textThatCouldNotBeSavedIsNotReplacedUntilItIs() async throws {
        let site = try OlderSite()
        let text = "// not in the history\n"
        try PublishCheckoutTests.Fixture.write(text, site.source, "worker/worker.ts")

        let first = await ExistingSiteMigration.runNoninteractively(
            sourceDirectory: site.source, configDirectory: site.config, templateDirectory: Self.template,
            source: "test", logCenter: LogCenter(), gitCommitBatch: { _, _, _ in nil })
        #expect(first.failedPaths == ["worker/worker.ts"])
        #expect(site.read("worker/worker.ts") == text)

        let second = await site.migrate()
        #expect(second.restoredPaths == ["worker/worker.ts"])
        #expect(site.read("worker/worker.ts") == (try Self.current("worker/worker.ts")))
        #expect(try site.git(["log", "--format=%H", "-S", "not in the history", "--", "worker/worker.ts"])
            .split(separator: "\n").count == 2)
    }

    /// Another package of the site can hold an update back, and an app with no template of its own
    /// can't compare: only the first is about the site.
    @Test func theNoticeSaysWhyOnlyWhenItIsAboutTheSite() {
        var report = ExistingSiteMigration.Report()
        report.workerBlocker = .packages(["@dwk/micropub"])
        #expect(SiteOpenUpdateNotice.build(migration: report)?.details == [
            "Kept this site's server code as it is, because this site doesn't have the version that Anglesite needs of: @dwk/micropub.",
        ])
        report.workerBlocker = .packages([])
        #expect(SiteOpenUpdateNotice.build(migration: report) == nil)
    }

    @Test func aSiteWithoutTheWorkerGetsNone() async throws {
        let site = try OlderSite()
        try FileManager.default.removeItem(at: site.source.appendingPathComponent("worker/worker.ts"))

        let report = await site.migrate()

        #expect(report.dependencyOffers?.updates.map(\.name) == ["@dwk/indieauth"])
        #expect(site.read("worker/worker.ts") == nil)
        #expect(site.read("worker/mcp-server.ts") == nil)
        #expect(site.read("utm-codes.json") == nil)
        #expect(site.read("forms.json") == nil)
    }

    /// The Worker imports the owner's lists. A list that is there is the owner's, so it stays.
    @Test func aSiteGetsOnlyTheListsThatItDoesNotHave() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("data-files-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let campaigns = folder.appendingPathComponent("utm-codes.json")
        try "[{}]\n".write(to: campaigns, atomically: true, encoding: .utf8)
        var changed: [String] = []
        try StaticSiteWorker.addDataFiles(sourceDirectory: folder, changed: &changed)
        try StaticSiteWorker.addDataFiles(sourceDirectory: folder, changed: &changed)
        #expect(changed == ["forms.json"])
        #expect(try String(contentsOf: campaigns, encoding: .utf8) == "[{}]\n")
        #expect(try String(contentsOf: folder.appendingPathComponent("forms.json"), encoding: .utf8) == "[]\n")
    }

    @Test(arguments: [
        (#"{"exclude": ["packs"]}"#, #"{"exclude": ["worker", "packs"]}"#),
        (#"{"exclude": []}"#, #"{"exclude": ["worker"]}"#),
        (#"{"exclude": ["./worker"]}"#, #"{"exclude": ["./worker"]}"#),
        ("{}", "{\n  \"exclude\": [\"node_modules\", \"dist\", \"worker\"]\n}"),
        (#"{"a": 1}"#, "{\n  \"exclude\": [\"node_modules\", \"dist\", \"worker\"],\"a\": 1}"),
        ("{ /* {\"exclude\": []} é */ }", "{\n  \"exclude\": [\"node_modules\", \"dist\", \"worker\"]\n /* {\"exclude\": []} é */ }"),
        ("// \"exclude\": [\n{\"a\": \"//\", \"exclude\": [\"b\", // c\n],}", "// \"exclude\": [\n{\"a\": \"//\", \"exclude\": [\"worker\", \"b\", // c\n],}"),
        ("{ /* never closed", nil),
        (#"{"exclude": "packs"}"#, nil),
        (#"{"nested": {"exclude": []}, "exclude": ["a"]}"#, nil),
    ])
    func leavesTheWorkerOutOfTheSitesOwnTypeCheck(settings: String, expected: String?) {
        #expect(StaticSiteWorker.excludingWorker(settings) == expected)
    }

    // MARK: Adding the Worker (#2773)

    /// An imported site with a `worker/tsconfig.json` of its own. It has the packages and the
    /// settings that the first open gives it already, because that open starts git many times, and
    /// on Windows that is slow enough to run other suites past their time limits. For the same
    /// reason each test gets a copy of one site.
    private static func importedSite() throws -> OlderSite {
        try OlderSite(copying: imported.get())
    }

    private static let imported = Result {
        try OlderSite([
            "package.json": current("package.json").replacingOccurrences(
                of: #"    "prebuild": .*\n"#, with: "", options: .regularExpression),
            "tsconfig.json": current("tsconfig.json"),
            "worker/tsconfig.json": "{}\n",
            "worker/worker.ts": nil, "worker/workers-version.json": nil, "worker/subscribe-worker.js": nil,
        ])
    }

    private static func add(
        to site: OlderSite, replacing: [String] = ["worker/tsconfig.json"],
        gitCommitBatch: (@Sendable (URL, [String], String) async -> String?)? = nil
    ) async throws {
        try await StaticSiteWorker.add(
            replacing: replacing, sourceDirectory: site.source, configDirectory: site.config,
            templateDirectory: template, gitCommitBatch: gitCommitBatch)
    }

    @Test func anImportedSiteGetsTheWorkerWhenItsOwnerSaysSo() async throws {
        // A blog that comes from elsewhere, with a Worker of its own.
        let site = try OlderSite([
            "package.json": """
                {
                  "name": "blog",
                  "type": "module",
                  "scripts": {
                    "build": "astro build"
                  },
                  "dependencies": {
                    "astro": "^7.4.12"
                  }
                }

                """,
            "worker/index.ts": "// the blog's own Worker\n",
            "worker/tsconfig.json": "{}\n",
            "worker/worker.ts": nil, "worker/workers-version.json": nil, "worker/subscribe-worker.js": nil,
        ])
        // The first open gives it the app's packages and scripts, and leaves its `worker/` alone.
        _ = await site.migrate()
        #expect(site.read("worker/worker.ts") == nil)
        let package = try #require(site.read("package.json"))
        // The file is the owner's, and the answer names it before anything changes.
        #expect(StaticSiteWorker.addition(sourceDirectory: site.source, templateDirectory: Self.template)
            == .available(replacing: ["worker/tsconfig.json"]))
        #expect(try site.git(["status", "--porcelain"]).isEmpty)
        let commits = try #require(Int(site.git(["rev-list", "--count", "HEAD"]).dropLast()))

        try await Self.add(to: site)

        for file in TemplateScriptsManifest.workerFiles(templateRoot: Self.template) {
            #expect(site.read(file.sitePath) == (try Self.current(file.templatePath)))
        }
        #expect(site.read("package.json") == package.replacingOccurrences(
            of: "    \"build\"",
            with: "    \"prebuild\": \"npx tsx scripts/experiments-artifact.ts && npx tsx scripts/mcp-artifact.ts\",\n    \"build\""))
        #expect(site.read("worker/index.ts") == "// the blog's own Worker\n")
        #expect(try site.git(["show", "HEAD~1:worker/tsconfig.json"]) == "{}\n")
        // Everything is in one commit, because a publish builds only what is in the history (#2255).
        #expect(try site.git(["status", "--porcelain"]).isEmpty)
        #expect(try site.git(["rev-list", "--count", "HEAD"]) == "\(commits + 1)\n")

        // From here on it is a Worker like any other.
        #expect(StaticSiteWorker.addition(sourceDirectory: site.source, templateDirectory: Self.template) == .notNeeded)
        #expect(StaticSiteWorker.isAppOwned(sourceDirectory: site.source, templateRoot: Self.template))
        #expect(await site.migrate().isEmpty)
        #expect(await site.gate() == .intact)
    }

    @Test func aFileThatTheHistoryLacksIsSavedThereFirst() async throws {
        let site = try Self.importedSite()
        try PublishCheckoutTests.Fixture.write("{ \"files\": [] }\n", site.source, "worker/tsconfig.json")

        await #expect(throws: StaticSiteWorker.AdditionError.ownFilesNotSaved(["worker/tsconfig.json"])) {
            try await Self.add(to: site, gitCommitBatch: { _, _, _ in nil })
        }
        #expect(site.read("worker/tsconfig.json") == "{ \"files\": [] }\n")
        #expect(site.read("worker/worker.ts") == nil)

        try await Self.add(to: site)
        #expect(try site.git(["show", "HEAD~1:worker/tsconfig.json"]) == "{ \"files\": [] }\n")
    }

    /// Git doesn't list a file that the site ignores, so nothing says that its only copy is here.
    @Test func aSiteThatIgnoresTheWorkersFilesIsLeftAlone() async throws {
        let site = try Self.importedSite()
        try site.git(["rm", "-q", "--cached", "worker/tsconfig.json"])
        try PublishCheckoutTests.Fixture.write("worker/tsconfig.json\n", site.source, ".gitignore")
        try site.git(["add", ".gitignore"])
        try site.git(["commit", "-qm", "ignore"])

        await #expect(throws: StaticSiteWorker.AdditionError.leftOutOfHistory(["worker/tsconfig.json"])) {
            try await Self.add(to: site)
        }

        #expect(site.read("worker/tsconfig.json") == "{}\n")
        #expect(site.read("worker/worker.ts") == nil)
    }

    @Test func aSiteWithNoHistoryKeepsItsFiles() async throws {
        let site = try Self.importedSite()
        try FileManager.default.removeItem(at: site.source.appendingPathComponent(".git"))
        await #expect(throws: StaticSiteWorker.AdditionError.ownFilesNotSaved(["worker/tsconfig.json"])) {
            try await Self.add(to: site)
        }
        #expect(site.read("worker/tsconfig.json") == "{}\n")
    }

    /// The owner agreed to replace the files in the question, and no others.
    @Test func aSiteThatChangedSinceTheQuestionIsLeftAlone() async throws {
        let site = try Self.importedSite()
        await #expect(throws: StaticSiteWorker.AdditionError.siteChanged) { try await Self.add(to: site, replacing: []) }
        #expect(site.read("worker/worker.ts") == nil)
        #expect(try site.git(["status", "--porcelain"]).isEmpty)
    }

    /// A publish would build the site without the Worker, so the owner must be able to try again,
    /// also after the next open has committed the rest.
    @Test(arguments: [false, true])
    func aWorkerThatCouldNotBeCommittedCanBeAddedAgain(afterOpening: Bool) async throws {
        let site = try Self.importedSite()
        await #expect(throws: StaticSiteWorker.AdditionError.notCommitted) {
            try await Self.add(to: site, gitCommitBatch: { _, _, _ in nil })
        }
        #expect(site.read("worker/worker.ts") == nil)
        if afterOpening { _ = await site.migrate() }
        #expect(StaticSiteWorker.addition(sourceDirectory: site.source, templateDirectory: Self.template)
            == .available(replacing: []))

        try await Self.add(to: site, replacing: [])

        #expect(site.read("worker/worker.ts") == (try Self.current("worker/worker.ts")))
        #expect(try site.git(["status", "--porcelain"]).isEmpty)
        #expect(StaticSiteWorker.isAppOwned(sourceDirectory: site.source, templateRoot: Self.template))
    }

    @Test(arguments: [
        ("package.json", #""@dwk/indieauth": "[^"]+""#, #""@dwk/indieauth": "file:../mine""#,
         StaticSiteWorker.Blocker.packages(["@dwk/indieauth"])),
        ("tsconfig.json", #""exclude": \[[^\]]*\]"#, #""exclude": "packs""#, .typeScriptSettings),
        ("package.json", #""scripts""#, #""tasks""#, .buildScript),
    ])
    func aSiteThatCannotRunTheWorkerDoesNotGetIt(
        path: String, old: String, new: String, blocker: StaticSiteWorker.Blocker
    ) async throws {
        let site = try Self.importedSite()
        let text = try #require(site.read(path))
        let changed = text.replacingOccurrences(of: old, with: new, options: .regularExpression)
        try #require(changed != text)
        try PublishCheckoutTests.Fixture.write(changed, site.source, path)

        #expect(StaticSiteWorker.addition(sourceDirectory: site.source, templateDirectory: Self.template) == .blocked(blocker))
        await #expect(throws: StaticSiteWorker.AdditionError.siteChanged) { try await Self.add(to: site) }
        #expect(site.read("worker/worker.ts") == nil)
    }

    @Test func aSiteWithAWorkerOrAnEmDashSiteNeedsNone() throws {
        let site = try OlderSite()
        #expect(StaticSiteWorker.addition(sourceDirectory: site.source, templateDirectory: nil) == .notNeeded)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("emdash-\(UUID().uuidString).anglesite")
        defer { try? FileManager.default.removeItem(at: url) }
        let (emdash, _) = try AnglesitePackage.createSkeleton(at: url, displayName: "Blog", kind: .emdash)
        #expect(StaticSiteWorker.addition(sourceDirectory: emdash.sourceURL, templateDirectory: Self.template) == .notNeeded)
    }

    @Test(arguments: [
        (#"{"scripts":{"build":"b"}}"#, #"{"scripts":{"prebuild": "P","build":"b"}}"#),
        ("{\n\t\"scripts\": {\n\t\t\"build\": \"b\"\n\t}\n}", "{\n\t\"scripts\": {\n\t\t\"prebuild\": \"P\",\n\t\t\"build\": \"b\"\n\t}\n}"),
        // Only the list that npm reads gets it.
        (#"{"tool": {"scripts": {"a": "b"}}, "scripts": {"build": "b"}}"#,
         #"{"tool": {"scripts": {"a": "b"}}, "scripts": {"prebuild": "P","build": "b"}}"#),
        (#"{"scripts": {"prebuild": ["a"], "build": "b"}}"#, nil),
        (#"{"scripts": {}}"#, nil),
        (#"{"name": "blog"}"#, nil),
        ("not JSON", nil),
    ])
    func aSiteWithNoPrebuildScriptGetsOne(package: String, expected: String?) {
        let command = "npx tsx scripts/experiments-artifact.ts && npx tsx scripts/mcp-artifact.ts"
        #expect(StaticSiteWorker.writingWorkerImports(package) == expected?.replacingOccurrences(of: "P", with: command))
    }

    /// The template itself must meet what the app asks of a site, or no site would qualify.
    @Test func theTemplateIsReadyForItsOwnWorker() throws {
        #expect(StaticSiteWorker.excludesWorker(try Self.current("tsconfig.json")))
        #expect(StaticSiteWorker.writesWorkerImports(try Self.current("package.json")))
        for path in StaticSiteWorker.dataFiles { #expect(try Self.current(path) == "[]\n") }
    }
}
