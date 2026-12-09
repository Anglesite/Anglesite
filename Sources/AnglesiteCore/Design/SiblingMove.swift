import Foundation

/// The non-drag alternative to reordering by drag (#2293, WCAG 2.2 SC 2.5.7): Move Up / Move Down
/// for a page-canvas block or a Component Editor outline node. Both surfaces move an item one
/// place among its siblings in the same parent, and both protocols (`moveBlock`'s `toIndex`,
/// `move-node`'s `newIndex`) take the destination **after** the item is removed from its old
/// place — see `ComponentOutline.adjustedMoveIndex(targetIndex:draggedIndex:)`. This type holds
/// that index rule, so `swift test` covers it on every platform. The VoiceOver announcement copy
/// lives in the app (`AnglesiteCore` is copy-free; see `OwnerPhrasing`).
public enum SiblingMove {
    public enum Direction: Sendable, Equatable {
        case up
        case down
    }

    /// The post-removal destination index for moving the item at `index` one place in
    /// `direction` among `siblingCount` siblings (the item included), or `nil` when it is already
    /// first (`.up`) or last (`.down`), or `index` is out of range.
    ///
    /// Up from `i` lands at `i - 1`. Down from `i` lands at `i + 1`: after removal, the old next
    /// sibling sits at `i`, so the item goes right after it.
    public static func destinationIndex(from index: Int, siblingCount: Int, direction: Direction) -> Int? {
        guard index >= 0, index < siblingCount else { return nil }
        switch direction {
        case .up:
            return index > 0 ? index - 1 : nil
        case .down:
            return index < siblingCount - 1 ? index + 1 : nil
        }
    }
}
