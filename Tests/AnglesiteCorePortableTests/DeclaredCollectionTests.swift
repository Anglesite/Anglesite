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
        ("myLoader({ url })", "src/content/work", ["a.md", "a.mdoc"], ["a.json"]),
    ])
    func loaderFolder(loader: String, directory: String, entries: [String], others: [String]) throws {
        let work = try #require(parse("""
        export const collections = { work: defineCollection({ loader: \(loader) }) };
        """).collections.first)
        #expect(work.directory == directory)
        for entry in entries { #expect(work.contains("\(directory)/\(entry)"), "\(entry)") }
        for other in others { #expect(!work.contains("\(directory)/\(other)"), "\(other)") }
        #expect(!work.contains("elsewhere/a.md"))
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
        #expect(posts.map(\.id) == ["site-1:post:anglesite", "site-1:post:noodle"])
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
            "site-1:post:hello", "site-1:post:work/hello", "site-1:post:first-job", "site-1:post:second",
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
        #expect(ContentTypeRegistry.site(siteDirectory: root) == ContentTypeRegistry())
        // Every built-in collection type is still offered, in the same order.
        #expect(ContentTypeRegistry.newEntryTypes(siteDirectory: root).map(\.id)
            == ContentTypeRegistry().collectionBackedTypeIDs)
        let posts = ContentScanner.scan(projectRoot: root, siteID: siteID).posts
        #expect(posts.map(\.id) == ["site-1:post:welcome", "site-1:post:one"])
        #expect(posts.map(postRoute(for:)) == ["/blog/welcome/", "/notes/one/"])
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
        #expect(result == .created(filePath: "src/content/projects/my-new-thing.md", identifier: "my-new-thing"))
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
        #expect(result == .created(filePath: "src/content/projects/named.md", identifier: "named"))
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
        #expect(result == .created(filePath: "content/blog/two.mdx", identifier: "two"))
        #expect(try text("content/blog/two.mdx", in: root).contains("draft: true"))

        let published = await operations(root).publish(
            siteID: siteID, relativePath: "content/blog/two.mdx", collection: "blog")
        #expect(published == .created(filePath: "content/blog/two.mdx", identifier: "two"))
        #expect(try text("content/blog/two.mdx", in: root).contains("draft: false"))
    }

    @Test("a copy stays beside the original")
    func duplicates() async throws {
        let root = try projectsSite(["src/content/projects/2026/deep.md": "---\ntitle: Deep\ndate: 2026-01-01\nschema: {}\n---\n"])
        let result = await operations(root).duplicatePost(
            siteID: siteID, relativePath: "src/content/projects/2026/deep.md", collection: "projects", title: "Deep")
        #expect(result == .created(filePath: "src/content/projects/2026/deep-copy.md", identifier: "2026/deep-copy"))
    }
}
