// NaturalLanguage is Darwin-only, as in the two providers that use this.
#if canImport(NaturalLanguage)
import Synchronization

/// Lets one caller at a time use a NaturalLanguage model.
///
/// Apple does not mark these classes `Sendable`, and does not say that several threads can use one
/// at the same time. An ``EmbeddingProvider`` can get such calls: `embed(_:)` runs off its caller's
/// actor, so ``SemanticRanker`` can start one call before another ends. This is a class because a
/// `Mutex` can't be copied, and the providers are structs.
final class LockedModel<Model>: Sendable {
    private let storage: Mutex<Model>

    /// Takes over `model`. The caller can't use it afterwards.
    init(_ model: sending Model) {
        storage = Mutex(model)
    }

    /// Uses the model under the lock. Return only what was read from it, never the model.
    func withLock<Result, Failure: Error>(
        _ body: (inout sending Model) throws(Failure) -> sending Result
    ) throws(Failure) -> sending Result {
        try storage.withLock(body)
    }
}
#endif
