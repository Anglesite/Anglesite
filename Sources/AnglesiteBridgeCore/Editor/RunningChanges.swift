/// The changes of a site that still run. Undo waits for them, because a change gets its step only at its end:
/// an Undo before that takes back the change before it.
@MainActor
public final class RunningChanges {
    private var count = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    public init() {}

    /// Whether a change runs now.
    public var isRunning: Bool { count > 0 }

    /// Starts a change. Call ``end()`` once, when Undo has its step.
    public func begin() { count += 1 }

    /// Ends a change that ``begin()`` started.
    public func end() {
        count -= 1
        guard count == 0 else { return }
        let all = waiting
        waiting = []
        for one in all { one.resume() }
    }

    /// Waits until no change runs.
    public func finish() async {
        guard count > 0 else { return }
        await withCheckedContinuation { waiting.append($0) }
    }
}
