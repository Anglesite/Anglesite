import Foundation

/// Applies ops to an in-memory `BlockModel` only — no real source write, no git commit. Mirrors
/// `JS/wysiwyg-engine/src/testing/fixture-host.ts`'s reducer so both sides of the protocol are
/// exercised against equivalent stand-ins until the real sidecar-backed transport lands (#1222).
public actor StubWYSIWYGHostTransport: WYSIWYGHostTransport {
    private var model: BlockModel
    private var listeners: [UUID: @Sendable (BlockModel) -> Void] = [:]

    public init(model: BlockModel) {
        self.model = model
    }

    public func sendOp(_ envelope: OpEnvelope) async -> OpResult {
        guard envelope.targetVersion == model.version else {
            return .rejected(reason: .versionMismatch, message: "stale model version", freshModel: model)
        }
        guard let next = Self.applying(envelope.op, to: model) else {
            return .rejected(reason: .invalidTarget, message: "target block not found", freshModel: nil)
        }
        model = next
        return .applied(model: next)
    }

    /// Host-initiated model push (spec §3.2/§3.3) — e.g. `simulateExternalEdit` in the JS fixture
    /// host's test-only surface. This stub keeps the listener registry for protocol parity but has
    /// no external-edit trigger yet; nothing currently calls into it. `async` because registering
    /// the listener is actor-isolated state; the returned unsubscribe closure still hops onto a
    /// detached `Task` to reach that state later, mirroring `LogCenter.subscribe()`'s `[weak self]`
    /// + `Task { await self.removeSubscriber(id) }` pattern elsewhere in this target.
    public func onModelUpdate(_ listener: @escaping @Sendable (BlockModel) -> Void) async -> @Sendable () -> Void {
        let token = UUID()
        listeners[token] = listener
        return { [weak self] in
            guard let self else { return }
            Task { await self.removeListener(token) }
        }
    }

    private func removeListener(_ token: UUID) {
        listeners.removeValue(forKey: token)
    }

    /// Pure reducer, ported from `fixture-host.ts`'s `applyOp`/`spliceIntoSlot`. Returns `nil` on
    /// an invalid target (parent/index/block not found) rather than throwing.
    static func applying(_ op: Op, to model: BlockModel) -> BlockModel? {
        var blocks = model.blocks
        var rootIds = model.rootIds

        func spliceOut(parentId: ParentRef, slot: String, blockId: BlockId) -> Bool {
            if parentId == rootParentID {
                guard let idx = rootIds.firstIndex(of: blockId) else { return false }
                rootIds.remove(at: idx)
                return true
            }
            guard var parent = blocks[parentId] else { return false }
            var ids = parent.slots[slot] ?? []
            guard let idx = ids.firstIndex(of: blockId) else { return false }
            ids.remove(at: idx)
            parent.slots[slot] = ids
            blocks[parentId] = parent
            return true
        }

        func spliceIn(parentId: ParentRef, slot: String, index: Int, blockId: BlockId) -> Bool {
            if parentId == rootParentID {
                guard index >= 0, index <= rootIds.count else { return false }
                rootIds.insert(blockId, at: index)
                return true
            }
            guard var parent = blocks[parentId] else { return false }
            var ids = parent.slots[slot] ?? []
            guard index >= 0, index <= ids.count else { return false }
            ids.insert(blockId, at: index)
            parent.slots[slot] = ids
            blocks[parentId] = parent
            return true
        }

        /// Copies `id`'s block and all its descendants under fresh ids and returns the copy's id.
        /// An id with no block (a dangling child id) is kept as is.
        func cloneSubtree(_ id: BlockId) -> BlockId {
            guard var node = blocks[id] else { return id }
            let copyId = UUID().uuidString
            node.id = copyId
            node.slots = node.slots.mapValues { ids in ids.map { cloneSubtree($0) } }
            blocks[copyId] = node
            return copyId
        }

        /// Adds a new block, and the new blocks inside it. The existing ones are still there.
        func addNew(_ new: NewBlock) {
            guard !new.existing else { return }
            blocks[new.node.id] = new.placedNode
            for child in new.children { addNew(child) }
        }

        switch op {
        case .insertBlock(let parentId, let slot, let index, let newId, let content):
            var slots = content.slots
            if content.duplicateOf != nil {
                // A duplicate (#2351) gets its own copy of every child, with fresh ids. Reusing
                // `content.slots` as is would make the original and the copy share children, so
                // an edit to one would show in both.
                slots = slots.mapValues { ids in ids.map { cloneSubtree($0) } }
            }
            blocks[newId] = BlockNode(id: newId, kind: content.kind, componentName: content.componentName, props: content.props, slots: slots, sourceSpan: content.sourceSpan, richText: content.richText, manifestName: content.manifestName)
            guard spliceIn(parentId: parentId, slot: slot, index: index, blockId: newId) else { return nil }

        case .deleteBlock(let parentId, let slot, _, let blockId, _):
            guard spliceOut(parentId: parentId, slot: slot, blockId: blockId) else { return nil }
            blocks.removeValue(forKey: blockId)

        case .moveBlock(let blockId, let fromParentId, let fromSlot, _, let toParentId, let toSlot, let toIndex):
            guard spliceOut(parentId: fromParentId, slot: fromSlot, blockId: blockId) else { return nil }
            guard spliceIn(parentId: toParentId, slot: toSlot, index: toIndex, blockId: blockId) else { return nil }

        case .replaceBlocks(let parentId, let slot, let removed, let inserted):
            let siblings = parentId == rootParentID ? rootIds : blocks[parentId]?.slots[slot] ?? []
            guard let first = removed.first, let index = siblings.firstIndex(of: first.id),
                  siblings[index...].prefix(removed.count).elementsEqual(removed.map(\.id)) else { return nil }
            let before = blocks
            for block in removed {
                guard spliceOut(parentId: parentId, slot: slot, blockId: block.id) else { return nil }
                blocks.removeValue(forKey: block.id)
            }
            for (offset, new) in inserted.enumerated() {
                if new.existing {
                    blocks[new.node.id] = before[new.node.id] ?? new.node
                } else {
                    addNew(new)
                }
                guard spliceIn(parentId: parentId, slot: slot, index: index + offset, blockId: new.node.id) else { return nil }
            }

        case .setProp(let blockId, let propName, let value, _):
            guard var node = blocks[blockId] else { return nil }
            node.props[propName] = value == .null ? nil : value // as on a real page, where it removes the attribute
            blocks[blockId] = node

        case .editText(let blockId, let runs, _):
            guard var node = blocks[blockId] else { return nil }
            node.richText = runs
            blocks[blockId] = node

        case .setDesignToken:
            break // Accepted but not modeled in the stub — matches fixture-host.ts's no-op case.
        }

        // A UUID-derived version is sufficient for a stub whose only job is "always differ after
        // a mutation" — fixture-host.ts's own hash is documented as never a real algorithm either.
        return BlockModel(path: model.path, version: "stub-\(UUID().uuidString)", rootIds: rootIds, blocks: blocks)
    }
}
