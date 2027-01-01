import Foundation
import Testing
@testable import AnglesiteCore

/// #2308: the shared bound and stall advice for a Cloudflare sign-in that never reports back.
///
/// An hour stands for "never" here. On the Windows runner a test can wait some minutes for a thread, and a
/// limit of one minute is over before the test gets its turn.
@Suite struct SignInDeadlineTests {
    private actor Counter {
        private(set) var value = 0
        func bump() { value += 1 }
    }

    @Test func returnsTheResultWithoutStallAdvice() async throws {
        let stalls = Counter()
        let value = try await SignInDeadline.run(
            timeout: .seconds(3600), stallAfter: .seconds(3600),
            onStall: { await stalls.bump() },
            operation: { 42 })
        #expect(value == 42)
        #expect(await stalls.value == 0)
    }

    @Test func passesTheOperationsErrorThrough() async {
        struct Refused: Error, Equatable {}
        await #expect(throws: Refused.self) {
            try await SignInDeadline.run(
                timeout: .seconds(3600), stallAfter: .seconds(3600), onStall: {},
                operation: { () async throws -> Int in throw Refused() })
        }
    }

    /// A session that never reports back: the bound ends it, and the operation sees cancellation.
    @Test func timesOutAndCancelsTheOperation() async {
        let cancelled = Counter()
        await #expect(throws: SignInDeadline.TimedOut.self) {
            try await SignInDeadline.run(
                timeout: .milliseconds(20), stallAfter: .seconds(3600), onStall: {},
                operation: { () async throws -> Int in
                    do {
                        try await Task.sleep(for: .seconds(3600)) // sleep-is-subject: a session that never reports back
                    } catch {
                        await cancelled.bump()
                        throw error
                    }
                    return 0
                })
        }
        #expect(await cancelled.value == 1)
    }

    /// Stall advice runs once while the operation is still pending, and is done before `run` returns.
    @Test func stallAdviceRunsOnceWhilePending() async throws {
        let stalls = Counter()
        let value = try await SignInDeadline.run(
            timeout: .seconds(3600), stallAfter: .milliseconds(5),
            onStall: { await stalls.bump() },
            operation: { () async throws -> Int in
                while await stalls.value == 0 { await Task.yield() }
                return 7
            })
        #expect(value == 7)
        #expect(await stalls.value == 1)
    }

    /// The stall advice comes before the timeout, when both elapse.
    @Test func stallAdviceComesBeforeTheTimeout() async {
        let stalls = Counter()
        await #expect(throws: SignInDeadline.TimedOut.self) {
            try await SignInDeadline.run(
                timeout: .milliseconds(200), stallAfter: .milliseconds(5),
                onStall: { await stalls.bump() },
                operation: { () async throws -> Int in
                    try await Task.sleep(for: .seconds(3600)) // sleep-is-subject: a session that never reports back
                    return 0
                })
        }
        #expect(await stalls.value == 1)
    }

    /// Cancelling the caller (the sheet's Cancel button) ends the attempt with no advice.
    @Test func callerCancellationEndsTheAttempt() async {
        let stalls = Counter()
        let started = Counter()
        let task = Task {
            try await SignInDeadline.run(
                timeout: .seconds(3600), stallAfter: .seconds(3600),
                onStall: { await stalls.bump() },
                operation: { () async throws -> Int in
                    await started.bump()
                    try await Task.sleep(for: .seconds(3600)) // sleep-is-subject: a session that never reports back
                    return 0
                })
        }
        while await started.value == 0 { await Task.yield() }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await stalls.value == 0)
    }
}
