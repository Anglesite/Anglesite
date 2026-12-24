import Foundation

/// What selecting a navigator row does: navigate the preview to a route, open a file in the
/// editor, open a directory's settings, or open the site-wide Website Settings (#714).
public enum NavigatorTarget: Sendable, Equatable {
    /// Navigate the live preview to this route. Content pages and posts use this — selecting
    /// them shows the rendered page, not raw markdown; custom content editors hook this branch.
    case route(String)
    /// Open this file in the source editor. Reserved for files with no rendered form of their
    /// own: components, styles, and metadata.
    case file(FileRef)
    /// Open a content directory's settings. `collection` is the content-collection name when the
    /// directory is one (nil for plain directories); `route` is the listing route to preview.
    case directory(collection: String?, route: String)
    /// Open the site-wide Website Settings pane (#714) — the one target with no per-file subject.
    case websiteSettings
}

/// One selectable row in the navigator sidebar: a stable identity, a display title, and what
/// selecting it does. A plain value so the tree can be rebuilt wholesale on content changes
/// without SwiftUI losing row identity.
public struct NavigatorItem: Sendable, Equatable, Identifiable {
    /// Stable identifier used by SwiftUI to track the row across tree rebuilds.
    public let id: String
    /// The row's display title.
    public let title: String
    /// What selecting the row does — see ``NavigatorTarget``.
    public let target: NavigatorTarget
    /// Memberwise initializer.
    public init(id: String, title: String, target: NavigatorTarget) {
        self.id = id; self.title = title; self.target = target
    }
}

/// Derived preview route for a post: its address, or the folder that serves its collection when the
/// address isn't known.
public func postRoute(for post: SiteContentGraph.Post) -> String {
    postAddress(for: post) ?? post.routeBase ?? "/"
}

/// The post's address on the site: under the page that serves its collection when the scan found
/// one (`routeBase`, #2675), else `/<collection>/<slug>/`, the template's convention. `nil` when the
/// site works it out in code, so that nothing is saved under an address that is only a guess.
public func postAddress(for post: SiteContentGraph.Post) -> String? {
    guard post.hasKnownAddress else { return nil }
    // Percent-encode each component: a collection/slug with spaces, Unicode, or reserved chars
    // would otherwise produce an invalid URL path and 404 silently in the preview.
    let collection = post.collection.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? post.collection
    let slug = post.slug.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? post.slug
    let base = post.routeBase.map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? $0 }
    return "\(base ?? "/\(collection)/")\(slug)/"
}
