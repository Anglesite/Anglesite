// The cookie banner and the install prompt of a site that already existed close, and keep their owner's changes (#2994).
import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteCore

@Suite("The cookie banner and the install prompt of an older site close (#2994)")
struct PopUpPartsRepairTests {
    private typealias Part = PopUpPartsRepair.Part
    private static let template = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/Template", isDirectory: true)
    private static let banner = Part.consentBanner.componentPath
    private static let bannerScript = Part.consentBanner.scriptPath
    private static let prompt = Part.installPrompt.componentPath
    private static let promptScript = Part.installPrompt.scriptPath

    private static func read(_ path: String, in root: URL = template) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    /// A file as the template shipped it before.
    private static func earlier(_ name: String) throws -> String {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures/PopUps"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Runs the repair on a site with `files`, and gives the site's files after it.
    private static func repair(_ files: [String: String]) throws -> (outcome: PopUpPartsRepair.Outcome, after: [String: String]) {
        let source = try writeSiteTree(prefix: "popups-site", files)
        defer { try? FileManager.default.removeItem(at: source) }
        let outcome = PopUpPartsRepair.apply(sourceDirectory: source, templateDirectory: template)
        let paths = [banner, bannerScript, prompt, promptScript]
        return (outcome, paths.reduce(into: [:]) { $0[$1] = try? read($1, in: source) })
    }

    @Test("the template's own copies aren't on the lists of earlier ones, and have a rule that closes them")
    func listsMatchTemplate() throws {
        for part in Part.allCases {
            let component = try Self.read(part.templatePath)
            let script = try Self.read(part.scriptPath)
            #expect(!part.earlierComponents.contains(PortableSHA256.hexDigest(of: Array(component.utf8))), "\(part)")
            #expect(!part.earlierScripts.contains(PortableSHA256.hexDigest(of: Array(script.utf8))), "\(part)")
            #expect(component.contains(part.loadsScript) && component.contains("[hidden]"), "\(part)")
        }
    }

    @Test("unchanged copies become the template's, also from a site without the scripts", arguments: ["ConsentBanner.astro", "ConsentBanner-first.astro"])
    func replacesShippedCopies(name: String) throws {
        for script in [nil, try Self.earlier("consent-banner.js.txt")] {
            var files = [Self.banner: try Self.earlier(name), Self.prompt: try Self.earlier("InstallPrompt.astro")]
            files[Self.bannerScript] = script
            let (outcome, after) = try Self.repair(files)
            #expect(outcome.closes == [.consentBanner, .installPrompt])
            #expect(outcome.keptChanges.isEmpty && outcome.left.isEmpty && outcome.failed.isEmpty)
            #expect(after[Self.banner] == (try Self.read(Part.consentBanner.templatePath)))
            #expect(after[Self.prompt] == (try Self.read(Part.installPrompt.templatePath)))
            #expect(after[Self.bannerScript] == (try Self.read(Self.bannerScript)))
            #expect(after[Self.promptScript] == (try Self.read(Self.promptScript)))
            #expect(try Self.repair(after).outcome == PopUpPartsRepair.Outcome(), "a second pass does nothing")
        }
    }

    @Test("a copy that its owner changed keeps each change, and gets only the rule")
    func keepsOwnersChanges() throws {
        let edited = try Self.earlier("ConsentBanner.astro").replacingOccurrences(of: "Accept all", with: "Fine by me")
        let editedPrompt = try Self.earlier("InstallPrompt.astro").replacingOccurrences(of: "Not now", with: "No, thanks")
        let ownScript = "// my own\n"
        let (outcome, after) = try Self.repair([
            Self.banner: edited, Self.prompt: editedPrompt, Self.bannerScript: ownScript,
        ])
        #expect(outcome.closes == [.consentBanner, .installPrompt] && outcome.keptChanges == outcome.closes)
        #expect(after[Self.bannerScript] == ownScript)
        for (path, before, part) in [(Self.banner, edited, Part.consentBanner), (Self.prompt, editedPrompt, .installPrompt)] {
            let now = try #require(after[path])
            #expect(now != before && now.replacingOccurrences(of: part.closingRule, with: "") == before)
            #expect(now.contains("<style>\(part.closingRule)\n"))
        }
        #expect(try Self.repair(after).outcome == PopUpPartsRepair.Outcome(), "a second pass does nothing")
    }

    /// The template's preferences are a dialog, which an older script doesn't open.
    @Test("an unchanged banner whose script is its owner's own gets only the rule")
    func keepsPartOfOwnersScript() throws {
        let banner = try Self.earlier("ConsentBanner.astro")
        let ownScript = try Self.earlier("consent-banner.js.txt") + "// my own\n"
        let (outcome, after) = try Self.repair([Self.banner: banner, Self.bannerScript: ownScript])
        #expect(outcome == PopUpPartsRepair.Outcome(
            changed: [Self.banner], closes: [.consentBanner], keptChanges: [.consentBanner]))
        #expect(after[Self.bannerScript] == ownScript)
        #expect(after[Self.banner]?.replacingOccurrences(of: Part.consentBanner.closingRule, with: "") == banner)
    }

    @Test("a copy that closes already, or that is too different, stays as it is")
    func leavesTheRest() throws {
        let edited = try Self.earlier("ConsentBanner.astro").replacingOccurrences(of: "Accept all", with: "OK")
        let script = try Self.read(Self.bannerScript)
        let closes = edited + "<style>.consent-banner[hidden] { display: none }</style>"
        #expect(try Self.repair([Self.banner: closes, Self.bannerScript: script]).outcome == PopUpPartsRepair.Outcome())

        for copy in [
            edited + "<style>p { color: red }</style>",
            edited.replacingOccurrences(of: "src=\"/scripts/consent-banner.js\"", with: "src=\"/mine.js\""),
            try Self.earlier("ConsentBanner-first.astro").replacingOccurrences(of: "Accept all", with: "OK"),
        ] {
            let (outcome, after) = try Self.repair([Self.banner: copy, Self.bannerScript: script])
            #expect(outcome == PopUpPartsRepair.Outcome(left: [Self.banner]))
            #expect(after[Self.banner] == copy)
            // The notice mustn't say that it closes now, also when its script comes.
            let without = try Self.repair([Self.banner: copy]).outcome
            #expect(without.closes.isEmpty && without.left == [Self.banner])
        }
    }

    @Test("a site without these parts, and a pass without the template, get nothing")
    func needsBoth() throws {
        let (outcome, after) = try Self.repair(["src/pages/index.astro": ""])
        #expect(outcome == PopUpPartsRepair.Outcome() && after.isEmpty)
        let source = try writeSiteTree(prefix: "popups-site", [Self.banner: try Self.earlier("ConsentBanner.astro")])
        defer { try? FileManager.default.removeItem(at: source) }
        #expect(PopUpPartsRepair.apply(sourceDirectory: source, templateDirectory: nil) == PopUpPartsRepair.Outcome())
    }

    @Test("opening the site repairs it once, and the notice says what changed and what stayed")
    func opensOlderSite() async throws {
        let source = try writeSiteTree(prefix: "popups-site", [
            Self.banner: try Self.earlier("ConsentBanner.astro").replacingOccurrences(of: "Accept all", with: "OK"),
            Self.bannerScript: try Self.earlier("consent-banner.js.txt"),
            Self.prompt: try Self.earlier("InstallPrompt.astro"),
            ".site-config": "SECURITY_TXT_MODE=disabled\n",
        ])
        let config = try writeSiteTree(prefix: "popups-config", [:])
        // Only what this step reads, so that the other steps have nothing to do.
        let small = try writeSiteTree(prefix: "popups-template", try Part.allCases.reduce(into: [:]) {
            $0[$1.templatePath] = try Self.read($1.templatePath)
            $0[$1.scriptPath] = try Self.read($1.scriptPath)
        })
        defer { for url in [source, config, small] { try? FileManager.default.removeItem(at: url) } }
        func open() async -> ExistingSiteMigration.Report {
            await ExistingSiteMigration.runNoninteractively(
                sourceDirectory: source, configDirectory: config, templateDirectory: small,
                source: "test", logCenter: LogCenter(), gitCommitBatch: { _, _, _ in "sha" })
        }

        let report = await open()
        for path in [Self.banner, Self.bannerScript, Self.prompt, Self.promptScript] {
            #expect(report.touchedPaths.contains(path), "\(path)")
        }
        let details = try #require(SiteOpenUpdateNotice.build(migration: report)).details
        #expect(details.contains { $0.contains("Cookie banner") && $0.contains("Install prompt") })
        #expect(details.contains(
            "Your cookie banner now closes when a visitor answers it. Your own changes to it are still there. Publish your site to bring this online."))
        #expect(details.contains("Your install prompt now closes when a visitor answers it. Publish your site to bring this online."))
        #expect(await open().popUpsThatClose.isEmpty)
    }
}
