/// A failure as the owner sees it: `summary` in the window, and `detail`, the technical text, under "Show
/// Details" or in the log.
public struct OwnerFailure: Equatable, Sendable {
    public let summary: String
    public let detail: String?

    public init(summary: String, detail: String?) {
        self.summary = summary
        self.detail = detail
    }
}
