// Tests/AnglesiteCoreTests/BrandVoiceGuidanceTests.swift
import Testing
import Foundation
import AnglesiteTestSupport
@testable import AnglesiteCore

@Suite struct BrandVoiceGuidanceTests {
    @Test func emptyConventionsYieldNil() {
        #expect(BrandVoiceGuidance.preamble(conventions: .empty, businessType: nil) == nil)
        #expect(BrandVoiceGuidance.preamble(conventions: nil, businessType: nil) == nil)
    }

    @Test func businessTypeAloneYieldsPreamble() {
        let p = BrandVoiceGuidance.preamble(conventions: nil, businessType: "bakery")
        #expect(p?.contains("bakery") == true)
    }

    @Test func learnedFieldsAppearInPreamble() {
        var c = ProjectConventions.empty
        c.writing.toneDescriptors = Learned(value: ["warm", "expert"], source: .inferred(confidence: 0.8), sampleSize: 12)
        c.writing.brandTerms = Learned(value: ["SourdoughLab"], source: .inferred(confidence: 0.9), sampleSize: 12)
        c.apply(.audience("home bakers"))
        c.apply(.avoidPhrases(["artisanal"]))
        let p = BrandVoiceGuidance.preamble(conventions: c, businessType: nil)
        #expect(p?.contains("warm, expert") == true)
        #expect(p?.contains("SourdoughLab") == true)
        #expect(p?.contains("home bakers") == true)
        #expect(p?.contains("artisanal") == true)
    }

    /// Zero-sample inferred values are noise, not signal — they must not leak into prompts.
    @Test func zeroSampleUnoverriddenFieldsAreSkipped() {
        var c = ProjectConventions.empty
        c.writing.toneDescriptors = Learned(value: ["stale"], source: .inferred(confidence: 0), sampleSize: 0)
        #expect(BrandVoiceGuidance.preamble(conventions: c, businessType: nil) == nil)
    }

    /// `ProjectConventionsEngine.maybeEnrich` writes `Learned(value:, source: .inferred(confidence: 1))`
    /// with no `sampleSize` — this shape must still count as signal or enricher-learned tone would
    /// never reach copy-edit/social/repurpose prompts unless the owner ran the interview.
    @Test func enricherShapedToneCountsAsSignal() {
        var c = ProjectConventions.empty
        c.writing.toneDescriptors = Learned(value: ["warm"], source: .inferred(confidence: 1)) // no sampleSize — the enricher's shape
        let p = BrandVoiceGuidance.preamble(conventions: c, businessType: nil)
        #expect(p?.contains("warm") == true)
    }

    @Test func readsBusinessTypeFromSiteConfig() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("bvg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try "BUSINESS_TYPE=bakery\nSITE_NAME=SourdoughLab\n"
            .write(to: dir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        #expect(SiteBusinessType.read(sourceDirectory: dir) == "bakery")
        #expect(SiteBusinessType.read(sourceDirectory: dir.appendingPathComponent("missing")) == nil)
    }

    @Test(arguments: [
        ("SITE_KIND=pr-agency\n", "PR agency"),
        ("SITE_KIND=downloads\n", "Downloads"),
        ("SITE_KIND=not-a-kind\n", "not a kind"),
        ("SITE_KIND=food-truck\nBUSINESS_TYPE=taco stand\n", "taco stand"),
        ("BUSINESS_TYPE=\nSITE_KIND=bakery\n", "Bakery"),
        ("SITE_NAME=Kettle\n", nil),
    ])
    func theKindSaysTheBusinessType(config: String, expected: String?) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bvg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try config.write(to: dir.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        let template = try templateRoot()
        #expect(SiteBusinessType.read(sourceDirectory: dir, template: { template }) == expected)
    }

    @Test func aKindFindsItsRowInTheTables() {
        #expect(DesignAxesCatalog.defaults(forBusinessType: "Bakery") == DesignAxesCatalog.defaults(forBusinessType: "bakery"))
        #expect(SocialPlatformCatalog.recommended(businessType: "Food truck").map(\.platform)
            == SocialPlatformCatalog.recommended(businessType: "food-truck").map(\.platform))
        #expect(SocialPlatformCatalog.recommended(businessType: "Café").map(\.platform)
            == SocialPlatformCatalog.recommended(businessType: "cafe").map(\.platform))
    }

    @Test func aKindThatIsNoBusinessFitsTheSentence() {
        let preamble = BrandVoiceGuidance.preamble(conventions: nil, businessType: "Downloads")
        #expect(preamble?.contains("Kind of website: Downloads.") == true)
    }
}
