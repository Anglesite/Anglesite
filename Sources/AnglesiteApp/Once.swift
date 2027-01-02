import Foundation

/// Resumes a continuation with the first answer, or with `late` when none comes in time: WebKit gives
/// no answer at all for a page whose scripts never end.
@MainActor
final class Once<Value: Sendable> {
    private var continuation: CheckedContinuation<Value, Never>?

    init(_ continuation: CheckedContinuation<Value, Never>, timeLimit: Duration, late: Value) {
        self.continuation = continuation
        Task {
            try? await Task.sleep(for: timeLimit)
            resume(late)
        }
    }

    func resume(_ value: Value) {
        continuation?.resume(returning: value)
        continuation = nil
    }
}
