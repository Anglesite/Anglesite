import Foundation
import WebKit
import AnglesiteCore
import AnglesiteBridgeCore

/// `WKScriptMessageHandler` for the 3D DOM exploder's `domExploder` namespace (#1999, design doc
/// §8). The message schema lives in the portable `DomExploderMessage`; this class only unwraps
/// `WKScriptMessage.body` and routes the result:
///
/// - a `state` message goes to `onStateChange`, so the View-menu item can read **Explode DOM** or
///   **Collapse DOM** truthfully (the exploder can close itself with Escape);
/// - a `pick` message's finished line goes to the Debug Pane log;
/// - a message this can't read is logged as dropped, so broken wiring shows in the Debug Pane.
///
/// Registered on the preview web view only, and for its whole life — not tied to edit mode. The
/// Component Editor canvas and the iOS editor don't register it (out of scope for v1).
@MainActor
public final class DomExploderScriptHandler: NSObject, WKScriptMessageHandler {
    /// The Debug Pane source name for every line this handler logs.
    public static let logSource = "dom-exploder"

    private let logCenter: LogCenter
    private let onStateChange: @MainActor @Sendable (Bool) -> Void

    /// - Parameters:
    ///   - logCenter: Where pick lines and dropped-message diagnostics go — injectable for tests.
    ///   - onStateChange: Called with `true` when the exploder opens and `false` when it closes.
    public init(logCenter: LogCenter = .shared, onStateChange: @escaping @MainActor @Sendable (Bool) -> Void = { _ in }) {
        self.logCenter = logCenter
        self.onStateChange = onStateChange
        super.init()
    }

    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == DomExploderMessage.scriptMessageNamespace else { return }
        let body = message.body
        Task { await handle(body: body) }
    }

    /// Routes one decoded message body. Split out of the `WKScriptMessageHandler` callback because
    /// a `WKScriptMessage` can't be built in a test. The state change happens before the first
    /// suspension, so state messages apply in the order the page sent them.
    public func handle(body: Any?) async {
        switch DomExploderMessage(body: body) {
        case .state(let open):
            onStateChange(open)
        case .pick(let line):
            await logCenter.append(source: Self.logSource, stream: .stdout, text: line)
        case nil:
            await logCenter.append(source: Self.logSource, stream: .stderr, text: "dropped a message the app could not read")
        }
    }
}
