import Foundation

/// Why an edit reply didn't apply, in terms the app can phrase for the owner (#2292). The
/// router's `message` can be a raw Swift error (`"\(error)"`) or the sidecar's English prose, so
/// owner surfaces switch on this kind and put `message` only under Show Details or in the Debug
/// pane. The one exception is `.setAside`: the router writes that message for the owner (#2251).
public enum EditFailureKind: Sendable, Equatable {
    /// The edit's task was cancelled, usually because the owner moved on. Nothing to tell them.
    case canceled
    /// The same files also changed in another app; the router kept a copy and put the page back.
    /// `EditReply.message` is already owner text.
    case setAside
    /// The file changed since the editor last read it (`stale`). The caller reloads.
    case stale
    /// The edit changed the preview but couldn't be saved to the site (`not-saved`).
    case notSaved
    /// The site's preview server is older than this app and doesn't know the edit
    /// (`unsupported-op`).
    case previewOutOfDate
    /// The site's preview isn't running yet (`preview-not-running`), so nothing was sent.
    case previewNotRunning
    /// The router lost its connection to the preview server (`unreachable`), so it can't tell
    /// whether the edit landed.
    case previewUnreachable
    /// The name the owner chose is already used (`already-exists`).
    case nameTaken
    /// The part can't move into its own component because it uses values from the rest of the
    /// file (`dynamic-expression`).
    case usesOuterValues
    /// The insert would put a component inside itself, directly or through other components, so
    /// the page would never finish rendering (`nests-itself`, #2625).
    case nestsItself
    /// The preview server refused the value (`invalid-input`).
    case invalidValue
    /// The selector matched more than one element (`.ambiguous`).
    case ambiguous
    /// Any other refusal from the preview server. Nothing was written.
    case refused
}

extension EditReply {
    /// Reason codes the router itself sets (the sidecar's own codes, such as `stale`, pass
    /// through unchanged).
    public enum RouterReason {
        public static let canceled = "canceled"
        public static let notSaved = "not-saved"
        public static let unreachable = "unreachable"
        public static let previewNotRunning = "preview-not-running"
        public static let unsupportedOp = "unsupported-op"
        public static let setAside = "set-aside"
    }

    /// Why this reply didn't apply, or `nil` for `.applied` and `.preview`.
    public var failureKind: EditFailureKind? {
        switch status {
        case .applied, .preview: return nil
        case .ambiguous: return .ambiguous
        case .failed: break
        }
        switch reason {
        case RouterReason.canceled: return .canceled
        case RouterReason.setAside: return .setAside
        case "stale": return .stale
        case RouterReason.notSaved: return .notSaved
        case RouterReason.unsupportedOp: return .previewOutOfDate
        case RouterReason.unreachable: return .previewUnreachable
        case RouterReason.previewNotRunning: return .previewNotRunning
        case "already-exists": return .nameTaken
        case "dynamic-expression": return .usesOuterValues
        case "nests-itself": return .nestsItself
        case "invalid-input": return .invalidValue
        default: return .refused
        }
    }

    /// The reply's technical text for Show Details or the Debug pane: the reason code and the
    /// message. `nil` when there is neither.
    public var technicalDetail: String? {
        let parts = [reason.map { "reason: \($0)" }, message].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    /// A copy of this reply with `message` replaced, for a host that rewrites a failure into
    /// owner text before the page shows it. Every other field is kept.
    public func replacingMessage(_ newMessage: String?) -> EditReply {
        EditReply(
            id: id, status: status, message: newMessage, file: file, commit: commit, result: result,
            before: before, after: after, op: op, model: model, reason: reason, newFile: newFile,
            inverseNodeId: inverseNodeId, postWriteVersion: postWriteVersion,
            inverseOp: inverseOp, inverseComponent: inverseComponent)
    }
}
