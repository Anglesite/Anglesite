import Foundation
import AnglesiteCore

/// The `SiteRuntime` of a build that can't reach a Mac (#1431): one that isn't signed for iCloud's
/// database, where the iPhone and the Mac find each other. Every start settles to an honest
/// owner-facing failure. Other builds use `P2PSiteRuntime`.
public actor PendingP2PSiteRuntime: SiteRuntime {
    /// Never connected by this runtime; exists to satisfy the seam so the preview leg's edit
    /// pipeline wiring stays identical when the real runtime lands.
    public let mcpClient = MCPClient(supervisor: ProcessSupervisor())

    private let stateMachine = SiteRuntimeStateMachine()

    public init() {}

    public func start(siteID: String, siteDirectory: URL) async {
        let gen = stateMachine.beginStarting(siteID: siteID)
        stateMachine.settle(gen: gen, to: .failed(
            siteID: siteID,
            message: String(localized: "Editing from this device isn't available yet — a future update connects it to Anglesite on your Mac.")))
    }

    public func stop() async {
        stateMachine.settle(gen: stateMachine.beginAttempt(), to: .idle)
    }

    public func observe() -> AsyncStream<SiteRuntimeState> {
        stateMachine.observe()
    }
}
