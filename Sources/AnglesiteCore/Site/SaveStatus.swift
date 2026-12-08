import Foundation

/// Whether the owner's work is saved, as the site window's toolbar shows it (#2289). Kept
/// separate from ``PublishStatus``: that one answers "what do visitors see?", this one answers
/// "is my work saved?".
///
/// Copy-free, like ``PublishStatus``: each case's words live in the app (`SaveStatusView`), where
/// `String(localized:)` puts them in the String Catalog. This type decides *which* status applies
/// and when VoiceOver hears it, so those rules are tested on every platform. ``SaveStatusPresenter``
/// decides when a change shows, so the indicator stays quiet.
public enum SaveStatus: Equatable, Sendable {
    /// Every edit is saved.
    case saved
    /// An editor holds edits that aren't saved yet. They save when the owner leaves the editor,
    /// chooses Save, or closes the window.
    case edited
    /// A save is running.
    case saving
    /// Every edit is saved on this Mac, and iCloud gets them when it's available. Reassures, never
    /// warns: nothing is at risk.
    case savedOffline
    /// The latest save failed. `reason` is the raw message, for a Details disclosure.
    case failed(reason: String)

    /// - Parameters:
    ///   - hasUnsavedEdits: Whether any editing surface holds edits not yet on disk.
    ///   - isSaving: Whether any save is running.
    ///   - failure: The message from the latest save that failed, while its edits are still
    ///     unsaved; `nil` when no save failed.
    ///   - isWaitingForICloud: Whether the site's iCloud sync waits for iCloud to be available.
    public init(hasUnsavedEdits: Bool, isSaving: Bool, failure: String?, isWaitingForICloud: Bool) {
        if isSaving {
            self = .saving
        } else if let failure {
            self = .failed(reason: failure)
        } else if hasUnsavedEdits {
            self = .edited
        } else if isWaitingForICloud {
            self = .savedOffline
        } else {
            self = .saved
        }
    }

    /// Whether the status uses the danger color. Only a failed save does: every other state,
    /// offline included, is calm.
    public var isProblem: Bool {
        if case .failed = self { return true }
        return false
    }

    /// Whether the status offers Try Again.
    public var offersRetry: Bool { isProblem }

    /// The SF Symbol shown in place of the dot when Differentiate Without Color is on.
    public var symbolName: String {
        switch self {
        case .saved: "checkmark.circle"
        case .edited: "pencil.circle"
        case .saving: "arrow.triangle.2.circlepath"
        case .savedOffline: "icloud.slash"
        case .failed: "exclamationmark.triangle.fill"
        }
    }

    /// Whether VoiceOver should announce `new`, without moving focus. `old` is the status shown
    /// before it.
    ///
    /// A failed save is announced when it begins, and so is "saved on this Mac", because the owner
    /// can't see either from the editor. "Saved" is announced when it ends an edit, a save or a
    /// failure, so ⌘S and Try Again get an answer. "Edited" and "Saving…" are never announced:
    /// they pass by on every edit and would talk over the owner's typing.
    public static func shouldAnnounce(from old: SaveStatus, to new: SaveStatus) -> Bool {
        switch new {
        case .failed:
            if case .failed = old { return false }
            return true
        case .savedOffline:
            return old != .savedOffline
        case .saved:
            switch old {
            case .edited, .saving, .failed: return true
            case .saved, .savedOffline: return false
            }
        case .edited, .saving:
            return false
        }
    }
}

/// Decides which ``SaveStatus`` the toolbar shows, so the indicator stays quiet (#2289).
///
/// - A save that finishes in under ``showSavingAfter`` never shows "Saving…": the indicator holds
///   the status it had ("Saved" or "Edited") and then moves to the result, instead of flickering.
/// - Once "Saving…" shows, it stays for at least ``minimumSavingDisplay``, so it can be read.
/// - Every other change shows at once.
///
/// Pure and clock-free: the caller passes the time in, and calls ``advance(to:)`` at
/// ``nextDeadline``.
public struct SaveStatusPresenter: Equatable, Sendable {
    /// How long a save runs before "Saving…" shows.
    public static let showSavingAfter: TimeInterval = 1
    /// How long "Saving…" stays once it shows.
    public static let minimumSavingDisplay: TimeInterval = 1

    /// The status to show now.
    public private(set) var displayed: SaveStatus
    /// The latest status received.
    public private(set) var latest: SaveStatus
    private var savingStartedAt: Date?
    private var savingShownAt: Date?

    public init(_ initial: SaveStatus = .saved, at now: Date = .now) {
        displayed = initial
        latest = initial
        if initial == .saving {
            savingStartedAt = now
            savingShownAt = now
        }
    }

    /// Records a new status at `now`.
    public mutating func receive(_ status: SaveStatus, at now: Date) {
        if status == .saving, latest != .saving {
            savingStartedAt = now
        }
        latest = status
        advance(to: now)
    }

    /// Updates ``displayed`` for the time `now`.
    public mutating func advance(to now: Date) {
        if latest == .saving {
            guard displayed != .saving, let started = savingStartedAt else { return }
            let showAt = started.addingTimeInterval(Self.showSavingAfter)
            if now >= showAt {
                displayed = .saving
                savingShownAt = showAt
            }
            return
        }
        if displayed == .saving, let shown = savingShownAt,
           now < shown.addingTimeInterval(Self.minimumSavingDisplay) {
            return
        }
        displayed = latest
        savingStartedAt = nil
        savingShownAt = nil
    }

    /// When ``displayed`` can next change without a new status, or `nil` if it can't.
    public var nextDeadline: Date? {
        if latest == .saving, displayed != .saving, let started = savingStartedAt {
            return started.addingTimeInterval(Self.showSavingAfter)
        }
        if latest != .saving, displayed == .saving, let shown = savingShownAt {
            return shown.addingTimeInterval(Self.minimumSavingDisplay)
        }
        return nil
    }
}
