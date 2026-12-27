// The effects of a site that already existed get the template's repairs, unless its owner changed them (#2753).
import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteCore

@Suite("An older site's unchanged effects get the template's repairs (#2753)")
struct EffectComponentsRefreshTests {
    private static let template = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/Template", isDirectory: true)
    private static let blob = "src/components/effects/BlobMorph.astro"

    /// `BlobMorph.astro` as the template shipped it until #2753.
    private static let earlierBlob = #"""
        ---
        /**
         * Effects gallery — Generative Art (#768). An organic blob shape that continuously morphs
         * between rounded shapes, creating an ever-shifting form. Pure CSS animation, no runtime JS.
         */
        interface Props {
          color?: string;
          size?: string;
        }
        const { color = "currentColor", size = "320px" } = Astro.props;
        ---
        <div class="blob-morph" style={`--blob-color: ${color}; --blob-size: ${size}`}></div>

        <style>
          .blob-morph {
            width: var(--blob-size, 320px);
            height: var(--blob-size, 320px);
            background: color-mix(in srgb, var(--blob-color, currentColor) 25%, transparent);
            animation: blob-morph-shift 12s ease-in-out infinite;
          }
          @keyframes blob-morph-shift {
            0%, 100% { border-radius: 42% 58% 65% 35% / 45% 40% 60% 55%; }
            33% { border-radius: 60% 40% 30% 70% / 55% 65% 35% 45%; }
            66% { border-radius: 35% 65% 55% 45% / 40% 30% 70% 60%; }
          }
          @media (prefers-reduced-motion: reduce) {
            .blob-morph { animation: none; border-radius: 45% 55% 60% 40% / 50% 45% 55% 50%; }
          }
        </style>

        """#

    private static func read(_ path: String, in root: URL = template) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    /// A site with these files, and a template with only what this step reads.
    private static func site(_ files: [String: String]) throws -> (source: URL, template: URL) {
        let shipped = try [blob, EffectComponentsRefresh.scriptTheyLoad].reduce(into: [:]) { $0[$1] = try read($1) }
        return (try writeSiteTree(prefix: "effects-site", files), try writeSiteTree(prefix: "effects-template", shipped))
    }

    @Test("every listed component is in the template, with a copy that isn't an earlier one")
    func listMatchesTemplate() throws {
        for (component, hashes) in EffectComponentsRefresh.earlierShippedHashes {
            let current = try Self.read("\(EffectComponentsRefresh.directory)/\(component).astro")
            #expect(!hashes.contains(VectorMath.stableHash(current)), "\(component)")
            #expect(!current.contains("infinite"), "\(component)")
        }
    }

    @Test("a copy that the owner changed stays, and so does every copy until the script is there")
    func leavesTheRest() throws {
        let script = try Self.read(EffectComponentsRefresh.scriptTheyLoad)
        let changed = Self.earlierBlob.replacingOccurrences(of: "12s", with: "20s")
        for files in [
            [Self.blob: changed, EffectComponentsRefresh.scriptTheyLoad: script],
            [Self.blob: Self.earlierBlob],
            [Self.blob: Self.earlierBlob, EffectComponentsRefresh.scriptTheyLoad: "// older"],
            [EffectComponentsRefresh.scriptTheyLoad: script],
        ] {
            let (source, template) = try Self.site(files)
            defer { for url in [source, template] { try? FileManager.default.removeItem(at: url) } }
            let result = EffectComponentsRefresh.apply(sourceDirectory: source, templateDirectory: template)
            #expect(result.replaced.isEmpty && result.failed.isEmpty)
            #expect((try? Self.read(Self.blob, in: source)) == files[Self.blob])
        }
    }

    @Test("opening the site brings the script and then the effect, once, and the notice names it")
    func opensOlderSite() async throws {
        let (source, template) = try Self.site([Self.blob: Self.earlierBlob, ".site-config": "SECURITY_TXT_MODE=disabled\n"])
        let config = try writeSiteTree(prefix: "effects-config", [:])
        defer { for url in [source, template, config] { try? FileManager.default.removeItem(at: url) } }
        func open() async -> ExistingSiteMigration.Report {
            await ExistingSiteMigration.runNoninteractively(
                sourceDirectory: source, configDirectory: config, templateDirectory: template,
                source: "test", logCenter: LogCenter(), gitCommitBatch: { _, _, _ in "sha" })
        }

        let report = await open()
        #expect(report.touchedPaths.contains(Self.blob))
        #expect(try Self.read(Self.blob, in: source) == Self.read(Self.blob))
        let notice = try #require(SiteOpenUpdateNotice.build(migration: report))
        #expect(notice.details.contains { $0.contains("Moving effects") })
        #expect(await !open().touchedPaths.contains(Self.blob))
    }
}
