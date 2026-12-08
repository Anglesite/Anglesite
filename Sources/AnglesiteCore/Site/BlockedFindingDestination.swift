import Foundation

/// Where a blocked-publish finding's "Show the Page" button takes the owner (#2288). Pure and
/// stateless, like ``SiteSearchDestination``, so the branch worth testing lives in
/// AnglesiteCore and `SiteWindowModel` only executes the result.
public enum BlockedFindingDestination: Equatable, Sendable {
    /// Select this row in the Site Navigator. This is the same path a sidebar click takes, so
    /// the preview, inspector, and Related Pages panel stay in sync.
    case navigator(id: String)
    /// No navigator row shows this page (the tree is still loading, or the page is generated):
    /// show the address in the preview.
    case preview(route: String)

    /// Resolves a finding's page address (``PreDeployCheck/pageAddress(forPublishedFile:)``,
    /// for example `/contact/`) to a destination.
    ///
    /// The navigator keys pages without a trailing slash (`/contact`), and directories with one
    /// (`/notes/`). The built output's address always has the slash for an `index.html`, so the
    /// match tries the address as given, then the other form.
    public static func resolve(pageAddress: String, navigatorRouteIDs: [String: String]) -> Self {
        for candidate in candidates(for: pageAddress) {
            if let id = navigatorRouteIDs[candidate] { return .navigator(id: id) }
        }
        return .preview(route: pageAddress)
    }

    private static func candidates(for address: String) -> [String] {
        guard address != "/" else { return ["/"] }
        if address.hasSuffix("/") { return [address, String(address.dropLast())] }
        return [address, address + "/"]
    }
}
