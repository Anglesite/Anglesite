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

    /// One named step of a publish (#2296; Meridian ▸ "Waiting": "Step 2 of 4: Checking your site
    /// for problems"). Copy-free, like ``PublishStatus``: `AnglesiteCore` isn't localized, so the
    /// words for each ``Kind`` live in the app (`DeployDrawerView`), where `String(localized:)`
    /// puts them in the String Catalog. This type decides *which* step applies, so that rule is
    /// tested on every platform.
    public struct Step: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            /// Step 1: the site's pages are being built.
            case preparingPages
            /// Step 2: the pre-publish safety check.
            case checkingSite
            /// Step 3: the upload that makes the site public.
            case puttingOnline
            /// Step 4, neutral: every publish's after-upload work (`finalizing`, allowlist and
            /// trust-list pushes, and anything not named below).
            case finishingUp
            /// Step 4, only while a milestone that really tells other sites is running
            /// (webmentions, syndication, WebSub, Atmosphere, ActivityPub backfill).
            case notifyingOtherSites
        }

        public let kind: Kind
        public let number: Int
        public let total: Int
    }

    /// The number of named steps in a publish.
    public static let stepCount = 4

    /// Milestone phases that tell other sites or services about the owner's changes.
    static let notifyingPhases: Set<String> = [
        OperationProgress.deployWebmentions.phase,
        OperationProgress.deployStandardSitePublishing.phase,
        OperationProgress.deployStandardSiteGraphPublishing.phase,
        OperationProgress.deploySyndicating.phase,
        OperationProgress.deployNotifyingSubscribers.phase,
        OperationProgress.deployBackfillingActivityPub.phase,
    ]

    /// Maps the current milestone phase to its named step, in the real emission order (building,
    /// preflightScan, deploying, then the after-upload milestones). `nil` before the first
    /// milestone. An unrecognized phase reads forward as the last step, for the same reason
    /// `filledCount` reads one forward: new milestones only get added after "deploying".
    ///
    /// `milestoneInProgress` is false once `DeployModel` has cleared the milestone's label but
    /// kept its phase (it keeps the phase on purpose, so the strip never moves backward). A
    /// notifying phase then reads as ``Step/Kind/finishingUp``, so the caption never claims to
    /// tell other sites after that work has ended.
    public static func step(currentMilestonePhase phase: String?, milestoneInProgress: Bool = true) -> Step? {
        let kind: Step.Kind
        switch phase {
        case nil:
            return nil
        case OperationProgress.deployBuilding.phase:
            kind = .preparingPages
        case OperationProgress.deployPreflight.phase:
            kind = .checkingSite
        case OperationProgress.deployDeploying.phase:
            kind = .puttingOnline
        case let phase? where notifyingPhases.contains(phase) && milestoneInProgress:
            kind = .notifyingOtherSites
        default:
            kind = .finishingUp
        }
        let number: Int
        switch kind {
        case .preparingPages: number = 1
        case .checkingSite: number = 2
        case .puttingOnline: number = 3
        case .finishingUp, .notifyingOtherSites: number = 4
        }
        return Step(kind: kind, number: number, total: stepCount)
    }
}
