import Foundation

/// One row of the Earlier Versions list (#2213, design doc §2): a publish the owner can see and,
/// unless it's live, go back to.
public struct EarlierVersion: Sendable, Equatable, Identifiable {
    public var id: String { entry.versionID }
    /// The publish this row stands for. Never a `wentBack` copy (see ``EarlierVersions/rows(from:)``).
    public let entry: PublishHistoryEntry
    /// Whether visitors see this version now: the newest publish, or the one the newest
    /// go-back copied.
    public let isLive: Bool
    /// Whether this is the oldest publish the history holds, so nothing came before it to change.
    public let isFirst: Bool
    /// Whether the site was built again to put this version live, so visitors can see pages that
    /// differ a little from the ones it was published with (#2483). Only ever `true` for the live row.
    public let isRebuilt: Bool

    public init(entry: PublishHistoryEntry, isLive: Bool, isFirst: Bool, isRebuilt: Bool = false) {
        self.entry = entry
        self.isLive = isLive
        self.isFirst = isFirst
        self.isRebuilt = isRebuilt
    }
}

/// What the Earlier Versions sheet lists and says (#2213, design doc §2). Copy-free, like
/// ``PublishStatus``: the app words it; this decides which rows show and what each would undo.
public enum EarlierVersions {
    /// The publish visitors see now: the newest entry, or, when that is a go-back, the entry it
    /// copied. `nil` with no history.
    public static func liveVersion(in entries: [PublishHistoryEntry]) -> PublishHistoryEntry? {
        guard let newest = entries.last else { return nil }
        guard newest.origin == .wentBack else { return newest }
        return entries.last { $0.versionID == newest.restoredFrom && $0.origin != .wentBack } ?? newest
    }

    /// Whether the newest publish is a go-back, so the site's files may hold newer work than
    /// visitors see. While publishing is paused after one, Resume Publishing and Publish Site ask
    /// first (``ResumeDecision``, #2486).
    public static func isGoneBack(in entries: [PublishHistoryEntry]) -> Bool {
        entries.last?.origin == .wentBack
    }

    /// The list, newest first. A `wentBack` entry isn't a row of its own: it marks the row it
    /// copied as live, so the list shows versions the owner chose, not copies. Rows that can't
    /// be gone back to (no verified file list) are left out, except the live one, which is
    /// always shown so the owner can see where the site is.
    public static func rows(from entries: [PublishHistoryEntry]) -> [EarlierVersion] {
        let live = liveVersion(in: entries)
        return entries.reversed().compactMap { entry in
            guard entry.origin != .wentBack else { return nil }
            let isLive = entry.versionID == live?.versionID
            guard isLive || entry.assetManifest != nil else { return nil }
            return EarlierVersion(
                entry: entry, isLive: isLive, isFirst: entry.versionID == entries.first?.versionID,
                isRebuilt: isLive && isRebuilt(entries.last, from: entry))
        }
    }

    /// Whether `newest` went back to `original` by building it again: then its files are its own.
    /// A go-back that reused the files Cloudflare still held points at the original's list.
    private static func isRebuilt(_ newest: PublishHistoryEntry?, from original: PublishHistoryEntry) -> Bool {
        guard let newest, newest.origin == .wentBack, newest.restoredFrom == original.versionID else { return false }
        return newest.assetManifest != original.assetManifest
    }

    /// What a publish changed, as its row says it.
    public enum Changes: Sendable, Equatable {
        /// The pages whose files changed, as routes. Empty when none did.
        case pages([String])
        /// A server-rendered (EmDash) site: its pages aren't files, so which ones changed isn't
        /// known, and its articles aren't part of a publish. What a publish carries is the
        /// site's design and code (#2484).
        case designOrCode
    }

    /// What `row`'s publish changed, or `nil` when that isn't known. A server-rendered site's
    /// answer doesn't come from comparing files, so it doesn't need them: every publish after the
    /// first changed design or code, even when this one or the one before has no file list.
    public static func changes(in row: EarlierVersion, serverRendered: Bool) -> Changes? {
        if serverRendered { return row.isFirst ? nil : .designOrCode }
        return row.entry.changedPages.map(Changes.pages)
    }

    /// The pages going from `live` back to `chosen` would change, as routes (`/`, `/menu/`):
    /// what the owner's site "will lose". `nil` when either file list is unknown.
    public static func pagesChanged(goingBackTo chosen: AssetManifest?, from live: AssetManifest?) -> [String]? {
        guard let chosen, let live else { return nil }
        return PublishHistoryStore.changedPages(from: chosen, to: live)
    }

    /// A page's name from its route, for a site with no better title to hand: the last path
    /// segment with dashes and underscores as spaces and the first letter capitalized
    /// (`/our-menu/` → "Our menu", `/404.html` → "404"). `nil` for the home page, which the app names itself.
    public static func pageName(forRoute route: String) -> String? {
        guard var last = route.split(separator: "/").last.map(String.init) else { return nil }
        if last.lowercased().hasSuffix(".html") { last.removeLast(5) }
        let words = last.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
        guard let first = words.first else { return nil }
        return first.uppercased() + words.dropFirst()
    }
}
