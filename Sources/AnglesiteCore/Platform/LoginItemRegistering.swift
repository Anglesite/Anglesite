import Foundation
import Synchronization
#if os(macOS)
import ServiceManagement
#endif

/// Registers (or unregisters) the app's helper as a login item. Abstracted so tests exercise the
/// decision logic without touching the real login-item database (`SMAppService` has no
/// in-memory test mode and mutates real system state).
public protocol LoginItemRegistering: Sendable {
    /// Current registration status.
    func status() -> LoginItemStatus
    /// Performs the actual registration call, unconditionally — no idempotency check here.
    /// Conformers implement this, not `register()`: the "already enabled" guard lives exactly
    /// once, in `register()`'s default implementation below, so every conformer (including
    /// `FakeLoginItemRegistering`) shares the same idempotency logic instead of each
    /// re-implementing (and potentially diverging from) it.
    func performRegistration() throws
    /// Unregisters the login item.
    func unregister() throws
}

extension LoginItemRegistering {
    /// Registers the login item. Idempotent: calling this when already `.enabled` is a no-op —
    /// `performRegistration()` is only invoked when `status()` isn't already `.enabled`.
    public func register() throws {
        guard status() != .enabled else { return }
        try performRegistration()
    }
}

/// Mirrors `SMAppService.Status`, which only macOS has.
public enum LoginItemStatus: Sendable, Equatable {
    case notRegistered
    case enabled
    case requiresApproval
    case notFound
}

#if os(macOS)
/// Production conformer over `SMAppService.loginItem`: the helper app in the main app's
/// `Contents/Library/LoginItems`. Registering it also starts it, and macOS starts it again at each
/// login. Only the main app can register it.
public struct SMAppServiceLoginItem: LoginItemRegistering {
    /// The bundle identifier of the helper that serves an iPhone or iPad (#1208).
    public static let remoteHelperIdentifier = "io.dwk.anglesite.remote"

    private let identifier: String
    private var service: SMAppService { SMAppService.loginItem(identifier: identifier) }

    /// - Parameter identifier: The helper's bundle identifier.
    public init(identifier: String = Self.remoteHelperIdentifier) {
        self.identifier = identifier
    }

    public func status() -> LoginItemStatus {
        switch service.status {
        case .notRegistered: .notRegistered
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notFound: .notFound
        @unknown default: .notFound
        }
    }

    public func performRegistration() throws {
        try service.register()
    }

    public func unregister() throws {
        try service.unregister()
    }
}
#endif

/// Test double: in-memory status, no system calls.
public final class FakeLoginItemRegistering: LoginItemRegistering {
    /// What the lock guards.
    private struct Record {
        var status: LoginItemStatus
        var registerCallCount = 0
        var unregisterCallCount = 0
    }

    private let record: Mutex<Record>

    public var registerCallCount: Int { record.withLock { $0.registerCallCount } }
    public var unregisterCallCount: Int { record.withLock { $0.unregisterCallCount } }

    public init(initialStatus: LoginItemStatus = .notRegistered) {
        self.record = Mutex(Record(status: initialStatus))
    }

    public func status() -> LoginItemStatus { record.withLock { $0.status } }

    public func performRegistration() throws {
        record.withLock { record in
            record.registerCallCount += 1
            record.status = .enabled
        }
    }

    public func unregister() throws {
        record.withLock { record in
            record.unregisterCallCount += 1
            record.status = .notRegistered
        }
    }
}
