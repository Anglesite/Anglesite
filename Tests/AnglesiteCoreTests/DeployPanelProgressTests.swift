import Testing
@testable import AnglesiteCore

struct DeployPanelProgressTests {

    @Test("No milestone yet reads as zero filled panels")
    func noMilestone() {
        #expect(DeployPanelProgress.filledCount(currentMilestonePhase: nil, succeeded: false) == 0)
    }

    @Test("preflightScan and building read as one filled panel")
    func earlyMilestones() {
        #expect(DeployPanelProgress.filledCount(
            currentMilestonePhase: OperationProgress.deployPreflight.phase, succeeded: false) == 1)
        #expect(DeployPanelProgress.filledCount(
            currentMilestonePhase: OperationProgress.deployBuilding.phase, succeeded: false) == 1)
    }

    @Test("deploying and every later milestone read as two filled panels")
    func lateMilestones() {
        let phases = [
            OperationProgress.deployDeploying.phase,
            OperationProgress.deployFinalizing.phase,
            OperationProgress.deployWebmentions.phase,
            OperationProgress.deploySyndicating.phase,
            OperationProgress.deployNotifyingSubscribers.phase,
            OperationProgress.deployBackfillingActivityPub.phase,
        ]
        for phase in phases {
            #expect(DeployPanelProgress.filledCount(currentMilestonePhase: phase, succeeded: false) == 2)
        }
    }

    @Test("An unrecognized milestone string reads forward as two filled panels, not back to zero")
    func unrecognizedMilestoneDefaultsForward() {
        #expect(DeployPanelProgress.filledCount(currentMilestonePhase: "someFutureMilestone", succeeded: false) == 2)
    }

    @Test("succeeded always reads as three filled panels, regardless of milestone")
    func succeededWins() {
        #expect(DeployPanelProgress.filledCount(
            currentMilestonePhase: OperationProgress.deployPreflight.phase, succeeded: true) == 3)
        #expect(DeployPanelProgress.filledCount(currentMilestonePhase: nil, succeeded: true) == 3)
    }

    @Test("Filled count is non-decreasing across the real emission order")
    func realEmissionOrderIsNonDecreasing() {
        // Real order (verified in DeployCommand.swift): building, preflightScan, deploying,
        // finalizing — NOT the preflight-then-build order the design doc's prose implies.
        let order = [
            OperationProgress.deployBuilding.phase,
            OperationProgress.deployPreflight.phase,
            OperationProgress.deployDeploying.phase,
            OperationProgress.deployFinalizing.phase,
        ]
        var previous = 0
        for phase in order {
            let count = DeployPanelProgress.filledCount(currentMilestonePhase: phase, succeeded: false)
            #expect(count >= previous)
            previous = count
        }
    }

    @Test("No milestone yet has no named step")
    func noMilestoneNoStep() {
        #expect(DeployPanelProgress.step(currentMilestonePhase: nil) == nil)
    }

    @Test("Named steps count up 1...4 across the real emission order")
    func namedStepsFollowEmissionOrder() {
        let order = [
            OperationProgress.deployBuilding.phase,
            OperationProgress.deployPreflight.phase,
            OperationProgress.deployDeploying.phase,
            OperationProgress.deployFinalizing.phase,
        ]
        let steps = order.compactMap { DeployPanelProgress.step(currentMilestonePhase: $0) }
        #expect(steps.map(\.number) == [1, 2, 3, 4])
        #expect(steps.map(\.kind) == [.preparingPages, .checkingSite, .puttingOnline, .finishingUp])
        #expect(steps.allSatisfy { $0.total == DeployPanelProgress.stepCount })
    }

    @Test("finalizing, which every publish emits, is the neutral Finishing Up step")
    func finalizingIsNeutral() {
        #expect(DeployPanelProgress.step(
            currentMilestonePhase: OperationProgress.deployFinalizing.phase)?.kind == .finishingUp)
    }

    @Test("Only milestones that tell other sites read as notifying, and only while running")
    func notifyingOnlyWhileANotifyingMilestoneRuns() {
        let notifying = [
            OperationProgress.deployWebmentions.phase,
            OperationProgress.deployStandardSitePublishing.phase,
            OperationProgress.deployStandardSiteGraphPublishing.phase,
            OperationProgress.deploySyndicating.phase,
            OperationProgress.deployNotifyingSubscribers.phase,
            OperationProgress.deployBackfillingActivityPub.phase,
        ]
        for phase in notifying {
            #expect(DeployPanelProgress.step(currentMilestonePhase: phase)?.kind == .notifyingOtherSites)
            // DeployModel keeps the phase but clears the label once the milestone ends.
            #expect(DeployPanelProgress.step(
                currentMilestonePhase: phase, milestoneInProgress: false)?.kind == .finishingUp)
        }
        for phase in [
            OperationProgress.deployPushingContactsAllowlist.phase,
            OperationProgress.deployPushingVouchTrustList.phase,
            "someFutureMilestone",
        ] {
            #expect(DeployPanelProgress.step(currentMilestonePhase: phase)?.kind == .finishingUp)
        }
    }

    @Test("Every after-upload milestone reads as the last step, never backward")
    func lateMilestonesReadAsLastStep() {
        let phases = [
            OperationProgress.deployFinalizing.phase,
            OperationProgress.deployWebmentions.phase,
            OperationProgress.deploySyndicating.phase,
            OperationProgress.deployNotifyingSubscribers.phase,
            OperationProgress.deployBackfillingActivityPub.phase,
            "someFutureMilestone",
        ]
        for phase in phases {
            #expect(DeployPanelProgress.step(currentMilestonePhase: phase)?.number == DeployPanelProgress.stepCount)
        }
    }
}
