import Foundation

/// Pure chat rendering of repurposed variants, non-gated for CI tests.
public enum RepurposeReply {
    /// Prepended to the reply when the site has no configured domain — links would be wrong.
    public static let missingDomainWarning = "Note: this site has no domain configured, so links below use example.com — set your domain before posting."
    /// Prepended when the site works out its posts' addresses in code, so the texts have no link.
    public static let unknownAddressWarning = "Note: Anglesite can't tell this post's address on your site, so the texts below have no link — add it before posting."

    /// What the owner must know about the link in the texts, or `nil` when it is right.
    public static func linkWarning(for post: PostSource, domain: String) -> String? {
        if post.address == nil { return unknownAddressWarning }
        return domain.isEmpty ? missingDomainWarning : nil
    }

    /// Renders the variants as one copy-pasteable chat reply. Per-platform failures are shown
    /// inline rather than dropped, and the framing reiterates that Anglesite never posts on the
    /// owner's behalf — publishing stays a human act (the POSSE model, #465).
    public static func text(postTitle: String, variants: [PlatformPostVariant]) -> String {
        var lines = ["Platform posts for \"\(postTitle)\" — copy-paste what you like (Anglesite never posts for you):", ""]
        for v in variants {
            if let text = v.text {
                lines.append("\(v.platform):")
                lines.append(text)
            } else {
                lines.append("\(v.platform): \(v.failure ?? "unavailable")")
            }
            lines.append("")
        }
        lines.append("After you publish, tell me the published URLs and I'll record them on the post with saveSyndication.")
        return lines.joined(separator: "\n")
    }
}

// Gated to the Xcode-27 toolchain (FoundationModels absent at runtime on CI, #128) and to
// canImport for genuine off-Darwin portability (cross-platform port design §5).
#if compiler(>=6.4) && canImport(FoundationModels)
import FoundationModels

/// Chat front-door for repurposing one post into per-platform variants (#465).
public struct RepurposePostTool: Tool, Sendable {
    /// Stable wire name, kept as a static so registration/telemetry sites can reference it
    /// without constructing the tool.
    public static let toolName = "repurposePost"
    /// `Tool` conformance: the name the model calls this tool by.
    public let name = RepurposePostTool.toolName
    /// `Tool` conformance: model-facing usage guidance. The "do not search first" instruction
    /// exists because models otherwise chain a content search before calling, and a stale/empty
    /// search result talks them out of a call that would have succeeded.
    public let description = "Turn one published blog post into ready-to-paste social posts for each platform (Instagram, Facebook, Google Business, Nextdoor, X, Bluesky), respecting each platform's length rules. If the user gives you a slug, call this directly with it — do not search for the post first; this tool reads the post from disk and will find it even if a prior search came back empty."

    /// Model-generated arguments; the `@Guide` text is what steers the model, this is just its shape.
    @Generable
    public struct Arguments {
        /// The post's content-collection slug (filename without extension).
        @Guide(description: "The post's slug, e.g. 'coast-trip' for src/content/posts/coast-trip.mdoc.")
        public var slug: String
    }

    private let repurposer: any PostRepurposing
    private let conventionsStore: ProjectConventionsStore?
    private let siteID: String
    private let siteDirectory: URL

    /// Creates the tool. `repurposer` is a protocol seam so tests exercise the tool without
    /// on-device inference; `conventionsStore` is optional because a site may not have learned
    /// conventions yet — the brand-voice preamble degrades to defaults rather than blocking.
    public init(repurposer: any PostRepurposing, conventionsStore: ProjectConventionsStore?,
                siteID: String, siteDirectory: URL) {
        self.repurposer = repurposer
        self.conventionsStore = conventionsStore
        self.siteID = siteID
        self.siteDirectory = siteDirectory
    }

    /// Loads the post from disk, resolves the site's domain from `.site-config`, and renders
    /// every platform variant as one copy-pasteable reply. With no domain configured, links fall
    /// back to example.com behind an explicit warning — never silently wrong URLs. Failures are
    /// conversational strings, not thrown errors: a throw would surface to the model, not the
    /// owner.
    public func call(arguments: Arguments) async throws -> String {
        guard let post = PostSource.load(slug: arguments.slug, sourceDirectory: siteDirectory) else {
            return "I couldn't find a post with the slug \"\(arguments.slug)\"."
        }
        let configURL = siteDirectory.appendingPathComponent(".site-config")
        let config = (try? String(contentsOf: configURL, encoding: .utf8)) ?? ""
        let domain = WebsiteAnalyticsAsset.bestHost(from: config, fallback: "")
        let postURL = post.url(domain: domain.isEmpty ? "example.com" : domain)
        let conventions = await conventionsStore?.load()
        let preamble = BrandVoiceGuidance.preamble(
            conventions: conventions, businessType: SiteBusinessType.read(sourceDirectory: siteDirectory),
            sourceDirectory: siteDirectory)
        let variants = await repurposer.variants(
            post: post, postURL: postURL, specs: RepurposePlatformSpecs.all,
            preamble: preamble, siteID: siteID, siteDirectory: siteDirectory)
        let reply = RepurposeReply.text(postTitle: post.title, variants: variants)
        return [RepurposeReply.linkWarning(for: post, domain: domain), reply].compactMap { $0 }.joined(separator: "\n\n")
    }
}

/// Deterministic POSSE write-back (#465): records published-copy URLs into the post's
/// `syndication:` frontmatter. No FM involved.
public struct SaveSyndicationTool: Tool, Sendable {
    /// Stable wire name, kept as a static so registration/telemetry sites can reference it
    /// without constructing the tool.
    public static let toolName = "saveSyndication"
    /// `Tool` conformance: the name the model calls this tool by.
    public let name = SaveSyndicationTool.toolName
    /// `Tool` conformance: model-facing usage guidance. "Call after the owner has posted" is
    /// load-bearing — publishing itself stays a human act (the POSSE model, #465); this tool
    /// only records the trail.
    public let description = "Record the published social-post URLs on a blog post's syndication list (POSSE trail). Call after the owner has posted and shared the URLs."

    /// Model-generated arguments; the `@Guide` text is what steers the model, this is just
    /// its shape.
    @Generable
    public struct Arguments {
        /// The post's content-collection slug (filename without extension).
        @Guide(description: "The post's slug.")
        public var slug: String
        /// The published URLs, comma-separated; split leniently on the model's behalf via
        /// `BrandVoiceInterview.list`.
        @Guide(description: "The published URLs, comma-separated.")
        public var urls: String
    }

    private let siteDirectory: URL
    /// With a reviewer (production, #2330), the links wait as a suggestion card the owner can
    /// edit, and are recorded only on Use Suggestion. `nil` records them at once.
    private let reviewer: AssistantProposalReviewer?
    /// Creates the tool for one site's `Source/` tree.
    public init(siteDirectory: URL, reviewer: AssistantProposalReviewer? = nil) {
        self.siteDirectory = siteDirectory
        self.reviewer = reviewer
    }

    /// Splits the owner's (or model's) link list on commas and new lines, keeping only web
    /// links (http or https with a host), so a mistyped line never reaches the post.
    static func links(_ raw: String) -> [String] {
        raw.split(whereSeparator: { $0 == "," || $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { entry in
                guard let url = URL(string: entry), let scheme = url.scheme?.lowercased(),
                      scheme == "http" || scheme == "https", url.host?.isEmpty == false else { return false }
                return true
            }
    }

    /// Appends the URLs to the post's `syndication:` frontmatter on disk (via
    /// `SyndicationFrontmatter.adding`). Replies — including failures — are conversational
    /// strings rather than thrown errors, because they reach the owner through the model.
    public func call(arguments: Arguments) async throws -> String {
        guard let post = PostSource.load(slug: arguments.slug, sourceDirectory: siteDirectory) else {
            return "I couldn't find a post with the slug \"\(arguments.slug)\"."
        }
        let urls = Self.links(arguments.urls)
        guard !urls.isEmpty else { return "I need at least one published URL." }
        let fileURL = siteDirectory.appendingPathComponent(post.filePath)
        if let reviewer {
            let box = AssistantResultBox<String>()
            let proposal = AssistantProposal(
                kind: .syndication(postTitle: post.title), text: urls.joined(separator: "\n"),
                filePaths: [post.filePath])
            let outcome = await reviewer(proposal) { chosen in
                let urls = Self.links(chosen)
                guard !urls.isEmpty,
                      let contents = try? String(contentsOf: fileURL, encoding: .utf8),
                      (try? SyndicationFrontmatter.adding(urls: urls, to: contents)
                        .write(to: fileURL, atomically: true, encoding: .utf8)) != nil
                else {
                    await box.set("Couldn't update the post.")
                    return false
                }
                await box.set("Recorded \(urls.count) syndication URL\(urls.count == 1 ? "" : "s") on \"\(post.title)\".")
                return true
            }
            guard outcome != .dismissed, let reply = await box.value else {
                return AssistantProposalReply.syndicationDismissed
            }
            return reply
        }
        do {
            let contents = try String(contentsOf: fileURL, encoding: .utf8)
            try SyndicationFrontmatter.adding(urls: urls, to: contents)
                .write(to: fileURL, atomically: true, encoding: .utf8)
            return "Recorded \(urls.count) syndication URL\(urls.count == 1 ? "" : "s") on \"\(post.title)\"."
        } catch {
            return "Couldn't update the post: \(error.localizedDescription)"
        }
    }
}
#endif
