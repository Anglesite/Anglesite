import AppIntents
import Foundation
import AnglesiteCore

/// Test-only escape hatch for the typed create path, mirroring `ContentOperationsOverride` —
/// which can't carry `fieldValues` (its protocol witness is title-only), so the link-post intent
/// gets its own seam typed as the workflow's `TypedSlugCreator`.
public enum TypedContentOverride {
    @TaskLocal public static var scoped: ContentCreationWorkflow.TypedSlugCreator?
}

/// Test-only escape hatch for the metadata fetch, so intent tests never touch the network.
public enum LinkMetadataOverride {
    @TaskLocal public static var scoped: (@Sendable (URL) async throws -> LinkMetadata)?
}

/// Creates a link post — an entry in the site's `bookmarks` collection — from a URL (#531).
/// Runnable from the Shortcuts app (deliberately no curated Siri phrase: `AnglesiteShortcuts`'
/// 10-phrase budget is already spent — same deferral as the Bucket 3 intents; users can attach
/// their own phrase to a custom shortcut); also the interim share-sheet story until the real
/// share extension lands (spec §5).
public struct AddLinkPostIntent: AppIntent {
    public static let title: LocalizedStringResource = "Add Link Post"
    public static let description = IntentDescription(
        "Create a link post (bookmark) for a web page on a site with Anglesite.")
    /// Runs only for someone who can unlock the device, because the change can reach visitors
    /// (#2755). The system's default also runs an intent on a locked device.
    public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Site", description: "The site to add the link post to.") public var site: SiteEntity
    @Parameter(title: "URL", description: "The web page the link post points at.")
    public var url: URL
    /// Named `title2` because `title` collides with the `AppIntent.title` static — same
    /// workaround as `AddPostIntent`; presents as "Title".
    @Parameter(title: "Title", description: "Optional. Anglesite uses the web page's own title when you leave this out.")
    public var title2: String?
    @Parameter(title: "Commentary", description: "Optional. What you want to say about the web page.")
    public var commentary: String?
    @Parameter(title: "Publish", description: "Publish the post now. When this is off, Anglesite saves a draft.", default: false)
    public var publish: Bool

    @Dependency private var content: ContentCreationWorkflow

    public init() {}

    public static var parameterSummary: some ParameterSummary {
        Summary("Add link post for \(\.$url) to \(\.$site)")
    }

    public func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<PostEntity?> {
        let urlString = url.absoluteString
        guard ContentFieldValidation.isAbsoluteURL(urlString) else {
            return .result(value: nil, dialog: IntentDialog(stringLiteral: LinkPostDialogs.invalidURL))
        }

        var resolvedTitle = (title2 ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if resolvedTitle.isEmpty {
            // Best-effort: a page with no reachable metadata still captures (spec §6).
            let fetch = LinkMetadataOverride.scoped
                ?? { try await LinkMetadataFetcher().fetch(url: $0) }
            resolvedTitle = (try? await fetch(url))?.title ?? ""
        }

        // A draft needs no question. A published post goes live when the site publishes, and an open
        // site does that by itself (#2755). So does a "draft" where the site's own bookmarks have no
        // drafts. Ask after the fetch, so that the question can show the title that came from
        // someone else's page.
        let underTest = TypedContentOverride.scoped != nil
        var visible = publish
        if !visible, !underTest {
            visible = await !content.newEntryIsDraft(siteID: site.id, collection: "bookmarks")
        }
        if visible {
            guard try await ownerConfirms(
                LinkPostDialogs.publishConfirmation(url: url, title: resolvedTitle, siteName: site.displayName),
                underTest: underTest
            ) else {
                return .result(value: nil, dialog: IntentDialog(stringLiteral: LinkPostDialogs.canceled(siteName: site.displayName)))
            }
        }

        // `body` is always supplied — commentary text, or "" meaning "no body" — so a published
        // link post never contains the scaffold's placeholder text (Task 3's supplied-but-empty
        // rule; same contract as `AnglesiteCore.LinkPostCreation.fieldValues`).
        let fieldValues = [
            "bookmarkOf": urlString,
            "draft": publish ? "false" : "true",
            "body": (commentary ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
        ]

        // Native in-process write — fast, no server spawn — so no LongRunningIntent gating is
        // needed here, unlike AddPage/AddPost (whose comment predates the native path).
        let result: ContentCreateResult
        if let scoped = TypedContentOverride.scoped {
            result = await scoped(site.id, "bookmark", resolvedTitle, nil, fieldValues, nil)
        } else {
            result = await content.createTyped(
                siteID: site.id, typeID: "bookmark", title: resolvedTitle,
                slug: nil, fieldValues: fieldValues)
        }
        ContentCreateFailurePhrase.logIfFailed(result, surface: "Shortcuts")
        return .result(
            value: Self.createdLinkPost(result, siteID: site.id, title: resolvedTitle, published: visible),
            dialog: IntentDialog(stringLiteral: LinkPostDialogs.created(
                result, siteName: site.displayName, published: visible))
        )
    }

    /// Reconstruct the created entry as a ``PostEntity`` in the bookmarks collection.
    /// `published` must say whether visitors can see the entry, not only which `draft` value was
    /// written — `PostEntity`'s memberwise
    /// init defaults `isDraft` to `true`, which would misreport a published entry as "(draft)"
    /// in Siri/Spotlight/Shortcuts results.
    static func createdLinkPost(
        _ result: ContentCreateResult, siteID: String, title: String, published: Bool
    ) -> PostEntity? {
        guard case let .created(_, identifier) = result else { return nil }
        return PostEntity(
            id: "\(siteID):post:\(identifier)",
            displayName: title.isEmpty ? identifier : title,
            slug: identifier, collection: "bookmarks", siteID: siteID, isDraft: !published)
    }
}

/// Spoken/dialog strings for the link-post intent — pure static formatters, unit-testable
/// without the AppIntents runtime, matching `ContentDialogs`' pattern.
public enum LinkPostDialogs {
    public static let invalidURL =
        "That doesn’t look like a web address. Try a full link like https://example.com/post."

    /// The question ``AddLinkPostIntent`` asks before it publishes. It names the site that the link
    /// points at and the title, because Shortcuts can fill in both from somewhere else.
    public static func publishConfirmation(url: URL, title: String, siteName: String) -> String {
        let link = PublicChangeDialogs.clipHost(url.host() ?? url.absoluteString)
        let named = title.isEmpty ? "" : ", with the title “\(PublicChangeDialogs.clip(title))”"
        return PublicChangeDialogs.ask("Publish a link to \(link) on \(siteName)\(named)?")
    }

    /// Spoken when the owner says no to ``publishConfirmation(url:title:siteName:)``.
    public static func canceled(siteName: String) -> String {
        "Canceled adding the link post to \(siteName)."
    }

    public static func created(_ result: ContentCreateResult, siteName: String, published: Bool) -> String {
        switch result {
        case .created:
            return published
                ? "Published a link post to \(siteName) — it goes live the next time the site publishes."
                : "Saved a link post draft on \(siteName)."
        case .siteNotFound:
            return "\(siteName) isn’t available right now."
        case .failed(_, let kind):
            // The reason can hold a path or a thrown error: `perform()` logs it, the dialog never
            // speaks it (#2292).
            return "Couldn’t add that link post to \(siteName). \(ContentCreateFailurePhrase.cause(kind))"
        }
    }
}
