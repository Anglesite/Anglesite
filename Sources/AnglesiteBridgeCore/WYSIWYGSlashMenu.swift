import Foundation

/// The webview-agnostic half of the `/` menu on the block editor canvas (#2831): decoding of what the
/// page says to show, and the JS call for a click in the list. Each platform shell owns the native
/// list. The page keeps the keyboard, so the list never decides anything on its own.
public enum WYSIWYGSlashMenu {
    /// What the list shows.
    public struct State: Equatable, Sendable {
        /// Ids of the items that match what was typed, best first. Never empty.
        public var itemIDs: [String]
        public var selectedID: String
        /// Where the `/` is.
        public var rect: WYSIWYGLinkEdit.ViewportRect

        public init(itemIDs: [String], selectedID: String, rect: WYSIWYGLinkEdit.ViewportRect) {
            self.itemIDs = itemIDs
            self.selectedID = selectedID
            self.rect = rect
        }
    }

    /// One `slash-menu` message. Messages can be handled out of order, so a host ignores one whose
    /// `revision` is lower than one it has seen.
    public struct Update: Equatable, Sendable {
        public var revision: Double
        /// `nil` closes the list.
        public var state: State?

        public init(revision: Double, state: State?) {
            self.revision = revision
            self.state = state
        }

        /// Decodes the message's body, or returns `nil` for a shape this doesn't know.
        init?(body: [String: Any]) {
            guard let revision = WYSIWYGLinkEdit.Context.number(body["revision"]) else { return nil }
            guard let object = body["state"] as? [String: Any] else {
                self.init(revision: revision, state: nil)
                return
            }
            guard let itemIDs = object["items"] as? [String], let selectedID = object["selected"] as? String,
                  itemIDs.contains(selectedID), let rect = WYSIWYGLinkEdit.ViewportRect(jsObject: object["rect"])
            else { return nil }
            self.init(revision: revision, state: State(itemIDs: itemIDs, selectedID: selectedID, rect: rect))
        }
    }

    /// The page-world call for a click on an item. Pass the item's id as the `id` argument.
    public static let chooseScript = "window.__anglesiteWysiwygSlashMenu?.choose(id)"
}
