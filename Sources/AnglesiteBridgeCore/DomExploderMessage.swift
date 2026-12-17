import Foundation

/// A message from the 3D DOM exploder (#1999) on the `domExploder` script-message namespace —
/// the portable half of the bridge, so each platform's webview adapter (`WKWebView` today) only
/// unwraps the raw body and hands it here.
///
/// The JS side is `JS/wysiwyg-engine/src/dom-exploder/stage.ts` (`DomExploderMessage`). It posts
/// two kinds of message, and neither expects a reply:
///
/// - `{type: "state", open: Bool}` each time the exploder opens or closes, so the native
///   View-menu item can read **Explode DOM** or **Collapse DOM** truthfully. The exploder can
///   close itself (Escape, the HUD's close button), so the native side can't track this alone.
/// - `{type: "pick", summary: {..., line: String}}` when the owner clicks a box. `line` is the
///   finished Debug Pane line (e.g. `exploder: main > div.card (depth 4, 312×88)`); the other
///   summary fields are for later consumers and are not read here.
///
/// The namespace is separate from `wysiwyg` on purpose (design doc §8): the exploder is a
/// development aid, and keeping it out of `WYSIWYGOpsDispatcher` keeps the editor's own message
/// schema unchanged.
public enum DomExploderMessage: Equatable, Sendable {
    /// The script-message namespace the exploder posts to
    /// (`window.webkit.messageHandlers.domExploder`).
    public static let scriptMessageNamespace = "domExploder"

    /// The exploder opened (`true`) or closed (`false`).
    case state(open: Bool)
    /// The owner clicked a box; `line` is what the Debug Pane shows for it.
    case pick(line: String)

    /// Decodes the plain object a webview hands over as the message body (`WKScriptMessage.body`
    /// on macOS: `NSDictionary`/`NSString`/`NSNumber`). `nil` for any shape this doesn't
    /// recognize, so a malformed message is dropped instead of guessed at.
    public init?(body: Any?) {
        guard let object = body as? [String: Any], let type = object["type"] as? String else { return nil }
        switch type {
        case "state":
            guard let open = object["open"] as? Bool else { return nil }
            self = .state(open: open)
        case "pick":
            guard let summary = object["summary"] as? [String: Any],
                  let line = summary["line"] as? String,
                  !line.isEmpty
            else { return nil }
            self = .pick(line: line)
        default:
            return nil
        }
    }
}
