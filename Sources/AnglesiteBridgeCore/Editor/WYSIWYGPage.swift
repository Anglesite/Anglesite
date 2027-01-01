import Foundation

/// The web view that shows the page, as the block editor uses it. `WKWebView` is one on the Mac; each other
/// shell has its own.
@MainActor
public protocol WYSIWYGPage: AnyObject {
    /// Runs `script` in the page's own world and doesn't wait for it. An error, such as from a page that
    /// isn't loaded yet, is ignored.
    func run(_ script: String)

    /// Runs `body` as the body of an `async` function that has `arguments` as its variables, and returns
    /// what it returns: JSON types only.
    func call(_ body: String, arguments: [String: Any], in world: WYSIWYGPageWorld) async throws -> Any?

    /// Shows the next place, or the one before it, that has `query` in it, in any letter case, and goes on at
    /// the other end of the page.
    func find(_ query: String, backwards: Bool, found: @escaping @MainActor (Bool) -> Void)

    /// Gives the page the keyboard.
    func focus()
}

/// Which variables a script sees.
public enum WYSIWYGPageWorld: Sendable {
    /// Those of the page and of the editor's engine.
    case page
    /// Its own, so that nothing in the page can change what the script finds.
    case isolated
}
