import Testing
import AnglesiteCore

/// Move Up / Move Down index rules (#2293). In `AnglesiteCorePortableTests`, not
/// `AnglesiteCoreTests`, so they run on the Linux leg too: both types are pure.
struct SiblingMoveTests {
    @Test("up lands one place earlier; down lands one place later, in post-removal terms")
    func destinationIndex() {
        #expect(SiblingMove.destinationIndex(from: 2, siblingCount: 4, direction: .up) == 1)
        #expect(SiblingMove.destinationIndex(from: 1, siblingCount: 4, direction: .down) == 2)
    }

    @Test("the first item can't move up and the last can't move down")
    func edges() {
        #expect(SiblingMove.destinationIndex(from: 0, siblingCount: 3, direction: .up) == nil)
        #expect(SiblingMove.destinationIndex(from: 2, siblingCount: 3, direction: .down) == nil)
        #expect(SiblingMove.destinationIndex(from: 0, siblingCount: 1, direction: .down) == nil)
    }

    @Test("an out-of-range index moves nowhere")
    func outOfRange() {
        #expect(SiblingMove.destinationIndex(from: 3, siblingCount: 3, direction: .up) == nil)
        #expect(SiblingMove.destinationIndex(from: -1, siblingCount: 3, direction: .down) == nil)
    }

    private func node(_ id: String, _ children: [ComponentModel.Node] = []) -> ComponentModel.Node {
        ComponentModel.Node(
            id: id, kind: children.isEmpty ? .text : .element, tag: children.isEmpty ? nil : "div",
            attrs: [], span: .init(start: nil, end: nil), loc: nil, text: nil, children: children)
    }

    /// n0 (root) → [a, b → [b1, b2], c]
    private var tree: ComponentModel.Node {
        node("n0", [node("a"), node("b", [node("b1"), node("b2")]), node("c")])
    }

    @Test("an outline node moves among its own siblings under its own parent")
    func outlineTarget() throws {
        let down = try #require(ComponentOutline.siblingMoveTarget(of: "a", direction: .down, in: tree))
        #expect(down.parentID == "n0")
        #expect(down.newIndex == 1)
        #expect(down.siblingCount == 3)

        let nestedUp = try #require(ComponentOutline.siblingMoveTarget(of: "b2", direction: .up, in: tree))
        #expect(nestedUp.parentID == "b")
        #expect(nestedUp.newIndex == 0)
        #expect(nestedUp.siblingCount == 2)
    }

    @Test("an outline node at an edge, the root, or an unknown id has no move target")
    func outlineNoTarget() {
        #expect(ComponentOutline.siblingMoveTarget(of: "a", direction: .up, in: tree) == nil)
        #expect(ComponentOutline.siblingMoveTarget(of: "c", direction: .down, in: tree) == nil)
        #expect(ComponentOutline.siblingMoveTarget(of: "n0", direction: .up, in: tree) == nil)
        #expect(ComponentOutline.siblingMoveTarget(of: "missing", direction: .down, in: tree) == nil)
    }

    @Test("childID finds a child by position, for reselecting a moved node")
    func childID() {
        #expect(ComponentOutline.childID(at: 1, underParent: "b", in: tree) == "b2")
        #expect(ComponentOutline.childID(at: 2, underParent: "b", in: tree) == nil)
        #expect(ComponentOutline.childID(at: 0, underParent: "missing", in: tree) == nil)
    }
}

extension SiblingMoveTests {
    @Test("childCount counts a parent's children, and is nil for a node not in the tree (#2316)")
    func childCount() {
        #expect(ComponentOutline.childCount(of: "n0", in: tree) == 3)
        #expect(ComponentOutline.childCount(of: "b", in: tree) == 2)
        #expect(ComponentOutline.childCount(of: "a", in: tree) == 0)
        #expect(ComponentOutline.childCount(of: "zz", in: tree) == nil)
    }
}
