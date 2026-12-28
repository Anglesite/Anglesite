import Foundation
import Testing
@testable import AnglesiteCore

@Suite("Image preparation")
struct ImagePreparationTests {
    // MARK: Progress

    @Test("The progress is not known before the totals, and goes from 0 to 100 after them")
    func progress() {
        var progress = ImagePreparationProgress()
        #expect(progress.percent == nil)
        progress.add(.totalItems(4))
        progress.add(.totalBytes(100))
        #expect(progress.percent == 0)
        progress.add(.items(2))
        #expect(progress.percent == 37)
        progress.add(.bytes(100))
        #expect(progress.percent == 62)
        progress.add(.items(2))
        #expect(progress.percent == 100)
    }

    @Test("An image with only empty files, or with a wrong total, stays in range")
    func progressLimits() {
        var empty = ImagePreparationProgress()
        empty.add(.totalItems(2))
        empty.add(.items(1))
        #expect(empty.percent == 50)
        empty.add(.items(5))
        #expect(empty.percent == 100)
    }

    // MARK: Log lines

    @Test("The window reads each line that the boot writes")
    func logLines() {
        #expect(ImagePreparationLog.event(in: ImagePreparationLog.started) == .started)
        #expect(ImagePreparationLog.event(in: ImagePreparationLog.waiting) == .started)
        #expect(ImagePreparationLog.event(in: ImagePreparationLog.finished) == .finished)
        for percent in [0, 7, 100] {
            #expect(ImagePreparationLog.event(in: ImagePreparationLog.progress(percent)) == .progress(percent))
        }
    }

    @Test("Other lines are not events", arguments: [
        "", "[boot] VM started", "[boot] preparing app rootfs: ", "[boot] preparing app rootfs: x%",
        "[boot] preparing app rootfs: 101%", "[astro] 50%",
    ])
    func otherLines(line: String) {
        #expect(ImagePreparationLog.event(in: line) == nil)
    }

    // MARK: Startup screen

    private func preparing() -> StartupProgressEstimator {
        var estimator = StartupProgressEstimator(profile: StartupProfile(
            launchingToBuilding: 1, buildingToConnecting: 1, connectingToReady: 1))
        estimator.ingest(runtimeState: .starting(siteID: "s"), at: 0)
        estimator.ingest(logText: "[boot] importing OCI layouts into image store", at: 0)
        estimator.ingest(logText: ImagePreparationLog.started, at: 0.1)
        return estimator
    }

    @Test("The unpack has its own message and its own progress, and the bar of the start waits")
    func screenShowsUnpack() {
        var estimator = preparing()
        let before = estimator.fraction
        #expect(estimator.preparation == StartupPreparation(percent: nil))
        #expect(estimator.message == "Setting up Anglesite…")
        estimator.ingest(logText: ImagePreparationLog.progress(42), at: 60)
        estimator.tick(now: 300)
        #expect(estimator.preparation?.fraction == 0.42)
        #expect(estimator.fraction == before)
        // Lines of two threads can change places. The owner must not see the step go back.
        estimator.ingest(logText: ImagePreparationLog.progress(40), at: 301)
        #expect(estimator.preparation?.percent == 42)
    }

    @Test("After the unpack the start goes on as if no time had passed")
    func startGoesOn() {
        var estimator = preparing()
        estimator.ingest(logText: ImagePreparationLog.finished, at: 300.1)
        #expect(estimator.preparation == nil)
        #expect(estimator.message == "Building site…")
        estimator.tick(now: 300.2)
        #expect(estimator.fraction > 0.15)
        #expect(estimator.fraction < 0.35)
    }

    @Test("The time of the unpack is not saved for the next start")
    func timingLeavesUnpackOut() throws {
        var estimator = preparing()
        estimator.ingest(logText: ImagePreparationLog.finished, at: 300.1)
        estimator.ingest(logText: "Local http://localhost:4321/", at: 303)
        estimator.ingest(runtimeState: .ready(siteID: "s", url: try #require(URL(string: "http://localhost:4321/"))), at: 304)
        let profile = try #require(estimator.completedProfile)
        #expect(abs(profile.buildingToConnecting - 3) < 0.0001)
    }

    @Test("A failure in the unpack ends it")
    func failureEndsUnpack() {
        var estimator = preparing()
        estimator.ingest(runtimeState: .failed(siteID: "s", message: "stopped"), at: 400)
        #expect(estimator.preparation == nil)
        #expect(estimator.message == "")
    }
}
