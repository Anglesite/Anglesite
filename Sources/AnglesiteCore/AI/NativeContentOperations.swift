// Sources/AnglesiteCore/AI/NativeContentOperations.swift
import Foundation
#if canImport(Darwin)
import SwiftGit2
#endif

/// Native, in-process `create_page` / `create_post`. Byte-faithful to the Node sidecar's
/// `create-content.mjs` (see `ContentScaffold`), but writes the file with `FileManager` and
/// commits best-effort via an injected git closure — no MCP round-trip. Replaces the
/// MCP-routed `ContentOperations` at the App Intents dependency registration.
public struct NativeContentOperations: ContentOperationsService {

    /// Stage-and-commit closure: commits `relPath` in `projectRoot` with `message`, returning
    /// the new HEAD SHA or `nil` on failure. Injectable so tests observe (or fail) commits
    /// without a real repo; the default is `processGitCommit`.
    public typealias GitCommit = @Sendable (_ projectRoot: URL, _ relPath: String, _ message: String) async -> String?
    /// The delete counterpart of `GitCommit` (`git rm` + commit), returning the new HEAD SHA or
    /// `nil`. Defaults to `processGitDelete`, whose HEAD-copy precondition is what makes git the
    /// safe undo mechanism for deletes.
    public typealias GitDelete = @Sendable (_ projectRoot: URL, _ relPath: String, _ message: String) async -> String?
    /// Whether `projectRoot`'s commit history already contains a commit whose message is exactly
    /// `message` — used by `publish` to tell a first-time publish from a republish (#798), without
    /// a persisted "everPublished" flag. Injectable for the same reason `GitCommit`/`GitDelete` are:
    /// tests supply a fake in-memory history instead of a real git repo.
    public typealias GitHasCommit = @Sendable (_ projectRoot: URL, _ message: String) async -> Bool

    private let siteDirectory: @Sendable (_ siteID: String) async -> URL?
    private let gitCommit: GitCommit
    private let gitDelete: GitDelete
    private let gitHasCommit: GitHasCommit
    private let now: @Sendable () -> Date
    private let copyGenerator: any PageCopyGenerating
    private let fileManager: FileManager

    /// Creates the service with every side effect injected. The defaults are production wiring
    /// (real git closures, wall-clock `now`, `NoopPageCopyGenerator`, `FileManager.default`);
    /// tests substitute individual seams — `fileManager` is the intended seam for exercising
    /// write-failure paths, `now` pins slug/`publishDate` stamping.
    public init(
        siteDirectory: @escaping @Sendable (_ siteID: String) async -> URL?,
        gitCommit: @escaping GitCommit = NativeContentOperations.processGitCommit,
        gitDelete: @escaping GitDelete = NativeContentOperations.processGitDelete,
        gitHasCommit: @escaping GitHasCommit = NativeContentOperations.hasCommit,
        now: @escaping @Sendable () -> Date = { Date() },
        copyGenerator: any PageCopyGenerating = NoopPageCopyGenerator(),
        fileManager: FileManager = .default
    ) {
        self.siteDirectory = siteDirectory
        self.gitCommit = gitCommit
        self.gitDelete = gitDelete
        self.gitHasCommit = gitHasCommit
        self.now = now
        self.copyGenerator = copyGenerator
        self.fileManager = fileManager
    }

    /// `ContentOperationsService` witness: forwards to the template-taking overload with
    /// `.standard` — the protocol (mirroring the MCP `create_page` tool) has no template
    /// parameter, so template choice is a native-path-only superset.
    public func createPage(siteID: String, name: String, route: String?, onProgress: ProgressHandler? = nil) async -> ContentCreateResult {
        await createPage(siteID: siteID, name: name, route: route, template: .standard, onProgress: onProgress)
    }

    /// Scaffolds a new page. The route is `route` when given, else the slugified `name`; the
    /// site root and existing paths are refused rather than overwritten. Rendering goes through
    /// `ContentScaffold.renderPage`, optionally seeded with a meta description from the injected
    /// copy generator, and the write is committed best-effort (a brand-new file has no prior
    /// history to protect, so a failed commit isn't surfaced).
    public func createPage(
        siteID: String,
        name: String,
        route: String?,
        template: ContentScaffold.PageTemplate,
        onProgress: ProgressHandler? = nil
    ) async -> ContentCreateResult {
        onProgress?(.createResolvingRuntime)
        guard let root = await siteDirectory(siteID) else { return .siteNotFound }

        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return .failed(reason: "create_page requires a non-empty name") }

        let base = route.flatMap { $0.isEmpty ? nil : $0 } ?? ContentScaffold.slugify(title)
        let normalized = ContentScaffold.normalizeRoute(base)
        guard normalized != "/" else {
            return .failed(reason: "create_page can't scaffold the site root; give the page a name or route")
        }

        let relPath = ContentScaffold.pageRelativePath(normalizedRoute: normalized)
        let abs = root.appendingPathComponent(relPath)
        if fileManager.fileExists(atPath: abs.path) {
            return .failed(reason: "A page already exists at \(relPath)", kind: .alreadyExists)
        }

        onProgress?(.createCallingPlugin)
        let suggestion = await copyGenerator.suggestDescription(title: title, siteID: siteID, siteDirectory: root)
        let contents = ContentScaffold.renderPage(
            title: title,
            layoutImport: ContentScaffold.layoutImport(normalizedRoute: normalized),
            template: template,
            description: suggestion?.description)
        do { try write(contents, to: abs) }
        catch { return .failed(reason: "\(error)") }

        onProgress?(.createFinalizing)
        _ = await gitCommit(root, relPath, "anglesite: add page \(normalized)")
        return .created(filePath: relPath, identifier: normalized)
    }

    /// Scaffolds a new post. A `nil`/empty `collection` resolves to the site's own blog collection
    /// via ``PostCollectionResolver`` (`blog` on the shipped template, `posts` where that's what
    /// `content.config.ts` declares — #1716) and is refused outright when the config declares no
    /// blog-like collection, rather than writing to a directory no loader reads — or when that
    /// collection's schema can't be read (imported or spread-only), since the frontmatter would
    /// then be a guess its `.strict()` schema rejects. Any collection is
    /// validated against `[A-Za-z0-9_-]+` — it becomes a filesystem path segment, so anything
    /// looser would let a caller write outside the collection directory. The frontmatter is shaped
    /// to the collection's declared schema fields (``ContentScaffold/renderPost(title:now:description:declaredFields:)``). The slug
    /// derives from `slug ?? title`; existing paths are refused rather than overwritten, and the
    /// commit is best-effort like `createPage`'s.
    public func createPost(siteID: String, title: String, collection: String?, slug: String?, onProgress: ProgressHandler? = nil) async -> ContentCreateResult {
        onProgress?(.createResolvingRuntime)
        guard let root = await siteDirectory(siteID) else { return .siteNotFound }

        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { return .failed(reason: "create_post requires a non-empty title") }

        let trimmedColl = (collection ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let coll: String
        let declaredFields: [String]?
        if trimmedColl.isEmpty {
            switch PostCollectionResolver.resolve(siteDirectory: root) {
            case .collection(let name, let fields):
                coll = name
                declaredFields = fields
            case .unreadableSchema(let name):
                return .failed(reason: "This site's \(name) collection uses a schema Anglesite can't read, "
                    + "so it can't tell which fields a new post there needs")
            case .noBlogCollection:
                let names = FrontmatterSchemaReader.declaredCollectionNames(siteDirectory: root)
                return .failed(reason: "This site's content config declares no blog collection "
                    + "(\(PostCollectionResolver.candidates.joined(separator: ", "))) to file the post in. "
                    + "Its collections are: \(names.joined(separator: ", "))")
            }
        } else {
            // An explicit collection is the caller's decision: shape to its schema when readable,
            // else the legacy shape — the pre-#1716 contract for the AppleScript/intent paths.
            coll = trimmedColl
            declaredFields = FrontmatterSchemaReader.read(siteDirectory: root)[coll]
        }
        // A collection the site brought itself has its own folder and required fields, which
        // `createTyped` knows (#2675).
        let registry = ContentTypeRegistry.site(siteDirectory: root)
        if let own = registry.descriptor(forCollection: coll), own.declaration != nil {
            return await createTyped(
                siteID: siteID, typeID: own.id, title: cleanTitle, slug: slug, registry: registry, onProgress: onProgress)
        }
        guard coll.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else {
            return .failed(reason: "Invalid collection name: \(coll)")
        }

        let slugSource = slug.flatMap { $0.isEmpty ? nil : $0 } ?? cleanTitle
        let finalSlug = ContentScaffold.slugify(slugSource)
        guard !finalSlug.isEmpty else { return .failed(reason: "create_post could not derive a slug from the title") }

        let relPath = ContentScaffold.postRelativePath(collection: coll, slug: finalSlug)
        let abs = root.appendingPathComponent(relPath)
        if fileManager.fileExists(atPath: abs.path) {
            return .failed(reason: "A \(coll) entry already exists at \(relPath)", kind: .alreadyExists)
        }

        onProgress?(.createCallingPlugin)
        let suggestion = await copyGenerator.suggestDescription(title: cleanTitle, siteID: siteID, siteDirectory: root)
        let contents = ContentScaffold.renderPost(
            title: cleanTitle, now: now(), description: suggestion?.description ?? "",
            declaredFields: declaredFields)
        do { try write(contents, to: abs) }
        catch { return .failed(reason: "\(error)") }

        onProgress?(.createFinalizing)
        _ = await gitCommit(root, relPath, "anglesite: add \(coll) \(finalSlug)")
        return .created(filePath: relPath, identifier: finalSlug)
    }

    /// Whether a new entry in `collection` starts as a draft. Follows the same choices as
    /// ``createPost(siteID:title:collection:slug:onProgress:)``, and is `false` when the site has a
    /// content config but the collection's fields can't be read: the entry's `draft: true` may then
    /// mean nothing to the site. `true` where `createPost` refuses, because then nothing is written.
    public func newEntryIsDraft(siteID: String, collection: String?) async -> Bool {
        guard let root = await siteDirectory(siteID) else { return true }
        let trimmed = (collection ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let target: String
        if trimmed.isEmpty {
            guard case .collection(let name, _) = PostCollectionResolver.resolve(siteDirectory: root) else {
                return true
            }
            target = name
        } else {
            target = trimmed
        }
        if let own = ContentTypeRegistry.site(siteDirectory: root).descriptor(forCollection: target),
           own.declaration != nil {
            return own.hasDraftSwitch
        }
        // Follows an imported schema, which `createPost` doesn't: the template's `notes` and
        // `articles` have one. An entry written without the schema has `draft: true` in any case.
        if let fields = FrontmatterSchemaReader.declaredFields(forCollection: target, siteDirectory: root) {
            return fields.contains("draft")
        }
        return FrontmatterSchemaReader.declaredCollectionNames(siteDirectory: root).isEmpty
    }

    /// `ContentOperationsService` witness: derive the slug from `title` alone. Mirrors the plugin's
    /// `create_content` MCP tool, which takes only `{ type, title }`.
    public func createTyped(siteID: String, typeID: String, title: String, onProgress: ProgressHandler? = nil) async -> ContentCreateResult {
        await createTyped(siteID: siteID, typeID: typeID, title: title, slug: nil, onProgress: onProgress)
    }

    /// Create a typed content entry (V-1.2). Looks the type up in `registry`, derives a slug from
    /// `slug ?? title ?? <target URL>`, renders frontmatter via `ContentScaffold.renderEntry`, writes
    /// it, and commits — the same write/commit path as `createPost`. Collection-stored types only;
    /// singleton-stored types (e.g. the `profile` identity) go through `createTypedSingleton`. The
    /// explicit-`slug` overload is the native path's superset over the MCP witness (SiteWindow's
    /// per-type editor passes a caller-chosen slug).
    ///
    /// `fieldValues` carries values collected before the write (the New Collection sheet's URL
    /// rows). Every required `.url` field must have one that passes
    /// `ContentFieldValidation.isAbsoluteURL`, and any supplied optional `.url` must too — this is
    /// the boundary that makes a schema-invalid entry unwritable by *any* caller, not just the
    /// sheet (#916). Note the `ContentOperationsService` protocol witness above is title-only, so a
    /// non-native runtime cannot carry field values; unreachable today, and widening the protocol
    /// for that would ripple into `RemoteSandboxSiteRuntime` (#66) / `LocalContainerSiteRuntime`
    /// (#69) for no present benefit.
    public func createTyped(
        siteID: String,
        typeID: String,
        title: String,
        slug: String?,
        fieldValues: [String: String] = [:],
        registry: ContentTypeRegistry? = nil,
        onProgress: ProgressHandler? = nil
    ) async -> ContentCreateResult {
        onProgress?(.createResolvingRuntime)
        guard let root = await siteDirectory(siteID) else { return .siteNotFound }
        let registry = registry ?? .site(siteDirectory: root)
        guard let descriptor = registry.descriptor(id: typeID) else {
            return .failed(reason: "Unknown content type: \(typeID)")
        }
        guard let collection = descriptor.collection else {
            return .failed(reason: "\(typeID) is not a collection type; use createTypedSingleton")
        }

        // Trimmed copy of `fieldValues`, built alongside the validation loop below: `.url` values
        // are trimmed here for both the guard and everything downstream, so the value that gets
        // validated is exactly the value that gets rendered and slugged — not the raw, untrimmed
        // input. Without this, a value like `"https://example.com/post\n"` passes validation (via
        // its trimmed copy) but the untrimmed original — which `ContentScaffold.escapeYAML` doesn't
        // clean up — is what reaches the file, splitting the YAML frontmatter (#916 follow-up).
        var trimmedFieldValues = fieldValues
        for field in descriptor.fields where field.kind == .url {
            let supplied = fieldValues[field.name]?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let supplied {
                trimmedFieldValues[field.name] = supplied
            }
            if field.required {
                guard let supplied, ContentFieldValidation.isAbsoluteURL(supplied) else {
                    return .failed(reason:
                        "\(descriptor.displayName) needs an absolute URL for \(field.name), "
                        + "e.g. https://example.com/post")
                }
            } else if let supplied, !supplied.isEmpty, !ContentFieldValidation.isAbsoluteURL(supplied) {
                return .failed(reason:
                    "\(field.name) must be an absolute URL, e.g. https://example.com/post")
            }
        }

        // Single-sourced so the slug date and `publishDate` can never disagree across a UTC
        // midnight boundary between the two `now()` calls this used to be.
        let createdAt = now()
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSlug = (slug ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // Slug precedence: explicit → title → target URL → type id. The URL step is what gives
        // `reply`/`like` a meaningful permalink now that they no longer ask for a throwaway title
        // (#916); it uses the first required `.url` field in declaration order, which is the only
        // one each of bookmark/reply/like declares.
        let urlSlug = descriptor.requiredURLFields.first
            .flatMap { trimmedFieldValues[$0.name] }
            .map { ContentScaffold.slugFromURL($0, now: createdAt) } ?? ""
        let slugSource = [cleanSlug, cleanTitle, urlSlug].first { !$0.isEmpty } ?? descriptor.id
        let finalSlug = ContentScaffold.slugify(slugSource)
        guard !finalSlug.isEmpty else { return .failed(reason: "createTyped could not derive a slug") }

        let relPath: String
        if let declaration = descriptor.declaration {
            // Never write an entry that the site's own schema refuses: it would stop the next build.
            guard let path = declaration.newEntryPath(slug: finalSlug) else {
                return .failed(reason: "The site's \(collection) collection doesn't take a file named \(finalSlug)")
            }
            guard declaration.canCreateEntry else {
                let blocking = declaration.fieldsBlockingNewEntry
                return .failed(reason: blocking.isEmpty
                    ? "Anglesite can't read all the fields that a new \(collection) entry needs"
                    : "A new \(collection) entry needs \(blocking.joined(separator: ", ")), "
                        + "which Anglesite can't fill in")
            }
            if let problem = declaration.lengthProblem(
                title: cleanTitle, slug: finalSlug, fieldValues: trimmedFieldValues) {
                return .failed(reason: problem)
            }
            relPath = path
        } else {
            relPath = ContentScaffold.postRelativePath(collection: collection, slug: finalSlug)
        }
        let abs = root.appendingPathComponent(relPath)
        if fileManager.fileExists(atPath: abs.path) {
            return .failed(reason: "A \(collection) entry already exists at \(relPath)", kind: .alreadyExists)
        }

        // No `.createCallingPlugin` here: this is a native Swift write with no plugin involved.
        // `.createFinalizing` (below) covers the write + commit milestone honestly.
        let contents = descriptor.declaration?.newEntryText(
            title: cleanTitle, slug: finalSlug, now: createdAt, fieldValues: trimmedFieldValues)
            ?? ContentScaffold.renderEntry(
                descriptor: descriptor, title: cleanTitle.isEmpty ? nil : cleanTitle, now: createdAt,
                fieldValues: trimmedFieldValues)
        do { try write(contents, to: abs) }
        catch { return .failed(reason: "\(error)") }

        onProgress?(.createFinalizing)
        _ = await gitCommit(root, relPath, "anglesite: add \(collection) \(finalSlug)")
        return .created(
            filePath: relPath,
            identifier: descriptor.declaration?.identifier(path: relPath, contents: contents) ?? finalSlug)
    }

    /// `ContentOperationsService` witness: forward to the `name:`-labeled implementation below,
    /// matching the protocol's `title:`-labeled shape (mirrors `createTyped`'s title-only witness
    /// above).
    public func createTypedSingleton(siteID: String, typeID: String, title: String, onProgress: ProgressHandler? = nil) async -> ContentCreateResult {
        await createTypedSingleton(siteID: siteID, typeID: typeID, name: title, onProgress: onProgress)
    }

    /// Create a per-site singleton (V-1.3 follow-up, #388) — e.g. the representative h-card.
    /// Looks the type up, resolves its `singletonSlot`, renders the JSON data module via
    /// `ContentScaffold.renderSingleton`, and writes it — refusing if the slot file already exists,
    /// which enforces one identity per site across both `businessProfile` and `personalProfile`
    /// (they share the `"profile"` slot). Same write/commit path as `createTyped`.
    public func createTypedSingleton(
        siteID: String,
        typeID: String,
        name: String,
        registry: ContentTypeRegistry = ContentTypeRegistry(),
        onProgress: ProgressHandler? = nil
    ) async -> ContentCreateResult {
        onProgress?(.createResolvingRuntime)
        guard let root = await siteDirectory(siteID) else { return .siteNotFound }
        guard let descriptor = registry.descriptor(id: typeID) else {
            return .failed(reason: "Unknown content type: \(typeID)")
        }
        guard let slot = descriptor.singletonSlot else {
            return .failed(reason: "\(typeID) is not a singleton type")
        }

        let relPath = ContentScaffold.singletonRelativePath(slot: slot)
        let abs = root.appendingPathComponent(relPath)
        // The exists-check → write below is a TOCTOU window (as it is in the sibling create*
        // methods). Acceptable here: the app is single-user and the create path is serialized, so
        // two concurrent calls for the same site don't occur in practice. If that assumption ever
        // changes, make this atomic with an O_CREAT|O_EXCL create rather than this check.
        if fileManager.fileExists(atPath: abs.path) {
            return .failed(reason: "A site identity already exists at \(relPath)", kind: .alreadyExists)
        }

        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let contents = ContentScaffold.renderSingleton(
            descriptor: descriptor, name: cleanName.isEmpty ? nil : cleanName)
        do { try write(contents, to: abs) }
        catch { return .failed(reason: "\(error)") }

        onProgress?(.createFinalizing)
        _ = await gitCommit(root, relPath, "anglesite: add \(descriptor.id)")
        return .created(filePath: relPath, identifier: slot)
    }

    /// Delete a page/post/component file: `git rm` + commit via the injected `gitDelete` closure
    /// (default `processGitDelete`). Git is the underlying mechanism, but not a user-facing
    /// concept: the in-app "Undo" affordance (`restoreContent`, driven by the caller holding the
    /// pre-delete contents) is what recovers a deleted file, not an instruction to use git.
    public func deleteContent(siteID: String, relativePath: String) async -> ContentDeleteResult {
        guard let root = await siteDirectory(siteID) else { return .siteNotFound }
        let abs = root.appendingPathComponent(relativePath)
        guard fileManager.fileExists(atPath: abs.path) else {
            return .failed(reason: "No file exists at \(relativePath)", kind: .notFound)
        }
        guard await gitDelete(root, relativePath, "anglesite: delete \(relativePath)") != nil else {
            return .failed(reason: "Couldn't delete \(relativePath). Try again in a moment.")
        }
        return .deleted(filePath: relativePath)
    }

    /// Re-writes `contents` back to `relativePath` and commits — the "Undo" half of `deleteContent`
    /// (#586). The caller is responsible for having captured `contents` before the delete; this
    /// method doesn't itself know what was deleted.
    ///
    /// Unlike the best-effort `_ = await gitCommit(...)` elsewhere in this file (a freshly-created
    /// file simply has no prior git history to protect), a failed recommit here is reported as
    /// `.failed` rather than silently swallowed: `processGitDelete`'s `cat-file -e HEAD:relPath`
    /// guard requires a committed HEAD copy, so an uncommitted restore would leave the file
    /// existing on disk (and reported to the user as "undone") while any *later* delete of it keeps
    /// failing opaquely — the file is back but the app's own recovery mechanism can no longer touch
    /// it. Surfacing the failure here at least tells the user restoration is incomplete (PR #608
    /// review).
    public func restoreContent(siteID: String, relativePath: String, contents: String) async -> ContentCreateResult {
        guard let root = await siteDirectory(siteID) else { return .siteNotFound }
        let abs = root.appendingPathComponent(relativePath)
        do { try write(contents, to: abs) }
        catch { return .failed(reason: "\(error)") }
        guard await gitCommit(root, relativePath, "anglesite: restore \(relativePath)") != nil else {
            return .failed(reason: "Restored \(relativePath), but couldn't save it to your site's history. Try again in a moment.", kind: .savedButNotCommitted)
        }
        return .created(filePath: relativePath, identifier: relativePath)
    }

    /// "Publish" (#798): flip `draft: false`, re-stamping the post's date (`pubDate` in the
    /// template's `blog`, `publishDate` in the typed collections) to now only when this entry has
    /// never been published before — a fresh draft's date is already stamped to its creation time
    /// by `ContentScaffold`, and `unpublish` doesn't clear it, so "never published" is detected via
    /// `gitHasCommit` rather than the frontmatter itself:
    /// history has neither this publish message nor an `unpublish` one. The second counts because
    /// an entry can go live without Publish (an import, an edit of the file). A republish (published
    /// → unpublished → published again) keeps its original date, per the design doc's "an explicitly
    /// user-edited date is respected" rule — a previously-published date counts as user-visible, not
    /// provisional. A draft's date is provisional also when the owner typed it: the first Publish
    /// replaces it.
    public func publish(
        siteID: String,
        relativePath: String,
        collection: String,
        registry: ContentTypeRegistry? = nil
    ) async -> ContentCreateResult {
        guard let root = await siteDirectory(siteID) else { return .siteNotFound }
        let registry = registry ?? .site(siteDirectory: root)
        guard let descriptor = registry.draftSwitchDescriptor(forCollection: collection) else {
            return .failed(reason: "\(collection) entries don't support draft/publish")
        }
        let abs = root.appendingPathComponent(relativePath)
        guard let raw = try? String(contentsOf: abs, encoding: .utf8) else {
            return .failed(reason: "Couldn't read \(relativePath)")
        }
        let slug = Self.slug(of: relativePath, in: descriptor)
        let message = "anglesite: publish \(descriptor.id) \(slug)"

        var values = TypedContentEditor.read(raw, descriptor: descriptor)
        values["draft"] = .flag(false)
        // A site's own schema can have a `publishDate` that is text, which a date would break. Its
        // other dates can mean anything: only in a collection that Anglesite knows is `pubDate` or
        // `date` the day of the post.
        let dateKeys = descriptor.declaration == nil ? ContentScaffold.postDateKeys : ["publishDate"]
        let dateKey = dateKeys.first { key in
            descriptor.fields.contains { $0.name == key && ($0.kind == .date || $0.kind == .datetime) }
        }
        if let dateKey {
            var publishedBefore = await gitHasCommit(root, message)
            if !publishedBefore {
                publishedBefore = await gitHasCommit(root, Self.unpublishMessage(descriptor, slug: slug))
            }
            if !publishedBefore { values[dateKey] = .date(now()) }
        }
        let newContents = TypedContentEditor.write(values, into: raw, descriptor: descriptor)
        do { try write(newContents, to: abs) }
        catch { return .failed(reason: "\(error)") }

        guard await gitCommit(root, relativePath, message) != nil else {
            return .failed(reason: "Published \(relativePath), but couldn't save it to your site's history. Try again in a moment.", kind: .savedButNotCommitted)
        }
        return .created(
            filePath: relativePath,
            identifier: descriptor.declaration?.identifier(path: relativePath, contents: newContents) ?? slug)
    }

    /// "Unpublish": the inverse of `publish` — flip `draft: true`, leave `publishDate` untouched
    /// so a later `publish` can still tell (via `gitHasCommit`) that this entry was public once.
    public func unpublish(
        siteID: String,
        relativePath: String,
        collection: String,
        registry: ContentTypeRegistry? = nil
    ) async -> ContentCreateResult {
        guard let root = await siteDirectory(siteID) else { return .siteNotFound }
        let registry = registry ?? .site(siteDirectory: root)
        guard let descriptor = registry.draftSwitchDescriptor(forCollection: collection) else {
            return .failed(reason: "\(collection) entries don't support draft/publish")
        }
        let abs = root.appendingPathComponent(relativePath)
        guard let raw = try? String(contentsOf: abs, encoding: .utf8) else {
            return .failed(reason: "Couldn't read \(relativePath)")
        }
        var values = TypedContentEditor.read(raw, descriptor: descriptor)
        values["draft"] = .flag(true)
        let newContents = TypedContentEditor.write(values, into: raw, descriptor: descriptor)
        do { try write(newContents, to: abs) }
        catch { return .failed(reason: "\(error)") }

        let slug = Self.slug(of: relativePath, in: descriptor)
        guard await gitCommit(root, relativePath, Self.unpublishMessage(descriptor, slug: slug)) != nil else {
            return .failed(reason: "Unpublished \(relativePath), but couldn't save it to your site's history. Try again in a moment.", kind: .savedButNotCommitted)
        }
        return .created(
            filePath: relativePath,
            identifier: descriptor.declaration?.identifier(path: relativePath, contents: newContents) ?? slug)
    }

    /// The commit message of ``unpublish(siteID:relativePath:collection:registry:)``.
    private static func unpublishMessage(_ descriptor: ContentTypeDescriptor, slug: String) -> String {
        "anglesite: unpublish \(descriptor.id) \(slug)"
    }

    /// The entry's name in a publish commit, which also tells whether it was published before. In a
    /// collection the site brought itself, every file can be called `index.md`, so the folder counts.
    private static func slug(of relativePath: String, in descriptor: ContentTypeDescriptor) -> String {
        descriptor.declaration?.entryID(relativePath)
            ?? ((relativePath as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    /// Duplicate an existing page: read its contents, retitle to `"<title> Copy"` (bumping to
    /// `"<title> Copy 2"`, `"<title> Copy 3"`… on route collision — which slugifies to the
    /// `-copy`/`-copy-2` file-name convention), write the new file, commit. Title rewrite reuses
    /// `PageTitleEditor` (same transform `NavigatorRenameService` uses for Rename); if the source
    /// has no editable title location, the contents are duplicated verbatim.
    public func duplicatePage(siteID: String, relativePath: String, title: String) async -> ContentCreateResult {
        guard let root = await siteDirectory(siteID) else { return .siteNotFound }
        let sourceAbs = root.appendingPathComponent(relativePath)
        guard fileManager.fileExists(atPath: sourceAbs.path) else {
            return .failed(reason: "No page exists at \(relativePath)", kind: .notFound)
        }
        let contents: String
        do { contents = try FileDocumentIO.load(sourceAbs, fileManager: fileManager).contents }
        catch { return .failed(reason: "\(error)") }

        // Preserve the source's extension so a duplicated Markdown page stays Markdown instead of
        // Astro trying to compile its YAML frontmatter as component script (#1786). Falls back to
        // the scaffold default ("astro") only if the source file has no extension at all.
        let ext = (relativePath as NSString).pathExtension
        let destExt = ext.isEmpty ? "astro" : ext

        let baseTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let copyTitle = baseTitle.isEmpty ? "Copy" : "\(baseTitle) Copy"
        var attempt = 1
        var route = ContentScaffold.normalizeRoute(ContentScaffold.slugify(copyTitle))
        var relPath = ContentScaffold.pageRelativePath(normalizedRoute: route, extension: destExt)
        while attempt < 1000, fileManager.fileExists(atPath: root.appendingPathComponent(relPath).path) {
            attempt += 1
            route = ContentScaffold.normalizeRoute(ContentScaffold.slugify("\(copyTitle) \(attempt)"))
            relPath = ContentScaffold.pageRelativePath(normalizedRoute: route, extension: destExt)
        }
        guard !fileManager.fileExists(atPath: root.appendingPathComponent(relPath).path) else {
            return .failed(reason: "Couldn't find an available name for the duplicate after 1000 attempts")
        }

        let rewritten: String
        switch PageTitleEditor.rewrite(contents: contents, fileExtension: ext, newTitle: copyTitle) {
        case .success(let s): rewritten = s
        case .failure: rewritten = contents
        }

        do { try write(rewritten, to: root.appendingPathComponent(relPath)) }
        catch { return .failed(reason: "\(error)") }

        _ = await gitCommit(root, relPath, "anglesite: duplicate page \(route)")
        return .created(filePath: relPath, identifier: route)
    }

    /// Scaffolds an A/B-test variant page from an existing control page (#1270 slice 5): reads the
    /// control's contents, writes them to the deterministic route `/x/<experimentID>/<variantID>`
    /// (never the collision-bumping "Copy 2" naming `duplicatePage` uses — an experiment's variant
    /// route is part of its identity, not a display name), injects a `canonicalPath` prop into the
    /// `<BaseLayout` invocation pointing back at the control route, and marks the new route noindex
    /// via `RobotsConfigFile` — the same mechanism the app's page inspector uses (#1093), so the
    /// variant is invisible to search from the moment it's written, with no separate "remember to
    /// noindex it" step. Fails rather than overwriting if the target route is already taken.
    ///
    /// - Returns: on success, `identifier` is the variant's **served** route —
    ///   `/x/<experimentID>/<variantID>/`, with the trailing slash — because it is written straight
    ///   into `anglesite.json`'s `experiments.active[].variant.page`, which
    ///   `scripts/pre-deploy-check.ts` rejects without one. See ``ContentScaffold/servedRoute(_:)``.
    public func duplicatePageAsVariant(
        siteID: String, relativePath: String, experimentID: String, variantID: String
    ) async -> ContentCreateResult {
        guard let root = await siteDirectory(siteID) else { return .siteNotFound }
        let sourceAbs = root.appendingPathComponent(relativePath)
        guard fileManager.fileExists(atPath: sourceAbs.path) else {
            return .failed(reason: "No page exists at \(relativePath)", kind: .notFound)
        }
        let contents: String
        do { contents = try FileDocumentIO.load(sourceAbs, fileManager: fileManager).contents }
        catch { return .failed(reason: "\(error)") }

        // Two shapes of the same route, deliberately: `route` is the file-path form that decides
        // where the `.astro` lands, `servedRoute` the trailing-slash runtime form that goes into
        // `anglesite.json` and the canonical link. Mixing them up is what #1518's review caught —
        // see `ContentScaffold.servedRoute(_:)` for why the gate rejects the slash-less form.
        let route = ContentScaffold.normalizeRoute("/x/\(experimentID)/\(variantID)")
        let servedRoute = ContentScaffold.servedRoute(route)
        let relPath = ContentScaffold.pageRelativePath(normalizedRoute: route)
        guard !fileManager.fileExists(atPath: root.appendingPathComponent(relPath).path) else {
            return .failed(reason: "A variant page already exists at \(relPath)", kind: .alreadyExists)
        }

        // `pre-deploy-check.ts` compares the built variant's `rel="canonical"` pathname against the
        // experiment's `page` with `!==`, and `page` is the served (trailing-slash) control route —
        // so the injected canonical has to carry the slash too or the SEO check fails the deploy.
        let controlRoute = ContentScaffold.servedRoute(ContentScanner.routeFromPagePath(relativePath))
        guard let injected = Self.injectingCanonicalPath(controlRoute, into: contents) else {
            return .failed(reason: "Couldn't find a <BaseLayout> invocation to attach the variant's canonical link to")
        }

        do { try write(injected, to: root.appendingPathComponent(relPath)) }
        catch { return .failed(reason: "\(error)") }

        let robotsChanged: Bool
        do {
            robotsChanged = try RobotsConfigFile.apply(
                source: .page(file: relPath), noindex: true, disallowCrawl: false, path: servedRoute, under: root)
        } catch {
            // Take the variant file back out, so the scaffold is all-or-nothing. Left on disk, it
            // made every retry fail with "A variant page already exists" (#2448 review).
            try? fileManager.removeItem(at: root.appendingPathComponent(relPath))
            return .failed(reason: "\(error)")
        }

        _ = await gitCommit(root, relPath, "anglesite: scaffold experiment variant \(servedRoute)")
        if robotsChanged {
            _ = await gitCommit(root, RobotsConfigFile.relativePath, "anglesite: update robots-config.json")
        }
        return .created(filePath: relPath, identifier: servedRoute)
    }

    /// Inserts `canonicalPath="<controlRoute>"` as the first attribute of the first `<BaseLayout`
    /// opening tag found, or `nil` if the source has no `<BaseLayout` invocation to attach to (an
    /// `.astro` page not using the standard layout — out of scope for a v1 variant scaffold, matching
    /// `PageTitleEditor.RewriteError.noEditableLocation`'s "never invent a location" stance).
    static func injectingCanonicalPath(_ controlRoute: String, into contents: String) -> String? {
        guard let range = contents.range(of: "<BaseLayout") else { return nil }
        let escaped = controlRoute.replacingOccurrences(of: "\"", with: "&quot;")
        return contents.replacingCharacters(
            in: range, with: "<BaseLayout canonicalPath=\"\(escaped)\"")
    }

    /// The exact inverse of `injectingCanonicalPath`: removes the `canonicalPath="<controlRoute>"`
    /// prop `duplicatePageAsVariant` injected, so a promoted variant's content doesn't carry a
    /// self-referential canonical link once it becomes the control page. A no-op (returns `contents`
    /// unchanged) if the exact injected substring isn't found — e.g. the owner hand-edited the
    /// `<BaseLayout` tag after scaffolding — since silently stripping something else the owner wrote
    /// would be worse than leaving a stale canonical prop behind.
    static func removingCanonicalPath(_ controlRoute: String, from contents: String) -> String {
        let escaped = controlRoute.replacingOccurrences(of: "\"", with: "&quot;")
        let target = "<BaseLayout canonicalPath=\"\(escaped)\""
        guard let range = contents.range(of: target) else { return contents }
        return contents.replacingCharacters(in: range, with: "<BaseLayout")
    }

    /// Concludes a running experiment by promoting the variant (#1270 slice 6, design doc §5): the
    /// variant's content — with its scaffold-time `canonicalPath` prop stripped — replaces the
    /// control page, the variant page is removed, and its `robots-config.json` noindex entry is
    /// cleared. The inverse of `duplicatePageAsVariant`, and the only conclude path that changes the
    /// site's content; `discardVariant` below backs the other two (keep/discard).
    ///
    /// Failure ordering matters: if applying the variant's content to the control page fails or its
    /// commit fails, nothing else happens (`.failed`, retryable, no partial state). If that succeeds
    /// but removing the now-superseded variant page fails, the promotion has *already* taken effect —
    /// swallowing that failure would silently strand an orphaned variant page, so it's surfaced
    /// instead (mirrors `restoreContent`'s "a failure after real content already changed must not be
    /// swallowed" precedent).
    public func promoteVariant(
        siteID: String, experiment: DomainConfig.Experiments.Experiment
    ) async -> ContentCreateResult {
        guard let root = await siteDirectory(siteID) else { return .siteNotFound }
        let controlRelativePath = ContentScaffold.pageRelativePath(servedRoute: experiment.page)
        let variantRelativePath = ContentScaffold.pageRelativePath(servedRoute: experiment.variant.page)
        let variantAbs = root.appendingPathComponent(variantRelativePath)
        guard fileManager.fileExists(atPath: variantAbs.path) else {
            return .failed(reason: "No variant page exists at \(variantRelativePath)", kind: .notFound)
        }
        let variantContents: String
        do { variantContents = try FileDocumentIO.load(variantAbs, fileManager: fileManager).contents }
        catch { return .failed(reason: "\(error)") }

        let promoted = Self.removingCanonicalPath(experiment.page, from: variantContents)
        do { try write(promoted, to: root.appendingPathComponent(controlRelativePath)) }
        catch { return .failed(reason: "\(error)") }

        guard await gitCommit(root, controlRelativePath, "anglesite: promote experiment variant into \(controlRelativePath)") != nil else {
            return .failed(reason: "Updated the page, but couldn't save it to your site's history. Try again in a moment.", kind: .savedButNotCommitted)
        }

        if case .failed(let reason, _) = await deleteContent(siteID: siteID, relativePath: variantRelativePath) {
            return .failed(reason: "Promoted the variant, but couldn't remove its now-unused page (\(reason)). You can delete \(variantRelativePath) by hand.")
        }
        await clearVariantRobotsEntry(root: root, experiment: experiment)
        return .created(filePath: controlRelativePath, identifier: controlRelativePath)
    }

    /// Concludes a running experiment without promoting it (#1270 slice 6, design doc §5) — backs
    /// both "keep the original" and "discard early", which the design doc states are the identical
    /// file operation, differing only in owner-facing framing and the recorded
    /// `ExperimentHistoryStore.Outcome.Decision`. Removes the variant page and clears its robots
    /// noindex entry; the control page is untouched.
    public func discardVariant(
        siteID: String, experiment: DomainConfig.Experiments.Experiment
    ) async -> ContentDeleteResult {
        guard let root = await siteDirectory(siteID) else { return .siteNotFound }
        let variantRelativePath = ContentScaffold.pageRelativePath(servedRoute: experiment.variant.page)
        let result = await deleteContent(siteID: siteID, relativePath: variantRelativePath)
        guard case .deleted = result else { return result }
        await clearVariantRobotsEntry(root: root, experiment: experiment)
        return result
    }

    /// Shared by `promoteVariant`/`discardVariant`: clears the variant page's noindex entry from
    /// `robots-config.json` (the reverse of `duplicatePageAsVariant`'s own noindex write) and
    /// commits the change if it actually changed anything — same best-effort
    /// `_ = await gitCommit(...)` shape as `duplicatePageAsVariant`'s robots commit, since by this
    /// point the variant page is already gone and a stale noindex entry pointing at a nonexistent
    /// route is cosmetic, not a correctness problem worth failing the whole conclude over.
    private func clearVariantRobotsEntry(root: URL, experiment: DomainConfig.Experiments.Experiment) async {
        let variantRelativePath = ContentScaffold.pageRelativePath(servedRoute: experiment.variant.page)
        guard let changed = try? RobotsConfigFile.apply(
            source: .page(file: variantRelativePath), noindex: false, disallowCrawl: false,
            path: experiment.variant.page, under: root), changed else { return }
        _ = await gitCommit(root, RobotsConfigFile.relativePath, "anglesite: update robots-config.json")
    }

    /// Duplicate an existing post within the same `collection`. Same retitle/collision/commit
    /// shape as `duplicatePage`, but derives a slug (not a route) and writes via
    /// `ContentScaffold.postRelativePath`.
    public func duplicatePost(siteID: String, relativePath: String, collection: String, title: String) async -> ContentCreateResult {
        guard let root = await siteDirectory(siteID) else { return .siteNotFound }
        let sourceAbs = root.appendingPathComponent(relativePath)
        guard fileManager.fileExists(atPath: sourceAbs.path) else {
            return .failed(reason: "No \(collection) entry exists at \(relativePath)", kind: .notFound)
        }
        let contents: String
        do { contents = try FileDocumentIO.load(sourceAbs, fileManager: fileManager).contents }
        catch { return .failed(reason: "\(error)") }

        // Preserve the source's extension so a duplicated non-Markdown entry (e.g. `.mdx`/`.astro`)
        // doesn't get silently mis-extensioned to `.md` (#1786). Falls back to the scaffold
        // default ("md") only if the source file has no extension at all.
        let ext = (relativePath as NSString).pathExtension
        let destExt = ext.isEmpty ? "md" : ext

        // A copy of an entry in a collection the site brought itself stays beside the original, so
        // that its relative image paths still work (#2675).
        let declaration = ContentTypeRegistry.site(siteDirectory: root).descriptor(forCollection: collection)?.declaration
        let own = declaration?.contains(relativePath) == true ? declaration : nil
        // One with a folder of its own (`one/index.md`) gets a folder beside that one.
        let hasOwnFolder = own?.hasOwnFolder(relativePath) == true
        let folder = (relativePath as NSString).deletingLastPathComponent
        func destination(_ slug: String) -> String {
            guard own != nil else {
                return ContentScaffold.postRelativePath(collection: collection, slug: slug, extension: destExt)
            }
            return hasOwnFolder
                ? "\((folder as NSString).deletingLastPathComponent)/\(slug)/index.\(destExt)"
                : "\(folder)/\(slug).\(destExt)"
        }
        func isTaken(_ relPath: String) -> Bool {
            let path = hasOwnFolder ? (relPath as NSString).deletingLastPathComponent : relPath
            return fileManager.fileExists(atPath: root.appendingPathComponent(path).path)
        }

        let baseTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let copyTitle = baseTitle.isEmpty ? "Copy" : "\(baseTitle) Copy"
        var attempt = 1
        var slug = ContentScaffold.slugify(copyTitle)
        var relPath = destination(slug)
        while attempt < 1000, isTaken(relPath) {
            attempt += 1
            slug = ContentScaffold.slugify("\(copyTitle) \(attempt)")
            relPath = destination(slug)
        }
        if let own, !own.contains(relPath) {
            return .failed(reason: "The site's \(collection) collection doesn't take a file at \(relPath)")
        }
        guard !isTaken(relPath) else {
            return .failed(reason: "Couldn't find an available name for the duplicate after 1000 attempts")
        }

        // In a collection the site brought itself, the original's title stays when the schema has no
        // room for " Copy", and a file without one doesn't get one that the schema may not know.
        let canRetitle = own.map { own in
            let hasTitle = FrontmatterDocument.parse(contents).keys.contains(where: ContentTypeDescriptor.titleLikeFieldNames.contains)
            return hasTitle && copyTitle.utf16.count <= own.maxTitleLength ?? .max
        } ?? true
        var rewritten = contents
        if canRetitle, case .success(let retitled) = PageTitleEditor.rewrite(contents: contents, fileExtension: ext, newTitle: copyTitle) {
            rewritten = retitled
        }
        if own != nil {
            // A `slug` in the file is the entry's id, which the copy can't share.
            var document = FrontmatterDocument.parse(rewritten)
            if case .string(let original)? = document.value(for: "slug"), !original.isEmpty {
                document.set(.string(slug), for: "slug")
                rewritten = document.serialized()
            }
        }

        do {
            if let own, hasOwnFolder {
                // The original's images and other files, but not the entries in folders below it.
                let files = try filesBeside(relativePath, root: root)
                let entryFolders = files.filter { own.contains("\(folder)/\($0)") }
                    .map { ($0 as NSString).deletingLastPathComponent }.filter { !$0.isEmpty }
                for file in files where !own.contains("\(folder)/\(file)")
                    && !entryFolders.contains(where: { file.hasPrefix($0 + "/") }) {
                    let copy = "\((relPath as NSString).deletingLastPathComponent)/\(file)"
                    let copyURL = root.appendingPathComponent(copy)
                    try fileManager.createDirectory(at: copyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fileManager.copyItem(at: root.appendingPathComponent("\(folder)/\(file)"), to: copyURL)
                    _ = await gitCommit(root, copy, "anglesite: add \(collection) \(slug) \(file)")
                }
            }
            try write(rewritten, to: root.appendingPathComponent(relPath))
        } catch { return .failed(reason: "\(error)") }

        _ = await gitCommit(root, relPath, "anglesite: duplicate \(collection) \(slug)")
        return .created(filePath: relPath, identifier: own?.identifier(path: relPath, contents: rewritten) ?? slug)
    }

    /// The files in the folder of the one at `relativePath`, and in folders below it, relative to
    /// that folder. Leaves out hidden files.
    private func filesBeside(_ relativePath: String, root: URL) throws -> [String] {
        let folder = root.appendingPathComponent((relativePath as NSString).deletingLastPathComponent)
        return try fileManager.subpathsOfDirectory(atPath: folder.path).sorted().filter { path in
            var isDirectory: ObjCBool = false
            return !path.split(separator: "/").contains { $0.hasPrefix(".") }
                && fileManager.fileExists(atPath: folder.appendingPathComponent(path).path, isDirectory: &isDirectory)
                && !isDirectory.boolValue
        }
    }

    /// Duplicate an existing `.astro` component: read its contents verbatim (no retitle —
    /// unlike pages/posts, a component has no title to rewrite), derive a "Copy"-suffixed
    /// PascalCase name colliding-safely with `NameCopy`/`NameCopy2`… (mirrors `createComponent`'s
    /// PascalCase convention), write, commit. Preserves the source's subdirectory (e.g.
    /// `src/components/esi/EsiInclude.astro` duplicates to `src/components/esi/EsiIncludeCopy.astro`)
    /// since component grouping directories are meaningful (design spec §4.1's palette groups by
    /// `SiteFileTree`'s components group).
    public func duplicateComponent(siteID: String, relativePath: String) async -> ContentCreateResult {
        guard let root = await siteDirectory(siteID) else { return .siteNotFound }
        let sourceAbs = root.appendingPathComponent(relativePath)
        guard fileManager.fileExists(atPath: sourceAbs.path) else {
            return .failed(reason: "No component exists at \(relativePath)", kind: .notFound)
        }
        let contents: String
        do { contents = try FileDocumentIO.load(sourceAbs, fileManager: fileManager).contents }
        catch { return .failed(reason: "\(error)") }

        let relDir = (relativePath as NSString).deletingLastPathComponent
        let baseName = ((relativePath as NSString).lastPathComponent as NSString).deletingPathExtension
        func candidatePath(_ name: String) -> String {
            relDir.isEmpty ? "\(name).astro" : "\(relDir)/\(name).astro"
        }
        var attempt = 1
        var candidateName = "\(baseName)Copy"
        var relPath = candidatePath(candidateName)
        while attempt < 1000, fileManager.fileExists(atPath: root.appendingPathComponent(relPath).path) {
            attempt += 1
            candidateName = "\(baseName)Copy\(attempt)"
            relPath = candidatePath(candidateName)
        }
        guard !fileManager.fileExists(atPath: root.appendingPathComponent(relPath).path) else {
            return .failed(reason: "Couldn't find an available name for the duplicate after 1000 attempts")
        }

        do { try write(contents, to: root.appendingPathComponent(relPath)) }
        catch { return .failed(reason: "\(error)") }

        _ = await gitCommit(root, relPath, "anglesite: duplicate component \(candidateName)")
        return .created(filePath: relPath, identifier: candidateName)
    }

    /// Scaffold a minimal blank `.astro` component into `src/components/`. Derives a PascalCase
    /// file name from `name` (Astro convention) via the same `ContentScaffold.slugify` used for
    /// pages/posts, then title-cases each hyphenated segment.
    public func createComponent(siteID: String, name: String) async -> ContentCreateResult {
        guard let root = await siteDirectory(siteID) else { return .siteNotFound }
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return .failed(reason: "New Component requires a non-empty name") }

        let slug = ContentScaffold.slugify(cleanName)
        guard !slug.isEmpty else { return .failed(reason: "Couldn't derive a file name from \"\(cleanName)\"") }
        let fileName = slug.split(separator: "-")
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined()

        let relPath = "src/components/\(fileName).astro"
        let abs = root.appendingPathComponent(relPath)
        if fileManager.fileExists(atPath: abs.path) {
            return .failed(reason: "A component already exists at \(relPath)", kind: .alreadyExists)
        }

        let contents = ContentScaffold.renderComponent(name: fileName)
        do { try write(contents, to: abs) }
        catch { return .failed(reason: "\(error)") }

        _ = await gitCommit(root, relPath, "anglesite: add component \(fileName)")
        return .created(filePath: relPath, identifier: fileName)
    }

    private func write(_ contents: String, to abs: URL) throws {
        try fileManager.createDirectory(at: abs.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: abs, atomically: true, encoding: .utf8)
    }

    #if !canImport(Darwin)
    /// Shared subprocess-`git` runner for the non-Darwin commit/delete paths below — replaces
    /// three identical nested `run(_:)` closures that `processGitCommit`, `processGitCommitPaths`,
    /// and `processGitDelete` each redefined.
    @Sendable private static func runGit(
        _ args: [String], git: URL, currentDirectoryURL: URL
    ) async -> ProcessSupervisor.RunResult? {
        // An owner's PC can have no name and address for git, and a commit needs them (#969).
        let identity = args.first == "commit" ? await HostGit.identity(in: currentDirectoryURL) : []
        let result = try? await ProcessSupervisor.shared.run(
            source: "git:content", executable: git, arguments: identity + args, currentDirectoryURL: currentDirectoryURL)
        guard let result, result.exitCode == 0 else { return nil }
        return result
    }
    #endif

    #if canImport(Darwin)
    /// Stage and commit exactly `relPath` on the current branch. Returns the new HEAD SHA, or
    /// nil on any failure (not a repo) — best-effort, mirroring the Node sidecar's `commitFile`.
    /// Via SwiftGit2 (in-process libgit2, #640): `/usr/bin/git` cannot execute at all under App
    /// Sandbox. A missing git identity is not a failure: it resolves through `GitIdentity`, which
    /// falls back to the app's own identity rather than dropping the commit (#969).
    ///
    /// Two behavioral differences from the subprocess-git version this replaced, both judged
    /// acceptable for this app's single-user, one-operation-at-a-time usage:
    ///  - Commits whatever is currently staged, not scoped to just `relPath` the way `git commit
    ///    -- relPath` was — there's no equivalent path-scoped commit in SwiftGit2's public API.
    ///    Since every call site here does add-then-commit for one file with nothing else staged
    ///    in between, this doesn't currently observably differ.
    ///  - Does not run `.git/hooks/pre-commit`/`commit-msg` — libgit2 never invokes shell hooks
    ///    (that's a porcelain-layer concept). Nothing in this app currently relies on commit-time
    ///    hooks firing for content-op commits (unlike `pre-deploy-check.sh`, which is a separate,
    ///    still-enforced deploy-time gate — see CLAUDE.md's "app cannot bypass plugin security
    ///    hooks").
    @Sendable public static func processGitCommit(_ projectRoot: URL, _ relPath: String, _ message: String) async -> String? {
        await SiteHistoryQueue.run(in: projectRoot) { () -> String? in
            SwiftGit2Bootstrap.ensureInitialized
            guard case .success(let repo) = Repository.at(projectRoot) else { return nil }
            // Resolved before anything is staged, so nothing else runs between staging and committing.
            let signature = await GitIdentity.signature(for: repo)
            // `add(path:)` takes a pattern: escaped, `[slug].astro` matches only itself (#2679).
            guard case .success = repo.add(path: EditImportPlan.literalPathspec(relPath)) else { return nil }
            guard case .success(let commit) = repo.commit(message: message, signature: signature) else { return nil }
            return commit.oid.description
        }
    }

    /// `processGitCommit` for a set of paths that belong in **one** commit — e.g. a link post's
    /// entry plus the card image it references (#1451), which must never land in separate commits
    /// (a clone would see an entry pointing at an image that isn't there yet). Same best-effort
    /// contract: nil on any failure, and the caveats on `processGitCommit` apply unchanged.
    ///
    /// Staging several paths is a loop of `add(path:)` calls, and this fork has no index-only
    /// unstage (`remove(path:)` deletes from disk too), so bailing out mid-loop would leave an
    /// earlier path staged with no commit to consume it — which would break `processGitCommit`'s
    /// "nothing else staged in between" assumption for whichever commit runs next. Every path is
    /// therefore checked up front, turning the realistic failure (a path that is neither on disk
    /// nor in the last commit) into a clean no-op before anything is staged. A path that is only in
    /// the last commit is committed as removed (#2679). An `add` that fails for some *other*
    /// reason after that check can still leave a partial stage; that window is narrow enough to
    /// accept rather than grow the fork's API for.
    @Sendable public static func processGitCommitPaths(
        _ projectRoot: URL, _ relPaths: [String], _ message: String
    ) async -> String? {
        guard !relPaths.isEmpty else { return nil }
        return await SiteHistoryQueue.run(in: projectRoot) { () -> String? in
            SwiftGit2Bootstrap.ensureInitialized
            guard case .success(let repo) = Repository.at(projectRoot) else { return nil }
            let removed = Set(relPaths.filter {
                !FileManager.default.fileExists(atPath: projectRoot.appendingPathComponent($0).path)
            })
            guard removed.allSatisfy({ repo.headHasEntry(atPath: $0) }) else { return nil }
            // Resolved before anything is staged, so nothing else runs between staging and committing.
            let signature = await GitIdentity.signature(for: repo)
            for relPath in relPaths {
                // `add(path:)` takes a pattern, so an Astro route like `[slug].astro` is escaped to
                // match only itself; `remove(path:)` takes the path as it is.
                let staged = removed.contains(relPath)
                    ? repo.remove(path: relPath) : repo.add(path: EditImportPlan.literalPathspec(relPath))
                guard case .success = staged else { return nil }
            }
            guard case .success(let commit) = repo.commit(message: message, signature: signature) else { return nil }
            return commit.oid.description
        }
    }

    /// Default `GitHasCommit`: walks history from HEAD looking for an exact message match.
    /// Best-effort like `processGitCommit` — an unreadable repo or unresolvable HEAD (e.g. zero
    /// commits) reports `false`, which `publish` treats as "never published," the safe default.
    @Sendable public static func hasCommit(_ projectRoot: URL, _ message: String) async -> Bool {
        SwiftGit2Bootstrap.ensureInitialized
        guard case .success(let repo) = Repository.at(projectRoot) else { return false }
        guard case .success(let head) = repo.HEAD() else { return false }
        for result in repo.commits(from: head.oid) {
            guard case .success(let commit) = result else { continue }
            if commit.message.trimmingCharacters(in: .whitespacesAndNewlines) == message { return true }
        }
        return false
    }
    #else
    /// Stage and commit exactly `relPath` on the current branch. Returns the new HEAD SHA,
    /// or nil on any failure (not a repo, rejecting hook, git missing) — best-effort, mirroring
    /// the Node sidecar's `commitFile`. Off-Darwin there's no App Sandbox to route around, so
    /// plain subprocess git remains correct here rather than a gap to fill.
    @Sendable public static func processGitCommit(_ projectRoot: URL, _ relPath: String, _ message: String) async -> String? {
        await SiteHistoryQueue.run(in: projectRoot) { () -> String? in
            let git = URL(fileURLWithPath: "/usr/bin/git")
            guard await runGit(["rev-parse", "--git-dir"], git: git, currentDirectoryURL: projectRoot) != nil,
                  await runGit(["add", "--", relPath], git: git, currentDirectoryURL: projectRoot) != nil,
                  await runGit(["commit", "-m", message, "--", relPath], git: git, currentDirectoryURL: projectRoot) != nil,
                  let head = await runGit(["rev-parse", "HEAD"], git: git, currentDirectoryURL: projectRoot)
            else { return nil }
            return head.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// `processGitCommit` for a set of paths that belong in **one** commit — e.g. a link post's
    /// entry plus the card image it references (#1451), which must never land in separate commits
    /// (a clone would see an entry pointing at an image that isn't there yet). Same best-effort
    /// contract as `processGitCommit`: nil on any failure. A path that is only in the last commit
    /// is committed as removed (#2679).
    @Sendable public static func processGitCommitPaths(
        _ projectRoot: URL, _ relPaths: [String], _ message: String
    ) async -> String? {
        guard !relPaths.isEmpty else { return nil }
        return await SiteHistoryQueue.run(in: projectRoot) { () -> String? in
            let git = URL(fileURLWithPath: "/usr/bin/git")
            guard await runGit(["rev-parse", "--git-dir"], git: git, currentDirectoryURL: projectRoot) != nil,
                  await runGit(["add", "--"] + relPaths, git: git, currentDirectoryURL: projectRoot) != nil,
                  await runGit(["commit", "-m", message, "--"] + relPaths, git: git, currentDirectoryURL: projectRoot) != nil,
                  let head = await runGit(["rev-parse", "HEAD"], git: git, currentDirectoryURL: projectRoot)
            else { return nil }
            return head.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// Default `GitHasCommit` off-Darwin: `git log --grep` narrows to candidates, then each is
    /// confirmed for an exact match (the message shell-metacharacter-escaped via -F/--fixed-strings
    /// wouldn't itself need this, but this avoids depending on --grep's own exact-match semantics).
    @Sendable public static func hasCommit(_ projectRoot: URL, _ message: String) async -> Bool {
        let git = URL(fileURLWithPath: "/usr/bin/git")
        guard let result = try? await ProcessSupervisor.shared.run(
            source: "git:content",
            executable: git,
            arguments: ["log", "--format=%s", "--fixed-strings", "--grep=\(message)"],
            currentDirectoryURL: projectRoot), result.exitCode == 0 else { return false }
        return result.stdout.split(separator: "\n").contains { $0.trimmingCharacters(in: .whitespaces) == message }
    }
    #endif

    #if canImport(Darwin)
    /// Stage-delete and commit exactly `relPath` on the current branch (`git rm` + `git commit`
    /// equivalent). Returns the new HEAD SHA, or nil on any failure (not a repo, no HEAD copy) —
    /// best-effort, mirroring `processGitCommit`'s shape exactly. A missing git identity is not
    /// one of those failures: it resolves through `GitIdentity`, which falls back to the app's own
    /// identity rather than aborting the delete (#969).
    /// Git history is the sole undo/archive mechanism for this delete; there is no separate
    /// trash/archive path. Via SwiftGit2 (in-process libgit2, #640): `/usr/bin/git` cannot
    /// execute at all under App Sandbox. Uses three fork-specific additions —
    /// `headHasEntry(atPath:)`, `remove(path:)`, `restorePathFromHEAD(_:)` — landed on
    /// `anglesite/SwiftGit2` specifically for this conversion.
    @Sendable public static func processGitDelete(_ projectRoot: URL, _ relPath: String, _ message: String) async -> String? {
        await SiteHistoryQueue.run(in: projectRoot) { await deleteInTurn(projectRoot, relPath, message) }
    }

    /// ``processGitDelete(_:_:_:)``, once no other operation is staging or committing in this site.
    private static func deleteInTurn(_ projectRoot: URL, _ relPath: String, _ message: String) async -> String? {
        SwiftGit2Bootstrap.ensureInitialized
        guard case .success(let repo) = Repository.at(projectRoot) else { return nil }
        // Require a HEAD copy before touching anything: if the commit below fails after the
        // remove already succeeds, the only safe rollback is restoring from HEAD, which needs
        // HEAD to actually have the file. A staged-but-never-committed file would otherwise risk
        // ending up gone from both the index and the working tree with no way back — refusing up
        // front is a clean, side-effect-free failure instead.
        guard repo.headHasEntry(atPath: relPath) else { return nil }
        // Resolved before anything is staged, so nothing else runs between staging and committing.
        let signature = await GitIdentity.signature(for: repo)
        guard case .success = repo.remove(path: relPath) else { return nil }

        // remove(path:)'s working-tree unlink is best-effort (it swallows the error via `try?`,
        // to tolerate a file that's already gone) — so a `.success` here only guarantees the
        // index was updated, not that the file actually left disk. An immutable/locked file (or
        // any other unlink failure) would otherwise commit a "deleted" entry while the file sits
        // on disk, now orphaned and untracked (#1446). Verify explicitly before trusting it.
        if FileManager.default.fileExists(atPath: projectRoot.appendingPathComponent(relPath).path) {
            // The file itself was never touched (the unlink that would have modified it failed
            // before any write), so its content still matches HEAD's blob — re-staging it via
            // `add(path:)` (a read + index update) restores the index without writing to the
            // working tree. `restorePathFromHEAD`'s force-checkout would try to overwrite that
            // same unwritable file and fail for the identical reason the unlink did.
            // Both take a pattern, so the path is escaped (see `processGitCommit`).
            if case .failure = repo.add(path: EditImportPlan.literalPathspec(relPath)) {
                await LogCenter.shared.append(
                    source: "dead-assets:delete", level: .error,
                    text: "processGitDelete: remove(path:) reported success for \(relPath) but the file is still on disk (working-tree unlink likely failed) AND rollback (add(path:)) also failed — the git index may be desynced from the working tree. Manual recovery may be needed in \(projectRoot.path).")
            }
            return nil
        }

        guard case .success(let commit) = repo.commit(message: message, signature: signature) else {
            // remove(path:) already removed the file from the index and working tree before the
            // commit failed — restore both from HEAD so a failed delete never leaves the file gone
            // without a commit. Same "never a raw non-git-recoverable delete" safety property the
            // happy path relies on, applied to the failure path too.
            // This second failure (the rollback itself also failing) has no regression test: by
            // this point the `headHasEntry` guard above has already confirmed HEAD has the file,
            // so the restore failing here means something environmental went wrong between that
            // check and this line (disk full, permissions revoked mid-flight) — genuinely hard to
            // construct reliably/portably in a test, and narrower than it looks since the
            // precondition above already rules out the most common cause (no HEAD copy). Logged
            // rather than silently swallowed so it's at least diagnosable if it ever fires for
            // real.
            if case .failure = repo.restorePathFromHEAD(EditImportPlan.literalPathspec(relPath)) {
                await LogCenter.shared.append(
                    source: "dead-assets:delete", level: .error,
                    text: "processGitDelete: commit failed for \(relPath) AND rollback (restorePathFromHEAD) also failed — the file may be missing from disk with no commit recording its removal. Manual recovery may be needed in \(projectRoot.path).")
            }
            return nil
        }
        return commit.oid.description
    }
    #else
    /// Stage-delete and commit exactly `relPath` on the current branch (`git rm` + `git commit`).
    /// Returns the new HEAD SHA, or nil on any failure (not a repo, dirty tree, rejecting hook,
    /// git missing, no HEAD copy) — best-effort, mirroring `processGitCommit`'s shape exactly.
    /// Git history is the sole undo/archive mechanism for this delete; there is no separate
    /// trash/archive path. Off-Darwin there's no App Sandbox to route around, so plain subprocess
    /// git remains correct here rather than a gap to fill.
    @Sendable public static func processGitDelete(_ projectRoot: URL, _ relPath: String, _ message: String) async -> String? {
        await SiteHistoryQueue.run(in: projectRoot) { await deleteInTurn(projectRoot, relPath, message) }
    }

    /// ``processGitDelete(_:_:_:)``, once no other operation is staging or committing in this site.
    private static func deleteInTurn(_ projectRoot: URL, _ relPath: String, _ message: String) async -> String? {
        let git = URL(fileURLWithPath: "/usr/bin/git")
        func run(_ args: [String]) async -> ProcessSupervisor.RunResult? {
            await runGit(args, git: git, currentDirectoryURL: projectRoot)
        }
        guard await run(["rev-parse", "--git-dir"]) != nil else { return nil }
        // Require a HEAD copy before touching anything: if `git commit` fails after `git rm`
        // already succeeds, the only safe rollback is `git checkout HEAD -- relPath`, which needs
        // HEAD to actually have the file. A staged-but-never-committed file (`git add`ed, no
        // commit yet) would otherwise risk ending up gone from both the index and the working
        // tree with no way back — refusing up front is a clean, side-effect-free failure instead.
        guard await run(["cat-file", "-e", "HEAD:" + relPath]) != nil else { return nil }
        guard await run(["rm", "--", relPath]) != nil else { return nil }
        guard await run(["commit", "-m", message, "--", relPath]) != nil else {
            // `git rm` already removed the file from the index and working tree before the
            // commit failed (no identity configured, a rejecting pre-commit hook, etc.) —
            // restore both from HEAD so a failed delete never leaves the file gone without a
            // commit. Same "never a raw non-git-recoverable delete" safety property the happy
            // path relies on, applied to the failure path too.
            // This second failure (the rollback itself also failing) has no regression test: by
            // this point the `cat-file -e HEAD:relPath` guard above has already confirmed HEAD
            // has the file, so `checkout HEAD --` failing here means something environmental went
            // wrong between that check and this line (disk full, permissions revoked mid-flight)
            // — genuinely hard to construct reliably/portably in a test, and narrower than it
            // looks since the precondition above already rules out the most common cause (no HEAD
            // copy). Logged rather than silently swallowed so it's at least diagnosable if it
            // ever fires for real.
            let restored = await run(["checkout", "HEAD", "--", relPath])
            if restored == nil {
                await LogCenter.shared.append(
                    source: "dead-assets:delete", level: .error,
                    text: "processGitDelete: commit failed for \(relPath) AND rollback (git checkout HEAD --) also failed — the file may be missing from disk with no commit recording its removal. Manual recovery may be needed in \(projectRoot.path).")
            }
            return nil
        }
        guard let head = await run(["rev-parse", "HEAD"]) else { return nil }
        return head.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    #endif
}
