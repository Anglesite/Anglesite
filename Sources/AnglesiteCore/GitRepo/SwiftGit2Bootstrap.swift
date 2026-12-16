#if canImport(Darwin)
import os
import SwiftGit2

/// SwiftGit2 (in-process libgit2, #640) requires `SwiftGit2Init()` before any repository
/// operation — an uninitialized call fails with "library has not been initialized" rather than
/// doing the operation. `static let` initializers run exactly once, lazily, thread-safely, on
/// first access, so every git-touching call site references `ensureInitialized` first instead of
/// each reimplementing its own once-only guard. There's no matching `SwiftGit2Shutdown()` call:
/// the app process lives for the app's lifetime, so there's nothing to release it before.
///
/// It also sets libgit2's server timeouts (#2406): libgit2 has none by default, so a stalled
/// connection (a captive portal, a dropped link) could keep a push, a snapshot fetch or the
/// history check's `origin` listing waiting for a very long time. A call past a limit fails
/// with `GIT_TIMEOUT` (`NSError.isLibGit2Timeout`), and its thread ends.
enum SwiftGit2Bootstrap {
    /// Milliseconds. `read` limits each socket read or write, not a whole transfer, so a large
    /// push that keeps moving is not cut off. The system can cap `connect` (typically at 75 s).
    static let serverTimeouts = ServerTimeouts(connect: 15_000, read: 60_000)

    static let ensureInitialized: Void = {
        _ = SwiftGit2Init()
        // A failure here (a libgit2 bump that renames the option, say) means no limits at all,
        // so it is logged, and stops a Debug build (#2406 review).
        if case .failure(let error) = SwiftGit2SetServerTimeouts(serverTimeouts) {
            Logger(subsystem: "io.dwk.anglesite", category: "SwiftGit2Bootstrap")
                .error("couldn't set libgit2 server timeouts: \(error.localizedDescription, privacy: .public)")
            assertionFailure("couldn't set libgit2 server timeouts: \(error)")
        }
    }()
}
#endif
