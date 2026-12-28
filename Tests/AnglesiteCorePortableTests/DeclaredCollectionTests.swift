import Foundation
import Testing
import AnglesiteTestSupport
@testable import AnglesiteCore

/// A site's own content collections (#2675): what its content config says about them, and that the
/// scan, the entry form and **New** go by it.
@Suite("Declared collections")
struct DeclaredCollectionTests {
    private let siteID = "site-1"

    /// The shape of dwk.io's config: one collection, a schema function, and a required record.
    private static let projectsConfig = """
    import { defineCollection } from 'astro:content';
    import { z } from 'astro/zod';
    import { glob } from 'astro/loaders';

    const projects = defineCollection({
      loader: glob({ pattern: '**/*.md', base: './src/content/projects' }),
      schema: ({ image }) => z.object({
        title: z.string(),
        description: z.string().optional(),
        date: z.coerce.date(),
        // Shown under "Now" on the home page; the rest go in the archive.
        now: z.boolean().default(false),
        tags: z.array(z.string()).default(['project']),
        hero: z.object({ src: image(), alt: z.string() }).optional(),
        schema: z.record(z.string(), z.any()),
      }),
    });

    export const collections = { projects };
    """

    private static let entryPage = """
    ---
    import { getCollection, render } from 'astro:content';
    export async function getStaticPaths() {
      return (await getCollection('projects')).map(project => ({ params: { slug: project.id }, props: { project } }));
    }
    const { Content } = await render(Astro.props.project);
    ---
    <Content />
    """

    private func projectsSite(_ more: [String: String] = [:]) throws -> URL {
        try writeSiteTree(prefix: "declared-collections", [
            "src/content.config.ts": Self.projectsConfig,
            "src/pages/index.astro": "<h1>Home</h1>",
            "src/pages/[...slug].astro": Self.entryPage,
            "src/content/projects/anglesite.md": "---\ntitle: Anglesite\ndate: 2026-05-11T00:00:00.000Z\nschema:\n  name: Anglesite\n---\nBody\n",
            "src/content/projects/noodle.md": "---\ntitle: Noodle\ndate: 2025-01-02\nschema: {}\n---\nBody\n",
            "src/content/projects/noodle-logo.png": "PNG",
        ].merging(more) { $1 })
    }

    private func parse(_ source: String, modules: [String: String] = [:]) -> ContentConfigParser.Result {
        ContentConfigParser(source: source, loadModule: { modules[$0] }).parse()
    }

    private func operations(_ root: URL) -> NativeContentOperations {
        NativeContentOperations(
            siteDirectory: { _ in root },
            gitCommit: { _, _, _ in "abc" },
            gitHasCommit: { _, _ in false },
            now: { Date(timeIntervalSince1970: 1_800_000_000) })
    }

    private func text(_ path: String, in root: URL) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    // MARK: Reading the config

    @Test("reads a schema function's fields, their controls and what a new entry needs")
    func readsProjects() throws {
        let projects = try #require(parse(Self.projectsConfig).collections.first)
        #expect(projects.name == "projects")
        #expect(projects.directory == "src/content/projects")
        #expect(projects.isSiteOwn)
        #expect(projects.canCreateEntry)
        #expect(projects.formFields == [
            ContentTypeField("title", .string, required: true),
            ContentTypeField("description", .string),
            ContentTypeField("date", .datetime, required: true),
            ContentTypeField("now", .bool),
            ContentTypeField("tags", .stringArray),
            // `hero` and `schema` have no control: the form leaves them in the file as they are.
            ContentTypeField("body", .markdown),
        ])
    }

    @Test("the exported key names a collection, not its constant")
    func exportedKeyIsTheName() {
        let result = parse("""
        const blogCollection = defineCollection({ schema: z.object({ title: z.string() }) });
        // const old = defineCollection({ schema: z.object({ gone: z.string() }) });
        export const collections = {
          'blog': blogCollection,
          "case-studies": defineCollection({ loader: glob({ pattern: "*.md", base: "content/cases" }) }),
        } satisfies Record<string, unknown>;
        """)
        #expect(result.isComplete)
        #expect(result.collections.map(\.name) == ["blog", "case-studies"])
        #expect(result.collections.map(\.directory) == ["src/content/blog", "content/cases"])
        #expect(result.collections.map(\.displayName) == ["Blog", "Case studies"])
        // A known name in the folder it's known by isn't the site's own.
        #expect(result.collections.map(\.isSiteOwn) == [false, true])
        #expect(result.collections[1].schema == .none)
    }

    @Test("a spread of an object in the config brings in its collections")
    func spreadExportIsFollowed() throws {
        let config = """
        const blog = defineCollection({ schema: z.object({ title: z.string() }) });
        const core = { blog, work: defineCollection({}) };
        export const collections = { ...core, work: defineCollection({ loader: glob({ pattern: '*.md', base: 'work' }) }) };
        """
        let result = parse(config)
        #expect(result.isComplete)
        #expect(result.collections.map(\.name) == ["blog", "work"])
        #expect(result.collections.last?.directory == "work")
        let root = try writeSiteTree(prefix: "declared-collections", ["src/content.config.ts": config])
        #expect(PostCollectionResolver.resolve(siteDirectory: root) == .collection(name: "blog", declaredFields: ["title"]))
    }

    @Test("a spread in the export means the list can miss a collection")
    func spreadExportIsIncomplete() {
        let result = parse("export const collections = { ...shared, work: defineCollection({}) };")
        #expect(!result.isComplete)
        #expect(result.collections.map(\.name) == ["work"])
    }

    @Test("follows schemas and shared fields into constants and the site's modules")
    func followsNames() throws {
        let result = parse("""
        import { recipeSchema } from "./schemas";
        const seo = { summary: z.string().max(160), canonical: z.string().url().optional() };
        const base = z.object({ title: z.string().min(1, "Needed"), ...seo });
        const work = defineCollection({ schema: base.extend({ year: z.number() }) });
        const talks = defineCollection({ schema: z.object({ ...seo, title: z.string() }).strict() });
        const recipes = defineCollection({ schema: recipeSchema });
        const odd = defineCollection({ schema: z.object({ ...fromSomewhere, title: z.string() }) });
        export const collections = { work, talks, recipes, odd };
        """, modules: ["./schemas": """
        const level = z.enum(["easy", 'hard']);
        export const recipeSchema = z.object({ name: z.string(), level, serves: z.coerce.number().optional() });
        """])
        func fields(_ name: String) throws -> [ContentTypeField] {
            try #require(result.collections.first { $0.name == name }).formFields.filter { $0.kind != .markdown }
        }
        #expect(try fields("talks") == [
            ContentTypeField("summary", .string, required: true), ContentTypeField("canonical", .url),
            ContentTypeField("title", .string, required: true),
        ])
        #expect(try fields("recipes") == [
            ContentTypeField("name", .string, required: true),
            ContentTypeField("level", .enum(cases: ["easy", "hard"]), required: true),
            ContentTypeField("serves", .number),
        ])
        // A chain that starts at a constant isn't followed, and an unknown spread can hide a field.
        #expect(result.collections[0].schema == .unreadable)
        #expect(!result.collections[0].canCreateEntry)
        #expect(result.collections[3].hasReadableFields)
        #expect(!result.collections[3].canCreateEntry)
    }

    @Test("a boolean that isn't off by default keeps its unset state")
    func booleans() throws {
        let work = try #require(parse("""
        export const collections = { work: defineCollection({ schema: z.object({
          a: z.boolean(), b: z.boolean().default(false), c: z.boolean().default(true), d: z.boolean().optional(),
        }) }) };
        """).collections.first)
        #expect(work.formFields.dropLast().map(\.kind) == [.bool, .bool, .optionalBool, .optionalBool])
    }

    @Test("names the required fields that a new entry can't have")
    func blockingFields() throws {
        let work = try #require(parse("""
        export const collections = { work: defineCollection({ schema: ({ image }) => { const x = 1; return z.object({
          title: z.string().min(1), cover: image(), code: z.string().regex(/^[a-z'"/]+$/), link: z.string().url(),
          when: z.date(), author: reference('people'), notes: z.string().min(5).optional(), extra: z.object({ a: z.string().optional() }),
        }); } }) };
        """).collections.first)
        #expect(work.fieldsBlockingNewEntry == ["cover", "code", "author"])
        #expect(!work.canCreateEntry)
    }

    @Test("the loader's folder and patterns say which files are entries", arguments: [
        ("glob({ pattern: '**/*.md', base: './src/data/work' })", "src/data/work", ["a.md", "2026/b.md"], ["a.mdx", "a.png"]),
        ("glob({ pattern: 'work/**/[^_]*.{md,mdx}', base: 'src/content' })", "src/content/work", ["a.mdx", "x/b.md"], ["_draft.md", "a.mdoc"]),
        ("glob({ pattern: ['*.md', '!skip.md'], base: `./work` })", "work", ["a.md"], ["skip.md", "x/a.md"]),
        ("glob({ pattern: 'docs/*/index.md' })", "docs", ["one/index.md"], ["index.md"]),
        ("glob({ pattern: ['work/*.md', '!work/_*.md', '!drafts/**'], base: 'src/content' })", "src/content/work", ["a.md"], ["_a.md", "x/a.md"]),
        ("myLoader({ url })", "src/content/work", ["a.md", "a.mdoc"], ["a.json"]),
    ])
    func loaderFolder(loader: String, directory: String, entries: [String], others: [String]) throws {
        let work = try #require(parse("""
        export const collections = { work: defineCollection({ loader: \(loader) }) };
        """).collections.first)
        #expect(work.directory == directory)
        for entry in entries { #expect(work.contains("\(directory)/\(entry)"), "\(entry)") }
        for other in others { #expect(!work.contains("\(directory)/\(other)"), "\(other)") }
        #expect(work.newEntryPath(slug: "new") != nil)
        #expect(!work.contains("elsewhere/a.md"))
        #expect(work.files.hasCustomIDs == loader.hasPrefix("myLoader"))
    }

    @Test("a collection whose entries aren't files in the site isn't shown", arguments: [
        "file('src/data/people.json')", "glob({ pattern: '**/*.md', base: '../outside' })",
        "glob({ pattern: '**/*.md' })", "glob({ pattern: '*.md', base: '/etc' })",
    ])
    func noFolder(loader: String) throws {
        let people = try #require(parse(
            "export const collections = { people: defineCollection({ loader: \(loader) }) };").collections.first)
        #expect(people.directory == nil)
        #expect(!people.isSiteOwn)
    }

    // MARK: The navigator

    @Test("a site with only `projects` shows its entries, at the addresses its pages give them")
    func scansProjects() throws {
        let posts = ContentScanner.scan(projectRoot: try projectsSite(), siteID: siteID).posts
        #expect(posts.map(\.title) == ["Anglesite", "Noodle"])
        #expect(posts.allSatisfy { $0.collection == "projects" })
        #expect(posts.map(\.id) == ["site-1:post:projects/anglesite", "site-1:post:projects/noodle"])
        #expect(posts.map(postRoute(for:)) == ["/anglesite/", "/noodle/"])
        #expect(posts[0].publishDate == ISO8601Timestamp.date(from: "2026-05-11T00:00:00.000Z"))

        let tree = buildSiteURLTree(pages: [], posts: posts, feedCollections: [])
        #expect(tree.map(\.title) == ["Projects"])
        // Nothing is served at /projects/, so the row opens the folder that serves the entries.
        #expect(tree.first?.target == .directory(collection: "projects", route: "/"))
        #expect(tree.first?.children?.map(\.title) == ["Anglesite", "Noodle"])
    }

    @Test("the page that renders an entry gives the address, not a page that lists them")
    func entryRoutes() throws {
        let list = "---\nconst all = await getCollection('projects');\n---\n<ul />"
        let root = try projectsSite([
            "src/pages/work/[id].astro": Self.entryPage,
            "src/pages/tags/[tag].astro": list,
        ])
        let routes = Set(ContentScanner.scan(projectRoot: root, siteID: siteID).posts.map(\.routeBase))
        #expect(routes == ["/work/"])

        let listed = try writeSiteTree(prefix: "declared-collections", [
            "src/content.config.ts": Self.projectsConfig,
            "src/pages/tags/[tag].astro": list,
            "src/content/projects/one.md": "---\ntitle: One\n---\n",
        ])
        #expect(ContentScanner.scan(projectRoot: listed, siteID: siteID).posts.map(postRoute(for:)) == ["/projects/one/"])
    }

    @Test("entries in folders, and with a name that another collection has, all stay")
    func distinctEntries() throws {
        let root = try writeSiteTree(prefix: "declared-collections", [
            "src/content.config.ts": """
            export const collections = {
              work: defineCollection({ loader: glob({ pattern: '**/*.md', base: 'work' }) }),
              notes: defineCollection({ loader: glob({ pattern: '**/*.md', base: 'src/content/notes' }) }),
            };
            """,
            "work/First Job/index.md": "---\ntitle: First\n---\n",
            "work/second/index.md": "---\ntitle: Second\n---\n",
            "work/hello.md": "---\ntitle: Work hello\n---\n",
            "work/node_modules/pkg/readme.md": "x",
            "src/content/notes/hello.md": "---\ntitle: Note hello\n---\n",
        ])
        let posts = ContentScanner.scan(projectRoot: root, siteID: siteID).posts
        #expect(Set(posts.map(\.id)) == [
            "site-1:post:hello", "site-1:post:work/hello", "site-1:post:work/first-job", "site-1:post:work/second",
        ])
        #expect(posts.first { $0.id == "site-1:post:hello" }?.collection == "notes")
    }

    @Test("the template's own collections do not change")
    func templateIsUnchanged() throws {
        let config = try String(contentsOf: templateConfig, encoding: .utf8)
        let root = try writeSiteTree(prefix: "declared-collections", [
            "src/content.config.ts": config,
            "src/content/blog/welcome.md": "---\ntitle: Welcome\npubDate: 2026-01-01\n---\n",
            "src/content/notes/2026/one.md": "---\npublishDate: 2026-01-01\n---\n",
        ])
        let parsed = FrontmatterSchemaReader.declaredCollections(siteDirectory: root)
        #expect(parsed.isComplete)
        #expect(parsed.collections.filter(\.isSiteOwn).isEmpty)
        let registry = ContentTypeRegistry.site(siteDirectory: root)
        #expect(registry.all == ContentTypeRegistry().all)
        // `blog` is no content type, but its posts can be drafts.
        #expect(registry.descriptor(forCollection: "blog") == nil)
        #expect(registry.draftSwitchDescriptor(forCollection: "blog") != nil)
        // Every built-in collection type is still offered, in the same order.
        #expect(ContentTypeRegistry.newEntryTypes(siteDirectory: root).map(\.id)
            == ContentTypeRegistry().collectionBackedTypeIDs)
        let posts = ContentScanner.scan(projectRoot: root, siteID: siteID).posts
        #expect(posts.map(\.id) == ["site-1:post:welcome", "site-1:post:one"])
        #expect(posts.map(postRoute(for:)) == ["/blog/welcome/", "/notes/2026/one/"])
    }

    private var templateConfig: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Template/src/content.config.ts")
    }

    // MARK: The entry form

    @Test("an entry opens in a form with its own fields, and saving changes only the edited one")
    func entryForm() throws {
        let root = try projectsSite()
        let registry = ContentTypeRegistry.site(siteDirectory: root)
        let path = "src/content/projects/anglesite.md"
        let descriptor = try #require(ContentTypeResolver.descriptor(forRelativePath: path, registry: registry))
        #expect(descriptor.id == "projects")
        #expect(descriptor.displayName == "Projects")

        let before = try text(path, in: root)
        var values = TypedContentEditor.read(before, descriptor: descriptor)
        #expect(TypedContentEditor.write(values, into: before, descriptor: descriptor) == before)
        values["title"] = .text("Anglesite 2")
        #expect(TypedContentEditor.write(values, into: before, descriptor: descriptor)
            == before.replacingOccurrences(of: "title: Anglesite\n", with: "title: \"Anglesite 2\"\n"))
    }

    @Test("without a schema that can be read, an entry gets the plain form")
    func unreadableSchemaHasNoForm() throws {
        let root = try writeSiteTree(prefix: "declared-collections", [
            "src/content.config.ts": "import { s } from 'pkg';\nexport const collections = { work: defineCollection({ schema: s }) };",
            "src/content/work/a.md": "---\ntitle: A\n---\n",
        ])
        let registry = ContentTypeRegistry.site(siteDirectory: root)
        #expect(registry.descriptor(forCollection: "work") != nil)
        #expect(ContentTypeResolver.descriptor(forRelativePath: "src/content/work/a.md", registry: registry) == nil)
    }

    @Test("a collection named like a built-in type doesn't replace it")
    func builtInIDsStay() throws {
        let root = try writeSiteTree(prefix: "declared-collections", [
            "src/content.config.ts": "export const collections = { event: defineCollection({}) };",
        ])
        let registry = ContentTypeRegistry.site(siteDirectory: root)
        #expect(registry.descriptor(id: "event")?.collection == "events")
        #expect(registry.descriptor(forCollection: "event")?.id == "event-collection")
    }

    // MARK: New, Duplicate, Publish

    @Test("a site's own items collection stays its own, and Anglesite's is the built-in type")
    func ownItems() throws {
        func types(_ schema: String) throws -> [ContentTypeDescriptor] {
            let root = try projectsSite(["src/content.config.ts": """
                const items = defineCollection({
                  loader: glob({ pattern: "**/*.md", base: "./src/content/items" }),
                  schema: \(schema),
                });
                export const collections = { items };
                """])
            defer { try? FileManager.default.removeItem(at: root) }
            return ContentTypeRegistry.newEntryTypes(siteDirectory: root)
        }
        let known = try types("z.object({ name: z.string(), price: z.string().optional(), section: z.string().optional(), extra: z.string().optional() })")
        #expect(known.map(\.id) == ["item"])
        let own = try types("z.object({ title: z.string(), year: z.number() })")
        #expect(own.map(\.id) == ["items"])
        #expect(own.first?.fields.map(\.name).prefix(2) == ["title", "year"])
        #expect(try types("makeSchema()").map(\.id) == ["items"])
    }

    @Test("New offers the declared collections, and only those")
    func newEntryTypes() throws {
        #expect(ContentTypeRegistry.newEntryTypes(siteDirectory: try projectsSite()).map(\.id) == ["projects"])
        let bare = try writeSiteTree(prefix: "declared-collections", ["package.json": "{}"])
        #expect(ContentTypeRegistry.newEntryTypes(siteDirectory: bare).map(\.id)
            == ContentTypeRegistry().collectionBackedTypeIDs)
    }

    @Test("a new entry has every required field")
    func createsEntry() async throws {
        let root = try projectsSite()
        let result = await operations(root).createTyped(
            siteID: siteID, typeID: "projects", title: "My \"new\" thing", slug: nil)
        #expect(result == .created(filePath: "src/content/projects/my-new-thing.md", identifier: "projects/my-new-thing"))
        #expect(try text("src/content/projects/my-new-thing.md", in: root) == """
        ---
        title: "My \\"new\\" thing"
        date: 2027-01-15T08:00:00.000Z
        schema: {}
        ---

        Write here.

        """)
    }

    @Test("Shortcuts and AppleScript make the same entry when they name the collection")
    func createPostNamesCollection() async throws {
        let root = try projectsSite()
        let result = await operations(root).createPost(siteID: siteID, title: "Named", collection: "projects", slug: nil)
        #expect(result == .created(filePath: "src/content/projects/named.md", identifier: "projects/named"))
        #expect(try text("src/content/projects/named.md", in: root).contains("schema: {}"))

        guard case .failed(let reason, _) = await operations(root).createPost(
            siteID: siteID, title: "Unnamed", collection: nil, slug: nil)
        else { Issue.record("a site with no blog needs a collection"); return }
        #expect(reason.contains("projects"))
    }

    @Test("a new entry that the schema would refuse isn't written")
    func refusesInvalidEntry() async throws {
        let root = try writeSiteTree(prefix: "declared-collections", [
            "src/content.config.ts": """
            export const collections = { work: defineCollection({ schema: ({ image }) => z.object({ title: z.string(), cover: image() }) }) };
            """,
        ])
        guard case .failed(let reason, _) = await operations(root).createTyped(
            siteID: siteID, typeID: "work", title: "A", slug: nil)
        else { Issue.record("expected a refusal"); return }
        #expect(reason.contains("cover"))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("src/content/work/a.md").path))
    }

    @Test("a blog in a folder of its own takes New Post there")
    func blogElsewhere() async throws {
        let root = try writeSiteTree(prefix: "declared-collections", [
            "src/content.config.ts": """
            const blogCollection = defineCollection({
              loader: glob({ pattern: "**/*.mdx", base: "./content/blog" }),
              schema: z.object({ title: z.string(), pubDate: z.coerce.date(), draft: z.boolean().optional() }),
            });
            export const collections = { blog: blogCollection };
            """,
            "content/blog/one.mdx": "---\ntitle: One\npubDate: 2026-01-01\n---\n",
        ])
        #expect(ContentScanner.scan(projectRoot: root, siteID: siteID).posts.map(\.filePath) == ["content/blog/one.mdx"])
        let result = await operations(root).createPost(siteID: siteID, title: "Two", collection: nil, slug: nil)
        #expect(result == .created(filePath: "content/blog/two.mdx", identifier: "blog/two"))
        #expect(try text("content/blog/two.mdx", in: root).contains("draft: true"))

        let published = await operations(root).publish(
            siteID: siteID, relativePath: "content/blog/two.mdx", collection: "blog")
        #expect(published == .created(filePath: "content/blog/two.mdx", identifier: "blog/two"))
        #expect(try text("content/blog/two.mdx", in: root).contains("draft: false"))
    }

    @Test("a copy stays beside the original")
    func duplicates() async throws {
        let root = try projectsSite(["src/content/projects/2026/deep.md": "---\ntitle: Deep\ndate: 2026-01-01\nschema: {}\n---\n"])
        let result = await operations(root).duplicatePost(
            siteID: siteID, relativePath: "src/content/projects/2026/deep.md", collection: "projects", title: "Deep")
        #expect(result == .created(filePath: "src/content/projects/2026/deep-copy.md", identifier: "projects/2026/deep-copy"))
    }

    @Test("a copy of an entry with a folder of its own gets a folder too, with its images")
    func duplicatesFolder() async throws {
        let root = try docsSite()
        let new = await operations(root).createTyped(siteID: siteID, typeID: "docs", title: "Two", slug: nil)
        #expect(new == .created(filePath: "docs/two/index.md", identifier: "docs/two"))

        let copy = await operations(root).duplicatePost(
            siteID: siteID, relativePath: "docs/one/index.md", collection: "docs", title: "One")
        #expect(copy == .created(filePath: "docs/one-copy/index.md", identifier: "docs/one-copy"))
        #expect(try text("docs/one-copy/index.md", in: root).contains("title: \"One Copy\""))
        #expect(try text("docs/one-copy/img/a.png", in: root) == "PNG")
        #expect(try text("docs/one/img/a.png", in: root) == "PNG")

        let again = await operations(root).duplicatePost(
            siteID: siteID, relativePath: "docs/one/index.md", collection: "docs", title: "One")
        #expect(again == .created(filePath: "docs/one-copy-2/index.md", identifier: "docs/one-copy-2"))
    }

    private func docsSite() throws -> URL {
        try writeSiteTree(prefix: "declared-collections", [
            "src/content.config.ts": """
            export const collections = { docs: defineCollection({
              loader: glob({ pattern: '*/index.md', base: 'docs' }),
              schema: z.object({ title: z.string(), draft: z.boolean().optional(), publishDate: z.string().optional() }),
            }) };
            """,
            "docs/one/index.md": "---\ntitle: One\ndraft: true\n---\n![](./img/a.png)\n",
            "docs/one/img/a.png": "PNG",
        ])
    }

    @Test("Publish writes no date in a text field, and tells folder entries apart")
    func publishesFolderEntry() async throws {
        let root = try docsSite()
        let messages = CommitMessages()
        let operations = NativeContentOperations(
            siteDirectory: { _ in root },
            gitCommit: { _, _, message in await messages.add(message); return "abc" },
            gitHasCommit: { _, _ in false })
        let result = await operations.publish(siteID: siteID, relativePath: "docs/one/index.md", collection: "docs")
        #expect(result == .created(filePath: "docs/one/index.md", identifier: "docs/one"))
        #expect(try text("docs/one/index.md", in: root) == "---\ntitle: One\ndraft: false\n---\n![](./img/a.png)\n")
        #expect(await messages.all == ["anglesite: publish docs one"])
    }

    /// A new post in the template's `blog` starts as a draft, so Publish must take it live.
    @Test("a post in the template's blog can be published and moved back to the drafts")
    func publishesTemplateBlogPost() async throws {
        let root = try writeSiteTree(prefix: "declared-collections", [
            "src/content.config.ts": try String(contentsOf: templateConfig, encoding: .utf8),
        ])
        let messages = CommitMessages()
        let operations = NativeContentOperations(
            siteDirectory: { _ in root },
            gitCommit: { _, _, message in await messages.add(message); return "abc" },
            gitHasCommit: { _, message in await messages.all.contains(message) },
            now: { Date(timeIntervalSince1970: 1_800_000_000) })
        let path = "src/content/blog/hello.md"
        let created = await operations.createPost(siteID: siteID, title: "Hello", collection: nil, slug: nil)
        #expect(created == .created(filePath: path, identifier: "hello"))
        let draft = try text(path, in: root)
            .replacingOccurrences(of: "2027-01-15T08:00:00.000Z", with: "2026-01-01")
        try draft.write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)

        let published = await operations.publish(siteID: siteID, relativePath: path, collection: "blog")
        #expect(published == .created(filePath: path, identifier: "hello"))
        let live = try text(path, in: root)
        #expect(live == draft
            .replacingOccurrences(of: "draft: true", with: "draft: false")
            .replacingOccurrences(of: "pubDate: 2026-01-01", with: "pubDate: 2027-01-15T08:00:00.000Z"))

        let unpublished = await operations.unpublish(siteID: siteID, relativePath: path, collection: "blog")
        #expect(unpublished == .created(filePath: path, identifier: "hello"))
        #expect(try text(path, in: root) == live.replacingOccurrences(of: "draft: false", with: "draft: true"))
        #expect(await messages.all == [
            "anglesite: add blog hello", "anglesite: publish blog hello", "anglesite: unpublish blog hello",
        ])
    }

    /// The Welcome post, an import and an edit of the file go live without Publish.
    @Test("a post that was live before Publish keeps its date after a time in the drafts")
    func republishKeepsDate() async throws {
        let post = "---\ntitle: Old\npubDate: 2019-05-01\n---\nHello\n"
        let root = try writeSiteTree(prefix: "declared-collections", [
            "src/content.config.ts": try String(contentsOf: templateConfig, encoding: .utf8),
            "src/content/blog/old.md": post,
        ])
        let messages = CommitMessages()
        let operations = NativeContentOperations(
            siteDirectory: { _ in root },
            gitCommit: { _, _, message in await messages.add(message); return "abc" },
            gitHasCommit: { _, message in await messages.all.contains(message) })
        let path = "src/content/blog/old.md"
        _ = await operations.unpublish(siteID: siteID, relativePath: path, collection: "blog")
        #expect(try text(path, in: root).contains("draft: true"))
        _ = await operations.publish(siteID: siteID, relativePath: path, collection: "blog")
        #expect(try text(path, in: root) == "---\ntitle: Old\npubDate: 2019-05-01\ndraft: false\n---\nHello\n")
    }

    @Test("the first publish stamps the date field that New Post wrote", arguments: [
        ("date: z.coerce.date()", "date"),
        ("publishDate: z.coerce.date().optional(), pubDate: z.coerce.date()", "pubDate"),
    ])
    func publishStampsNewPostDate(dates: String, key: String) async throws {
        let root = try writeSiteTree(prefix: "declared-collections", [
            "src/content.config.ts": """
            const posts = defineCollection({
              schema: z.object({ title: z.string(), \(dates), draft: z.boolean().default(false) }).strict(),
            });
            export const collections = { posts };
            """,
        ])
        let path = "src/content/posts/two-weeks.md"
        _ = await operations(root).createPost(siteID: siteID, title: "Two weeks", collection: nil, slug: nil)
        let draft = try text(path, in: root)
        #expect(draft.contains("\n\(key): 2027-01-15T08:00:00.000Z\n"))
        let later = NativeContentOperations(
            siteDirectory: { _ in root },
            gitCommit: { _, _, _ in "abc" },
            gitHasCommit: { _, _ in false },
            now: { Date(timeIntervalSince1970: 1_800_000_000 + 14 * 86_400) })
        _ = await later.publish(siteID: siteID, relativePath: path, collection: "posts")
        #expect(try text(path, in: root) == draft
            .replacingOccurrences(of: "2027-01-15", with: "2027-01-29")
            .replacingOccurrences(of: "draft: true", with: "draft: false"))
    }

    @Test("a blog whose schema has no draft field is left as it is")
    func blogWithoutDraft() async throws {
        let post = "---\ntitle: One\n---\n"
        let root = try writeSiteTree(prefix: "declared-collections", [
            "src/content.config.ts": """
            const blog = defineCollection({ schema: z.object({ title: z.string() }).strict() });
            export const collections = { blog };
            """,
            "src/content/blog/one.md": post,
        ])
        #expect(ContentTypeRegistry.site(siteDirectory: root).draftSwitchDescriptor(forCollection: "blog") == nil)
        let result = await operations(root).unpublish(
            siteID: siteID, relativePath: "src/content/blog/one.md", collection: "blog")
        guard case .failed = result else { Issue.record("expected a refusal"); return }
        #expect(try text("src/content/blog/one.md", in: root) == post)
    }

    private actor CommitMessages {
        private(set) var all: [String] = []
        func add(_ message: String) { all.append(message) }
    }

    @Test("a copy never has the id of an entry in another collection")
    func duplicateIDIsItsOwn() async throws {
        let root = try projectsSite([
            "src/content/notes/noodle-copy.md": "---\ntitle: Note\n---\n",
            "src/content/projects/slugged.md": "---\ntitle: Slugged\nslug: here\n---\n",
        ])
        for (path, title) in [("noodle", "Noodle"), ("slugged", "Slugged")] {
            guard case .created(let filePath, let identifier) = await operations(root).duplicatePost(
                siteID: siteID, relativePath: "src/content/projects/\(path).md", collection: "projects", title: title)
            else { Issue.record("expected a copy of \(path)"); return }
            let posts = ContentScanner.scan(projectRoot: root, siteID: siteID).posts
            #expect(posts.filter { $0.id == "site-1:post:\(identifier)" }.map(\.filePath) == [filePath])
            #expect(Set(posts.map(\.id)).count == posts.count)
        }
    }

    // MARK: What a new entry's text can be

    @Test("the title goes in one field, and not when the schema has no room for it")
    func titleField() async throws {
        let root = try writeSiteTree(prefix: "declared-collections", [
            "src/content.config.ts": """
            export const collections = { work: defineCollection({ schema: z.object({
              name: z.string().optional(), title: z.string().min(2).max(12, "Too long"), slug: z.string(), year: z.number().max(3000),
            }) }) };
            """,
        ])
        func create(_ title: String) async -> ContentCreateResult {
            await operations(root).createTyped(siteID: siteID, typeID: "work", title: title, slug: nil)
        }
        #expect(await create("Website") == .created(filePath: "src/content/work/website.md", identifier: "work/website"))
        #expect(try text("src/content/work/website.md", in: root)
            == "---\ntitle: \"Website\"\nslug: \"website\"\nyear: 0\n---\n\nWrite here.\n")
        for title in ["New website long", "N"] {
            guard case .failed(let reason, _) = await create(title) else { Issue.record("expected a refusal"); return }
            #expect(reason.contains("title"))
        }

        // "Website Copy" just fits; "Website 12 Copy" doesn't, so the copy keeps the title.
        _ = await create("Website 12")
        guard case .created(let copy, _) = await operations(root).duplicatePost(
            siteID: siteID, relativePath: "src/content/work/website-12.md", collection: "work", title: "Website 12")
        else { Issue.record("expected a copy"); return }
        #expect(try text(copy, in: root).contains("title: \"Website 12\"\nslug: \"website-12-copy\""))
    }

    @Test("a rule on the title or a URL that isn't read blocks New", arguments: [
        "title: z.string().regex(/^A/)", "title: z.string().max(LIMIT)", "title: z.string(), link: z.string().startsWith('https://x.com').url()",
        "title: z.string(), client: z.string().min(1)", "title: z.string(), when: z.date().min(START)",
    ])
    func unreadRules(fields: String) throws {
        let work = try #require(parse("""
        export const collections = { work: defineCollection({ schema: z.object({ \(fields) }) }) };
        """).collections.first)
        #expect(work.fieldsBlockingNewEntry.count == 1)
    }

    // MARK: Addresses

    @Test("an id is relative to the loader's base, and a page can be a folder's index")
    func idIsRelativeToBase() throws {
        let config = "export const collections = { projects: defineCollection({ loader: glob({ pattern: 'work/*.md', base: './src/content' }) }) };"
        let entry = "---\ntitle: Noodle\n---\n"
        let atRoot = try writeSiteTree(prefix: "declared-collections", [
            "src/content.config.ts": config, "src/content/work/noodle.md": entry, "src/pages/[...slug].astro": Self.entryPage,
        ])
        #expect(ContentScanner.scan(projectRoot: atRoot, siteID: siteID).posts.map(postRoute(for:)) == ["/work/noodle/"])

        let inFolder = try projectsSite(["src/pages/work/[slug]/index.astro": Self.entryPage])
        #expect(ContentScanner.scan(projectRoot: inFolder, siteID: siteID).posts.map(postRoute(for:))
            == ["/work/anglesite/", "/work/noodle/"])
    }

    @Test("an address that the site works out in code is unknown, not guessed", arguments: [
        "generateId: ({ entry }) => entry.replace(/^\\d+-/, '')", "generateId({ entry }) { return entry.slice(3); }", "generateId",
    ])
    func customIDs(option: String) throws {
        let root = try projectsSite([
            "src/content.config.ts": """
            export const collections = { projects: defineCollection({ loader: glob({ pattern: '*.md', base: 'src/content/projects', \(option) }) }) };
            """,
        ])
        let posts = ContentScanner.scan(projectRoot: root, siteID: siteID).posts
        #expect(posts.map(\.title) == ["Anglesite", "Noodle"])
        #expect(posts.compactMap(postAddress(for:)).isEmpty)
        // Selecting one shows the page that lists them.
        #expect(posts.map(postRoute(for:)) == ["/", "/"])
    }

    @Test("ids follow github-slugger", arguments: [
        ("हिन्दी", "हिन्दी"), ("cafe\u{301}", "cafe\u{301}"), ("a½²b", "ab"), ("Hello, World_1.2 – x", "hello-world_12--x"),
    ])
    func slugs(name: String, id: String) throws {
        let work = try #require(parse("export const collections = { work: defineCollection({}) };").collections.first)
        #expect(Array(work.entryID("src/content/work/\(name).md").unicodeScalars) == Array(id.unicodeScalars))
    }

    // MARK: Values over several lines

    @Test("editing a value over several lines replaces those lines and no others", arguments: [
        (">-\n  one\n  two\n\n  three", "one two\nthree"), ("|\n  one\n    two", "one\n  two\n"),
        ("one\n  two # 2 of 2", nil), ("\"one\n  two\"", "one two"), ("\n  one\n  two", "one two"),
        (">+2\n  one", nil), ("\n  nested: map", nil),
    ] as [(String, String?)])
    func multilineText(yaml: String, shown: String?) throws {
        let work = try #require(ContentTypeRegistry.site(siteDirectory: try projectsSite()).descriptor(id: "projects"))
        let before = "---\ntitle: A\n# note\ndescription: \(yaml)\n\n# next\ntags: [a]\n---\nBody\n"
        var values = TypedContentEditor.read(before, descriptor: work)
        #expect(TypedContentEditor.write(values, into: before, descriptor: work) == before)
        #expect(TypedContentEditor.lockedFields(in: before, descriptor: work) == (shown == nil ? ["description"] : []))
        if let shown { #expect(values["description"] == .text(shown)) }
        values["description"] = .text("new")
        #expect(TypedContentEditor.write(values, into: before, descriptor: work)
            == "---\ntitle: A\n# note\ndescription: \"new\"\n\n# next\ntags: [a]\n---\nBody\n")
    }

    @Test("a list over several lines is read whole, or locked", arguments: [
        ("[\n  \"a\",\n  b,\n]", ["a", "b"]), ("[a,\n  b]", ["a", "b"]), ("\n  - a\n  - b", ["a", "b"]), ("\n- a\n- b", ["a", "b"]),
        ("\n  - a\n  # why\n  - b", nil), ("\n  - a\n  - >-\n    b", nil), ("[a, # why\n  b]", nil), ("solo", nil),
    ] as [(String, [String]?)])
    func multilineList(yaml: String, items: [String]?) throws {
        let work = try #require(ContentTypeRegistry.site(siteDirectory: try projectsSite()).descriptor(id: "projects"))
        let before = "---\ntags: \(yaml)\ntitle: A\n---\nBody\n"
        var values = TypedContentEditor.read(before, descriptor: work)
        #expect(TypedContentEditor.lockedFields(in: before, descriptor: work) == (items == nil ? ["tags"] : []))
        if let items { #expect(values["tags"] == .list(items)) }
        values["title"] = .text("B")
        #expect(TypedContentEditor.write(values, into: before, descriptor: work)
            == before.replacingOccurrences(of: "title: A", with: "title: \"B\""))
        values["tags"] = .list(["c"])
        #expect(TypedContentEditor.write(values, into: before, descriptor: work)
            == "---\ntags:\n  - \"c\"\ntitle: \"B\"\n---\nBody\n")
    }

    @Test("a title over several lines shows, and Rename replaces all of it")
    func multilineTitle() throws {
        let source = "---\ntitle: >-\n  A long\n  title\ndate: 2026-01-01\n---\nBody\n"
        #expect(Frontmatter.parse(source)["title"] == .string("A long title"))
        #expect(Frontmatter.parse(source)["date"] == .string("2026-01-01"))
        #expect(PageTitleEditor.rewrite(contents: source, fileExtension: "md", newTitle: "Short")
            == .success("---\ntitle: \"Short\"\ndate: 2026-01-01\n---\nBody\n"))
        // An entry that has a name for its title keeps it in that field.
        #expect(PageTitleEditor.rewrite(contents: "---\nname: A\n---\n", fileExtension: "md", newTitle: "B")
            == .success("---\nname: \"B\"\n---\n"))
    }
}
