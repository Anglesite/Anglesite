import Foundation

/// Undo for an accepted assistant brand-voice save (#2358). The answers are app state, not site
/// files: the conventions engine's in-memory value and `Config/conventions.json`. So the file
/// snapshot (`AssistantEditSnapshot`) can't cover them; this snapshots both before and after the
/// save, and restores either side on ⌘Z / ⇧⌘Z.
public enum BrandVoiceUndo {
    /// The brand-voice state of one site: the engine's value and the stored file's, `nil` when
    /// absent.
    public struct Snapshot: Sendable, Equatable {
        public let engine: ProjectConventions?
        public let stored: ProjectConventions?

        public init(engine: ProjectConventions?, stored: ProjectConventions?) {
            self.engine = engine
            self.stored = stored
        }
    }

    /// Reads the state now.
    public static func capture(
        engine: ProjectConventionsEngine, store: ProjectConventionsStore, siteID: String
    ) async -> Snapshot {
        Snapshot(engine: await engine.conventions(siteID: siteID), stored: await store.load())
    }

    /// Puts both sides back to `snapshot`.
    public static func restore(
        _ snapshot: Snapshot, engine: ProjectConventionsEngine, store: ProjectConventionsStore, siteID: String
    ) async {
        await engine.restore(siteID: siteID, to: snapshot.engine)
        await store.restore(snapshot.stored)
    }

    /// Wraps a brand-voice `apply` so that, when it changes the state, `register` gets the state
    /// before and after (for one Undo step). Like `AssistantEditSnapshot.wrap`, it records a
    /// change even when `apply` reports failure, and nothing when the state did not change.
    public static func wrap(
        _ apply: @escaping @Sendable (String) async -> Bool,
        engine: ProjectConventionsEngine, store: ProjectConventionsStore, siteID: String,
        register: @escaping @Sendable (_ before: Snapshot, _ after: Snapshot) async -> Void
    ) -> @Sendable (String) async -> Bool {
        { text in
            let before = await capture(engine: engine, store: store, siteID: siteID)
            let landed = await apply(text)
            let after = await capture(engine: engine, store: store, siteID: siteID)
            if after != before { await register(before, after) }
            return landed
        }
    }
}
