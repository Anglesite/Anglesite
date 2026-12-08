import Foundation

/// Bounds a sign-in that can start and then never report back (#1951): macOS can accept an
/// `ASWebAuthenticationSession` and then drop it without calling back, and nothing tells the app.
/// Shared by every Cloudflare sign-in (#2308) so each flow gets the same stall advice and the
/// same upper bound, instead of one flow waiting forever.
public enum SignInDeadline {
    /// Thrown by `run(timeout:stallAfter:onStall:operation:)` when `operation` outlives `timeout`.
    public struct TimedOut: Error, Equatable {
        public init() {}
    }

    /// Races `operation` against `timeout`. Whichever finishes first wins and the other is
    /// cancelled, so a sign-in window that never reported back is torn down. If `operation` is
    /// still pending after `stallAfter`, `onStall` starts once. `operation` can finish while
    /// `onStall` is running, so `onStall` must re-check whatever it reports on before it acts;
    /// `onStall` has always finished before this function returns. Cancelling the calling task
    /// cancels `operation`, which surfaces as its own error (normally `CancellationError`).
    public static func run<T: Sendable>(
        timeout: Duration,
        stallAfter: Duration,
        onStall: @escaping @Sendable () async -> Void,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T?.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw TimedOut()
            }
            group.addTask {
                // A cancelled sleep means the race is already decided: no advice.
                guard (try? await Task.sleep(for: stallAfter)) != nil, !Task.isCancelled else { return nil }
                await onStall()
                return nil
            }
            defer { group.cancelAll() }
            // Only `operation` yields a value; the stall child yields `nil` and the timeout throws.
            while let next = try await group.next() {
                if let value = next { return value }
            }
            throw TimedOut()
        }
    }
}
