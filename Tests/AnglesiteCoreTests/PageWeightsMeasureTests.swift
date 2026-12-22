import Testing
import Foundation
import AnglesiteTestSupport
@testable import AnglesiteCore

/// Running `scripts/page-weight.ts --pages` in the guest (#2170). Parsing and lookup are covered
/// by `PageWeightsTests` in the portable target.
struct PageWeightsMeasureTests {
    private static let list = #"{"version":1,"pages":[{"page":"/","bytes":2048,"level":"ok","shipsScript":false}]}"#

    private func makeFake(exitCode: Int32 = 0, stdout: String = Self.list) -> FakeLocalContainerControl {
        FakeLocalContainerControl(
            startResult: .failure(.virtualizationUnavailable),
            execResult: ContainerExecResult(exitCode: exitCode, stdout: stdout, stderr: ""),
            execStdoutLines: [stdout])
    }

    @Test("runs the script in the given directory and keeps the list out of the log")
    func measures() async {
        let fake = makeFake()
        let logCenter = LogCenter()
        let weights = await PageWeights.measure(
            control: fake, siteID: "s", workingDirectory: "/workspace/site", logCenter: logCenter, source: "page-weight:s")
        #expect(weights?.page(at: "/")?.bytes == 2048)
        let calls = await fake.execCalls
        #expect(calls.map(\.argv) == [["npx", "tsx", "scripts/page-weight.ts", "--pages"]])
        #expect(calls.map(\.cwd) == ["/workspace/site"])
        #expect(await logCenter.snapshot().isEmpty)
    }

    @Test("logs why a site couldn't be measured", arguments: [
        (Int32(2), "Page-weight check: 3 page(s)", "exited with code 2"),
        (Int32(0), "Page-weight check: 1 page(s)", "something other than a page list"),
    ])
    func logsFailure(exitCode: Int32, stdout: String, reason: String) async {
        let logCenter = LogCenter()
        let weights = await PageWeights.measure(
            control: makeFake(exitCode: exitCode, stdout: stdout), siteID: "s", workingDirectory: "/workspace/site",
            logCenter: logCenter, source: "page-weight:s")
        #expect(weights == nil)
        let log = await logCenter.snapshot().map(\.text)
        #expect(log.contains { $0.hasPrefix("page weights not updated: ") && $0.contains(reason) })
        #expect(log.contains(stdout))
    }

    @Test("logs only the start of a very long unreadable answer")
    func truncatesLoggedOutput() async {
        let logCenter = LogCenter()
        let long = String(repeating: "x", count: PageWeights.maximumLoggedOutput + 1)
        _ = await PageWeights.measure(
            control: makeFake(stdout: long), siteID: "s", workingDirectory: "/workspace/site",
            logCenter: logCenter, source: "page-weight:s")
        let log = await logCenter.snapshot().map(\.text)
        #expect(log.contains(String(long.dropLast())))
        #expect(!log.contains(long))
        #expect(log.last == "the rest of the script's output was left out")
    }

    @Test("a publish measures the committed checkout it built, not the preview's working copy")
    func publishMeasuresCheckout() async {
        let commit = String(repeating: "c", count: 40)
        // One canned result serves both calls: the prepare reads its last line, the list its JSON line.
        let fake = makeFake(stdout: "\(Self.list)\n\(commit)\n")
        let executor = ContainerDeployExecutor(
            control: fake, siteID: "s", configDirectory: FileManager.default.temporaryDirectory,
            logCenter: LogCenter(), workTree: .committed)
        let weights = await executor.pageWeights(source: "page-weight:s")
        #expect(weights?.count == 1)
        #expect(await fake.execCalls.map(\.cwd) == [PublishCheckout.workingCopy, executor.checkoutPath])
    }
}
