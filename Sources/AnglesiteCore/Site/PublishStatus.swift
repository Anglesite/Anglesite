import Foundation

/// What visitors see right now, as the site window's toolbar shows it (#2212): the background
/// publish queue's state (#357) combined with the site's last successful publish.
///
/// Copy-free, like ``OwnerPhrasing``: `AnglesiteCore` isn't localized, so each case's words live
/// in the app (`PublishStatusView`), where `String(localized:)` puts them in the String Catalog.
/// This type decides *which* status applies, so that rule is tested on every platform.
///
/// Kept separate from "is my work saved?": it describes the live site only.
public enum PublishStatus: Equatable, Sendable {
    /// Visitors see the latest changes.
    case live
    /// The site has never been published. Its edits wait for the owner's first Publish Site.
    case notPublishedYet
    /// An edit landed and will publish shortly.
    case changesWaiting
    /// Changes are waiting on something Anglesite needs before it can publish (a sign-in, the
    /// site's runtime starting). `reason` is the queue's raw reason, for a Details disclosure.
    case waitingToPublish(reason: String)
    /// A publish is running.
    case publishing
    /// Changes will publish when the Mac is back online.
    case waitingForConnection
    /// The safety check stopped the latest changes from going live. Shown as "Not published",
    /// and opens the blocked-publish sheet.
    case blocked(failureCount: Int)
    /// The latest publish failed. `reason` is the raw reason, for owner phrasing and Details.
    case failed(reason: String)
    /// Automatic publishing is paused (#2213, #2315): visitors see the last published version,
    /// and new changes wait until the owner resumes or chooses Publish Site.
    case paused

    /// - Parameters:
    ///   - queueState: The background publish queue's current state.
    ///   - isPublishing: Whether any publish is running, including one the owner started with
    ///     Publish Site, which the background queue doesn't see.
    ///   - lastPublished: The site's last successful publish, if any.
    ///   - hasPublishedBefore: Whether the site has ever published (`SiteSettings.workerDeployed`).
    ///     A site published before ``SiteSettings/lastPublished`` existed has no record yet but is
    ///     live all the same, so it reads Live, not "Not published yet".
    ///   - queueStateChangedAt: When `queueState` was entered. A publish that finished after that
    ///     (an owner's Publish Site after a background failure) supersedes a stale failure, block
    ///     or wait, since the live site now has the latest work.
    ///   - isPaused: Whether the owner paused automatic publishing (#2213). The queue can still
    ///     be in a failure entered while paused (a publish that was already running when the owner
    ///     paused); that failure shows while it's current, and paused shows otherwise.
    public init(
        queueState: InvisiblePublishQueue.State,
        isPublishing: Bool,
        lastPublished: SiteSettings.LastPublished?,
        hasPublishedBefore: Bool,
        queueStateChangedAt: Date,
        isPaused: Bool = false
    ) {
        if isPublishing {
            self = .publishing
            return
        }
        // Only the owner can publish a site for the first time, so what the queue holds until then
        // isn't about to reach visitors, and nothing it reports is a publish that failed.
        guard lastPublished != nil || hasPublishedBefore else {
            self = .notPublishedYet
            return
        }
        let publishedSince = lastPublished.map { $0.date >= queueStateChangedAt } ?? false
        if isPaused {
            switch queueState {
            case .publishing:
                self = .publishing
            case .blocked(let failureCount) where !publishedSince:
                self = .blocked(failureCount: failureCount)
            case .failed(let reason) where !publishedSince:
                self = .failed(reason: reason)
            default:
                self = .paused
            }
            return
        }
        switch queueState {
        case .publishing:
            self = .publishing
        case .debouncing:
            self = .changesWaiting
        case .queuedOffline:
            self = .waitingForConnection
        case .idle:
            self = .live
        case .blocked(let failureCount):
            self = publishedSince ? .live : .blocked(failureCount: failureCount)
        case .failed(let reason):
            self = publishedSince ? .live : .failed(reason: reason)
        case .deferred(let reason):
            self = publishedSince ? .live : .waitingToPublish(reason: reason)
        case .paused:
            // Paused is the owner's choice, so it stands even after a Publish Site.
            self = .paused
        }
    }

    /// How the status reads at a glance. The app pairs each with a color *and* a word (and a
    /// symbol when Differentiate Without Color is on), never color alone.
    public enum Tone: Equatable, Sendable {
        /// The live site is current.
        case good
        /// Something is on its way, or nothing has happened yet.
        case neutral
        /// Waiting on something outside Anglesite's control.
        case waiting
        /// The owner needs to look.
        case attention
        /// Publishing failed.
        case problem
    }

    public var tone: Tone {
        switch self {
        case .live: .good
        case .notPublishedYet, .changesWaiting, .publishing: .neutral
        case .waitingToPublish, .waitingForConnection, .paused: .waiting
        case .blocked: .attention
        case .failed: .problem
        }
    }

    /// The SF Symbol shown in place of the dot when Differentiate Without Color is on.
    public var symbolName: String {
        switch self {
        case .live: "checkmark.circle.fill"
        case .notPublishedYet: "circle.dashed"
        case .changesWaiting: "clock"
        case .waitingToPublish: "hourglass"
        case .publishing: "arrow.up.circle"
        case .waitingForConnection: "wifi.slash"
        case .blocked: "exclamationmark.shield.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .paused: "pause.circle"
        }
    }

    /// Whether VoiceOver should announce `new`, without moving focus. `old` is the last *settled*
    /// status (see ``isTransient``), so a failure that clears through a retry (Couldn't publish →
    /// Changes waiting → Publishing… → Live) still announces Live.
    ///
    /// Only settled outcomes are announced, and only when the outcome itself changes: Not
    /// published, Couldn't publish, Waiting for connection and Publishing paused when they begin,
    /// and Live only when it ends one of those (not a pause) or a wait. Resuming is announced by
    /// the app as "Publishing resumed" when the owner resumes, not when the next publish
    /// finishes, so it isn't repeated here. A routine edit goes Changes waiting → Publishing… → Live a
    /// few seconds after every pause in typing, and announcing any of that would talk over the
    /// owner. A new reason or failure count for the same outcome isn't news either.
    public static func shouldAnnounce(from old: PublishStatus, to new: PublishStatus) -> Bool {
        guard old.outcome != new.outcome else { return false }
        switch new {
        case .blocked, .failed, .waitingForConnection:
            return true
        case .live:
            switch old {
            case .blocked, .failed, .waitingForConnection, .waitingToPublish: return true
            default: return false
            }
        case .notPublishedYet, .changesWaiting, .waitingToPublish, .publishing:
            return false
        case .paused:
            // Announced by the action that paused it: the drawer's "Publishing stopped" (#2315),
            // or Pause Automatic Publishing and going back (#2213).
            return false
        }
    }

    /// Whether the status passes by on every edit (Changes waiting, Publishing…). The view keeps
    /// the last status that isn't transient to compare against in ``shouldAnnounce(from:to:)``.
    public var isTransient: Bool {
        switch self {
        case .changesWaiting, .publishing: true
        default: false
        }
    }

    /// The case, without its associated value.
    private var outcome: Int {
        switch self {
        case .live: 0
        case .notPublishedYet: 1
        case .changesWaiting: 2
        case .waitingToPublish: 3
        case .publishing: 4
        case .waitingForConnection: 5
        case .blocked: 6
        case .failed: 7
        case .paused: 8
        }
    }

    /// Whether the status opens the blocked-publish sheet, which says what the safety check found.
    public var opensBlockedSheet: Bool {
        if case .blocked = self { return true }
        return false
    }

    /// Whether the site with this `Config/` was ever published, as recorded there. A missing or
    /// unreadable record reads as "never", so that the app doesn't put a site online by itself.
    public static func hasBeenPublished(configDirectory: URL) async -> Bool {
        guard let settings = try? await SiteConfigStore(configDirectory: configDirectory).load() else { return false }
        return settings.lastPublished != nil || settings.workerDeployed == true
    }

    /// Records a successful publish in the site's settings, for ``SiteSettings/lastPublished``.
    /// Drops ``SiteSettings/lastBlockedPublish`` in the same write (#2490): the site is live with
    /// the latest work, so an earlier block's findings must never show again.
    /// Best effort: a settings write must never turn a successful publish into a failed one.
    ///
    /// - Returns: What was recorded, so the caller can show it without reading it back.
    @discardableResult
    public static func recordPublished(url: URL, at date: Date = .now, configDirectory: URL) async -> SiteSettings.LastPublished {
        let record = SiteSettings.LastPublished(url: url, date: date)
        _ = try? await SiteConfigStore(configDirectory: configDirectory).update {
            $0.lastPublished = record
            $0.lastBlockedPublish = nil
        }
        return record
    }

    /// Records a publish the safety check stopped, for ``SiteSettings/lastBlockedPublish``
    /// (#2490), so its findings outlive the site window. Stores exactly what the scan reported,
    /// whose excerpts are already masked. Best effort, like ``recordPublished(url:at:configDirectory:)``.
    ///
    /// - Returns: What was recorded.
    @discardableResult
    public static func recordBlocked(
        failures: [PreDeployCheck.ScanFailure],
        warnings: [PreDeployCheck.ScanWarning],
        at date: Date = .now,
        configDirectory: URL
    ) async -> SiteSettings.LastBlockedPublish {
        let record = SiteSettings.LastBlockedPublish(failures: failures, warnings: warnings, date: date)
        _ = try? await SiteConfigStore(configDirectory: configDirectory).update { $0.lastBlockedPublish = record }
        return record
    }
}
