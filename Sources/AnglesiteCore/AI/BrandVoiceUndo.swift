import Foundation

/// Undo for an accepted assistant brand-voice save (#2358). The answers are app state, not site
/// files: the conventions engine's in-memory value and `Config/conventions.json`. So the file
/// snapshot (`AssistantEditSnapshot`) can't cover them.
///
/// Field by field (#2398): the save changes at most four fields (audience, tone words, brand
/// terms, phrases to avoid). The undo records only those fields and puts back only the ones the
/// save changed, so a rebuild or a Style Guide change to another field is kept. A field changed
/// again since the save keeps that newer value too: Undo and Redo set a field only while it still
/// holds the value they expect (#2403 review).
///
/// When the site had no stored conventions, Undo writes a `conventions.json` whose brand-voice
/// fields are unset (it does not delete the file). That is intended: the engine seeds from it
/// and a rebuild merges it exactly as it would treat an absent file.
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

        /// Writes `fields` of this value into `conventions`, but only a field that still holds
        /// `expected`'s value. A field the owner (or a rebuild) changed since then keeps the newer
        /// value (#2403 review). Other fields stay as they are.
        func write(
            _ fields: Set<OverridableField>, into conventions: inout ProjectConventions, expecting expected: Fields
        ) {
            var writing = conventions.writing
            if fields.contains(.audience), writing.audience == expected.audience { writing.audience = audience }
            if fields.contains(.toneDescriptors), writing.toneDescriptors == expected.toneDescriptors {
                writing.toneDescriptors = toneDescriptors
            }
            if fields.contains(.brandTerms), writing.brandTerms == expected.brandTerms { writing.brandTerms = brandTerms }
            if fields.contains(.avoidPhrases), writing.avoidPhrases == expected.avoidPhrases {
                writing.avoidPhrases = avoidPhrases
            }
            conventions.writing = writing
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
    /// in the engine, then writes the result to the store. A field is set only while it still
    /// holds `expected` (the other side); one changed since then is left alone. Returns `false`
    /// when the write did not land, so the Undo step re-arms instead of reporting success.
    public static func restore(
        _ side: Fields, expecting expected: Fields, fields: Set<OverridableField>,
        engine: ProjectConventionsEngine, store: ProjectConventionsStore, siteID: String
    ) async -> Bool {
        let stored = await store.load()
        let updated = await engine.update(siteID: siteID, fallback: stored) { conventions in
            side.write(fields, into: &conventions, expecting: expected)
        }
        return await store.write(updated)
    }

    /// The fields `BrandVoiceWriter.save` sets for `answers`: the non-empty ones. A change can
    /// only be in these, so a rebuild during the save can't widen the Undo step (#2403 review).
    public static func savedFields(_ answers: BrandVoiceAnswers) -> Set<OverridableField> {
        var fields: Set<OverridableField> = []
        if !answers.audience.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { fields.insert(.audience) }
        if !answers.toneWords.isEmpty { fields.insert(.toneDescriptors) }
        if !answers.brandTerms.isEmpty { fields.insert(.brandTerms) }
        if !answers.avoidPhrases.isEmpty { fields.insert(.avoidPhrases) }
        return fields
    }

    /// Wraps a brand-voice `apply` so that, when it changes any brand-voice field, `register`
    /// gets the ``Change`` (for one Undo step). Like `AssistantEditSnapshot.wrap`, it records a
    /// change even when `apply` reports failure, and nothing when no field changed. `limitTo`
    /// (``savedFields(_:)`` of the answers) keeps a concurrent rebuild's changes out of the step.
    public static func wrap(
        _ apply: @escaping @Sendable (String) async -> Bool,
        engine: ProjectConventionsEngine, store: ProjectConventionsStore, siteID: String,
        limitTo: Set<OverridableField>? = nil,
        register: @escaping @Sendable (_ change: Change) async -> Void
    ) -> @Sendable (String) async -> Bool {
        { text in
            let before = await capture(engine: engine, store: store, siteID: siteID)
            let landed = await apply(text)
            let after = await capture(engine: engine, store: store, siteID: siteID)
            var fields = after.changed(from: before)
            if let limitTo { fields.formIntersection(limitTo) }
            if !fields.isEmpty { await register(Change(before: before, after: after, fields: fields)) }
            return landed
        }
    }
}
