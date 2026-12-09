import Foundation
import Testing
@testable import AnglesiteCore

/// Resuming after going back (#2213, design doc §4, slice 4).
@Suite("ResumeDecision (#2213)")
struct ResumeDecisionTests {
    private static let monday = Date(timeIntervalSince1970: 1_800_000_000)

    private func entry(_ id: String, _ origin: PublishHistoryEntry.Origin = .edit, commit: String? = nil,
                       restoredFrom: String? = nil, at date: Date = Date(timeIntervalSince1970: 1_800_100_000)) -> PublishHistoryEntry {
        PublishHistoryEntry(versionID: id, deploymentID: "d-\(id)", publishedAt: date, sourceCommit: commit,
                            origin: origin, assetManifest: id, restoredFrom: restoredFrom)
    }

    private var wentBack: [PublishHistoryEntry] {
        [entry("v1", commit: "c1", at: Self.monday), entry("v2", commit: "c2"),
         entry("v3", .wentBack, commit: "c1", restoredFrom: "v1")]
    }

    @Test("after going back, newer work asks, offering to keep the version's files")
    func asks() {
        #expect(ResumeDecision.decide(entries: wentBack, hasNewerWork: true) == .ask(liveVersionDate: Self.monday, restoring: "c1"))
        // Couldn't tell: ask rather than publish over the earlier version.
        #expect(ResumeDecision.decide(entries: wentBack, hasNewerWork: nil) == .ask(liveVersionDate: Self.monday, restoring: "c1"))
    }

    @Test("no newer work, or no go-back, resumes at once")
    func resumes() {
        #expect(ResumeDecision.decide(entries: wentBack, hasNewerWork: false) == .resume)
        #expect(ResumeDecision.decide(entries: [entry("v1"), entry("v2")], hasNewerWork: true) == .resume)
        #expect(ResumeDecision.decide(entries: [], hasNewerWork: true) == .resume)
    }

    @Test("a version without a recorded commit can't be kept, but the question still asks")
    func noCommit() {
        let entries = [entry("v1", at: Self.monday), entry("v2"), entry("v3", .wentBack, restoredFrom: "v1")]
        #expect(ResumeDecision.decide(entries: entries, hasNewerWork: nil) == .ask(liveVersionDate: Self.monday, restoring: nil))
    }

    @Test("the restore plan writes what differs and deletes what the earlier version didn't have")
    func plan() {
        let current: [String: SourceRestore.TreeFile] = [
            "src/pages/index.astro": .init(blob: "b", mode: 0o100644),
            "src/pages/new.astro": .init(blob: "n", mode: 0o100644),
            "scripts/run.sh": .init(blob: "s", mode: 0o100644),
            "same.txt": .init(blob: "x", mode: 0o100644),
        ]
        let target: [String: SourceRestore.TreeFile] = [
            "src/pages/index.astro": .init(blob: "a", mode: 0o100644),
            "src/pages/[slug].astro": .init(blob: "g", mode: 0o100644),
            "scripts/run.sh": .init(blob: "s", mode: 0o100755),
            "same.txt": .init(blob: "x", mode: 0o100644),
        ]
        let plan = SourceRestore.plan(from: current, to: target)
        #expect(plan.write == ["scripts/run.sh", "src/pages/[slug].astro", "src/pages/index.astro"])
        #expect(plan.delete == ["src/pages/new.astro"])
        #expect(SourceRestore.plan(from: target, to: target).isEmpty)
    }
}
