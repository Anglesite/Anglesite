import Foundation

/// Undo for an accepted assistant brand-voice save (#2358). The answers are app state, not site
/// files: the conventions engine's in-memory value and `Config/conventions.json`. So the file
/// snapshot (`AssistantEditSnapshot`) can't cover them.
///
/// Field by field (#2398): the save changes at most four fields (audience, tone words, brand
/// terms, phrases to avoid). The undo records only those fields and puts back only the ones the
/// save changed, so a rebuild or a Style Guide change made after the save is kept.
public enum BrandVoiceUndo {
    /// The four brand-voice fields, each with its value and where it came from.
    public struct Fields: Sendable, Equatable {
        public var audience: Learned<String>
        public var toneDescriptors: Learned<[String]>
        public var brandTerms: Learned<[String]>
        public var avoidPhrases: Learned<[String]>

        public init(_ conventions: ProjectConventions) {
            audience = conventions.writing.audience
            toneDescriptors = conventions.writing.toneDescriptors
            brandTerms = conventions.writing.brandTerms
            avoidPhrases = conventions.writing.avoidPhrases
        }

        /// The fields whose value or source differs from `other`'s.
        public func changed(from other: Fields) -> Set<OverridableField> {
            var fields: Set<OverridableField> = []
            if audience != other.audience { fields.insert(.audience) }
            if toneDescriptors != other.toneDescriptors { fields.insert(.toneDescriptors) }
            if brandTerms != other.brandTerms { fields.insert(.brandTerms) }
            if avoidPhrases != other.avoidPhrases { fields.insert(.avoidPhrases) }
            return fields
        }

        /// Writes `fields` of this value into `conventions`; other fields stay as they are.
        func write(_ fields: Set<OverridableField>, into conventions: inout ProjectConventions) {
            if fields.contains(.audience) { conventions.writing.audience = audience }
            if fields.contains(.toneDescriptors) { conventions.writing.toneDescriptors = toneDescriptors }
            if fields.contains(.brandTerms) { conventions.writing.brandTerms = brandTerms }
            if fields.contains(.avoidPhrases) { conventions.writing.avoidPhrases = avoidPhrases }
        }
    }

    /// One accepted save: the fields before and after it, and which of them it changed.
    public struct Change: Sendable, Equatable {
        public let before: Fields
        public let after: Fields
        public let fields: Set<OverridableField>
    }

    /// Reads the brand-voice fields now: the engine's value, else the stored file's, else the
    /// unset defaults — the same order `BrandVoiceWriter.save` starts from.
    public static func capture(
        engine: ProjectConventionsEngine, store: ProjectConventionsStore, siteID: String
    ) async -> Fields {
        if let current = await engine.conventions(siteID: siteID) { return Fields(current) }
        return Fields(await store.load() ?? .empty)
    }

    /// Puts `change.fields` back to `side` (`change.before` for Undo, `change.after` for Redo)
    /// in the engine, then writes the result to the store. Returns `false` when the write did
    /// not land, so the Undo step re-arms instead of reporting success.
    public static func restore(
        _ side: Fields, fields: Set<OverridableField>,
        engine: ProjectConventionsEngine, store: ProjectConventionsStore, siteID: String
    ) async -> Bool {
        let stored = await store.load()
        let updated = await engine.update(siteID: siteID, fallback: stored) { conventions in
            side.write(fields, into: &conventions)
        }
        return await store.write(updated)
    }

    /// Wraps a brand-voice `apply` so that, when it changes any brand-voice field, `register`
    /// gets the ``Change`` (for one Undo step). Like `AssistantEditSnapshot.wrap`, it records a
    /// change even when `apply` reports failure, and nothing when no field changed.
    public static func wrap(
        _ apply: @escaping @Sendable (String) async -> Bool,
        engine: ProjectConventionsEngine, store: ProjectConventionsStore, siteID: String,
        register: @escaping @Sendable (_ change: Change) async -> Void
    ) -> @Sendable (String) async -> Bool {
        { text in
            let before = await capture(engine: engine, store: store, siteID: siteID)
            let landed = await apply(text)
            let after = await capture(engine: engine, store: store, siteID: siteID)
            let fields = after.changed(from: before)
            if !fields.isEmpty { await register(Change(before: before, after: after, fields: fields)) }
            return landed
        }
    }
}
