import Foundation

/// Side-effecting content operations an intent can drive (A.5, #139). Reads (search, status) go
/// straight to `SiteContentGraph`; this service covers the operations that spawn the plugin's MCP
/// server — `create_page` / `create_post` — so they're injectable behind a test seam the way
/// `SiteOperationsService` is for deploy/backup/audit.
public protocol ContentOperationsService: Sendable {
    /// Scaffold a new page. `name` seeds the title; a `nil` route is derived from it. Progress
    /// steps stream through `onProgress` so intent and GUI callers can show the same phases.
    func createPage(siteID: String, name: String, route: String?, onProgress: ProgressHandler?) async -> ContentCreateResult
    /// Scaffold a new collection entry. `nil`/empty `collection` falls back to the site's own blog
    /// collection (`PostCollectionResolver`, #1716); a `nil` slug is derived from `title`.
    func createPost(siteID: String, title: String, collection: String?, slug: String?, onProgress: ProgressHandler?) async -> ContentCreateResult
    /// Whether a new entry in `collection` starts as a draft, so that visitors don't see it. Not
    /// every collection has drafts: the template's `announcements` has none. `nil`/empty
    /// `collection` means the one that ``createPost(siteID:title:collection:slug:onProgress:)``
    /// picks. Ask the owner first when this is `false` and nothing else shows them the entry (#2755).
    func newEntryIsDraft(siteID: String, collection: String?) async -> Bool
    /// Scaffold a typed entry (V-1.2 personal/business content types) from the content-type registry.
    /// `typeID` is a registry id (`note`, `article`, …); `title` seeds the name/title field and the
    /// slug. Collection-stored types only — non-collection types (e.g. the `profile` identity singleton)
    /// report `.failed` — use `createTypedSingleton`.
    func createTyped(siteID: String, typeID: String, title: String, onProgress: ProgressHandler?) async -> ContentCreateResult
    /// Scaffold a per-site singleton content entry (e.g. the `profile` identity). `typeID` is a
    /// registry id whose descriptor has a `singletonSlot`; `title` seeds the name field. Singleton
    /// types only — collection-stored types report `.failed` — use `createTyped`. Runtimes that
    /// can't create singletons inherit the default implementation below, which reports `.failed`.
    func createTypedSingleton(siteID: String, typeID: String, title: String, onProgress: ProgressHandler?) async -> ContentCreateResult
}

public extension ContentOperationsService {
    /// Default witness for a runtime that can't read the site's schema: `false`, so the caller asks.
    func newEntryIsDraft(siteID: String, collection: String?) async -> Bool { false }

    /// Progress-less convenience — the requirement with `onProgress: nil`, so callers with no
    /// progress UI (tests, batch paths) don't have to spell it.
    func createPage(siteID: String, name: String, route: String?) async -> ContentCreateResult {
        await createPage(siteID: siteID, name: name, route: route, onProgress: nil)
    }
    /// Progress-less convenience — the requirement with `onProgress: nil`.
    func createPost(siteID: String, title: String, collection: String?, slug: String?) async -> ContentCreateResult {
        await createPost(siteID: siteID, title: title, collection: collection, slug: slug, onProgress: nil)
    }
    /// Progress-less convenience — the requirement with `onProgress: nil`.
    func createTyped(siteID: String, typeID: String, title: String) async -> ContentCreateResult {
        await createTyped(siteID: siteID, typeID: typeID, title: title, onProgress: nil)
    }
    /// Progress-less convenience — the requirement with `onProgress: nil`.
    func createTypedSingleton(siteID: String, typeID: String, title: String) async -> ContentCreateResult {
        await createTypedSingleton(siteID: siteID, typeID: typeID, title: title, onProgress: nil)
    }

    /// Default witness for runtimes with no path to create singleton content (e.g.
    /// `RemoteSandboxSiteRuntime`, `LocalContainerSiteRuntime`) — `NativeContentOperations` overrides
    /// this with the real implementation.
    func createTypedSingleton(siteID: String, typeID: String, title: String, onProgress: ProgressHandler?) async -> ContentCreateResult {
        .failed(reason: "This runtime cannot create singleton content types")
    }
}

/// Why a content operation failed, for owner copy (#2292). `reason` stays the full text for the
/// assistant's tool results and Show Details; `kind` lets the app say the one thing the owner can
/// act on without quoting a path or an error.
public enum ContentFailureKind: Sendable, Equatable {
    /// Something already exists where the new item would go (a page, entry, component or variant).
    case alreadyExists
    /// The item to change isn't there any more.
    case notFound
    /// The change is on disk, but committing it to the site's history failed.
    case savedButNotCommitted
    /// Anything else: a thrown error, or a refusal with no owner action.
    case other
}

/// Outcome of a `create_page` / `create_post` / `create_content` call.
public enum ContentCreateResult: Sendable, Equatable {
    /// `identifier` is the route (page) or slug (post / typed entry). `filePath` is relative to the site root.
    case created(filePath: String, identifier: String)
    /// The site id didn't resolve to a known site directory.
    case siteNotFound
    /// The plugin reported an error, the MCP server couldn't start, or the reply was unparseable.
    /// `kind` defaults to `.other`, so a runtime that can't classify needs no change.
    case failed(reason: String, kind: ContentFailureKind = .other)
}

/// Outcome of a `delete_content` call.
public enum ContentDeleteResult: Sendable, Equatable {
    /// The file was removed; `filePath` is relative to the site root, matching
    /// ``ContentCreateResult/created(filePath:identifier:)``.
    case deleted(filePath: String)
    /// The site id didn't resolve to a known site directory.
    case siteNotFound
    /// The file didn't exist, or the git delete+commit failed (dirty tree, no HEAD copy,
    /// rejecting hook, git missing). `kind` defaults to `.other`.
    case failed(reason: String, kind: ContentFailureKind = .other)
}
