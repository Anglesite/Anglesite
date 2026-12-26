// Tests/AnglesiteTestSupport/LockedValue.swift
// A lock-guarded value for what a `@Sendable` closure under test records (#1825).
import Synchronization

/// Holds what a `@Sendable` closure records, so that the test can read it afterwards.
///
/// A `@Sendable` closure can't change a captured `var`: the closure may run on another thread. Use
/// this in place of the `var`:
///
/// ```swift
/// let saved = LockedValue<String?>(nil)
/// let model = Model(onSave: { saved.value = $0 })
/// ```
///
/// Use ``withLock(_:)`` for a change that depends on the old value, such as a counter or an append.
public final class LockedValue<Value: Sendable>: Sendable {
    private let storage: Mutex<Value>

    /// Creates a box that holds `initialValue`.
    public init(_ initialValue: Value) {
        storage = Mutex(initialValue)
    }

    /// The current value. Each read and each write takes the lock once.
    public var value: Value {
        get { storage.withLock { $0 } }
        set { storage.withLock { $0 = newValue } }
    }

    /// Reads and changes the value under one lock.
    @discardableResult
    public func withLock<Result: Sendable>(_ body: (inout Value) -> Result) -> Result {
        storage.withLock { body(&$0) }
    }
}
