import Foundation

/// Maps a deploy's current milestone to how many of the three phase-progress-strip panels
/// (see docs/superpowers/specs/2026-07-28-phase-progress-panels-design.md) should read as
/// filled.
///
/// Deliberately NOT built on `DeployDockProgress.fraction(forPhase:)`
/// (`Sources/AnglesiteCore/CompletionNotice.swift`): that table has no entry for
/// `websubPing`/`activityPubBackfill` (returns `nil`, meant for "don't move the Dock tile"
/// semantics), which would regress this panel count from 2 back to 1 on those two late-stage
/// milestones. This is a small, self-contained switch over the known milestone-phase strings
/// instead, with an unrecognized phase defaulting forward to 2 rather than back to 1 — a milestone
/// this function doesn't recognize by name is still assumed to be past "deploying," since new
/// milestones only ever get added after that step in practice.
public enum DeployPanelProgress {
    /// `succeeded` takes priority — a finished deploy always shows all three panels filled,
    /// regardless of the last milestone phase seen.
    public static func filledCount(currentMilestonePhase phase: String?, succeeded: Bool) -> Int {
        if succeeded { return 3 }
        switch phase {
        case nil: return 0
        case OperationProgress.deployPreflight.phase, OperationProgress.deployBuilding.phase: return 1
        default: return 2
        }
    }

    /// One named step of a publish, in the owner's terms (#2296; Meridian ▸ "Waiting": "Step 2 of
    /// 4: Checking your site for problems"). Never names the machinery (build, wrangler, Worker).
    public struct Step: Equatable, Sendable {
        public let number: Int
        public let total: Int
        public let title: String

        /// "Step 2 of 4: Checking your site for problems".
        public var caption: String { "Step \(number) of \(total): \(title)" }
    }

    /// The number of named steps in a publish.
    public static let stepCount = 4

    /// Maps the current milestone phase to its named step, in the real emission order (building,
    /// preflightScan, deploying, then the after-publish milestones). `nil` before the first
    /// milestone. An unrecognized phase reads forward as the last step, for the same reason
    /// `filledCount` reads one forward: new milestones only get added after "deploying".
    public static func step(currentMilestonePhase phase: String?) -> Step? {
        switch phase {
        case nil:
            return nil
        case OperationProgress.deployBuilding.phase:
            return Step(number: 1, total: stepCount, title: "Preparing your pages")
        case OperationProgress.deployPreflight.phase:
            return Step(number: 2, total: stepCount, title: "Checking your site for problems")
        case OperationProgress.deployDeploying.phase:
            return Step(number: 3, total: stepCount, title: "Putting your site online")
        default:
            return Step(number: 4, total: stepCount, title: "Telling other sites about your changes")
        }
    }
}
