import Foundation
import Synchronization

/// The owner's Cancel for one publish (#2315), and the single point after which it no longer
/// applies.
///
/// A publish can only be stopped while nothing about the live site has changed: after the
/// target's `prepare` step (which creates hosting resources and records their ids) and before its
/// `publish` step (the upload). `DeployCommand` opens the window when the build starts
/// (``openForCancel()``) and closes it, atomically, just before the upload
/// (``commitToPublish()``). A Cancel that arrives at the same moment as the upload therefore
/// either wins (the upload never starts) or loses (``requestCancel()`` returns `false` and the
/// publish completes) — never both.
///
/// `DeployModel` binds one to ``current`` for each publish the owner asks for, in the window or
/// from Siri, Shortcuts or AppleScript (#2616); a background publish and most tests bind none, so
/// `DeployCommand` behaves as before.
public final class PublishCancellation: Sendable {
    /// Where the publish stands, as far as Cancel is concerned.
    public enum State: Equatable, Sendable {
        /// Before the build: authorizing and creating hosting resources. Not cancellable.
        case waiting
        /// Building and checking the site. Cancel stops the publish here.
        case cancellable
        /// The upload has started. Cancel no longer applies.
        case committed
        /// The owner stopped the publish. Nothing went public.
        case canceled
    }

    /// The gate for the publish running in the current task, if the caller bound one.
    @TaskLocal public static var current: PublishCancellation?

    /// What the lock guards.
    private struct Gate {
        var state: State = .waiting
        var cancelWanted = false
        var stop: (@Sendable () -> Void)?
    }

    private let gate = Mutex(Gate())
    private let onCommit: @Sendable () -> Void

    /// `onCommit` runs once, outside the lock, when ``commitToPublish()`` closes the window — so a
    /// UI can stop offering Cancel at that moment, rather than when the target's first upload
    /// milestone arrives (which can follow a network round trip, #2322 review).
    public init(onCommit: @escaping @Sendable () -> Void = {}) {
        self.onCommit = onCommit
    }

    public var state: State { gate.withLock { $0.state } }

    /// True once the owner's Cancel has taken effect.
    public var isCanceled: Bool { state == .canceled }

    /// Sets what stops the publish's work: `stop` runs once, outside the lock, when a Cancel takes
    /// effect. Set it before anything can cancel.
    public func onCancel(_ stop: @escaping @Sendable () -> Void) {
        gate.withLock { $0.stop = stop }
    }

    /// Called by `DeployCommand` as the build starts. Only moves `waiting` → `cancellable`, or on
    /// to `canceled` if ``requestCancelOnceAllowed()`` was called before.
    public func openForCancel() {
        let cancelsNow = gate.withLock { gate in
            guard gate.state == .waiting else { return false }
            gate.state = .cancellable
            return gate.cancelWanted
        }
        if cancelsNow { requestCancel() }
    }

    /// The owner's Cancel. Returns `true` if it took effect. Returns `false`, and changes nothing,
    /// before the build or once the upload has started.
    @discardableResult
    public func requestCancel() -> Bool {
        let (tookEffect, stop): (Bool, (@Sendable () -> Void)?) = gate.withLock { gate in
            guard gate.state == .cancellable else { return (false, nil) }
            gate.state = .canceled
            return (true, gate.stop)
        }
        stop?()
        return tookEffect
    }

    /// A Cancel the owner can't press a second time, such as Siri's (#2616). Before the build it
    /// waits, and takes effect as the build starts, so the site isn't published after all. Once
    /// the upload has started it does nothing, like ``requestCancel()``.
    public func requestCancelOnceAllowed() {
        gate.withLock { gate in
            if gate.state == .waiting { gate.cancelWanted = true }
        }
        requestCancel()
    }

    /// Called by `DeployCommand` just before the upload. Returns `false` if the owner already
    /// canceled, in which case the upload must not start.
    public func commitToPublish() -> Bool {
        let previous = gate.withLock { gate in
            let previous = gate.state
            if previous != .canceled { gate.state = .committed }
            return previous
        }
        guard previous != .canceled else { return false }
        if previous != .committed { onCommit() }
        return true
    }

    /// `DeployCommand.Result.failed` reason for a publish the owner stopped. Callers that hold
    /// the gate check ``isCanceled`` rather than matching this text.
    public static let canceledReason = "publish canceled by the owner before upload"
}
