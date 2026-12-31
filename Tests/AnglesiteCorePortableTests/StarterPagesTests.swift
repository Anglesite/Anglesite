import Foundation
import Testing
@testable import AnglesiteCore

@Suite("The first pages of each kind of site")
struct StarterPagesTests {
    private static let template = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/Template", isDirectory: true)

    /// Every kind that has pages now. The app offers a kind only when it is here.
    private static let kinds: [SiteKind] = {
        let catalog = try! SiteKindCatalog.load(templateDirectory: template)
        return catalog.kinds.filter {
            (try? StarterPages.load(kind: $0.id, starter: $0.starter, templateDirectory: template)) ?? nil != nil
        }
    }()

    private func pages(_ kind: SiteKind) throws -> StarterPages {
        try #require(try StarterPages.load(
            kind: kind.id, starter: kind.starter, templateDirectory: Self.template, region: nil))
    }

    @Test("a starter's file has pages for each of its kinds, and for no other")
    func everyKind() throws {
        let catalog = try SiteKindCatalog.load(templateDirectory: Self.template)
        let folder = Self.template.appendingPathComponent("integrations/site-kinds/pages")
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            let starter = file.deletingPathExtension().lastPathComponent
            let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
            // A file that others start from has no kinds of its own.
            guard let kinds = json?["kinds"] as? [String: Any] else { continue }
            let names = Set(kinds.keys)
            #expect(names == Set(catalog.kinds.filter { $0.starter == starter }.map(\.id)), "\(starter)")
            for kind in names {
                #expect(throws: Never.self, "\(kind)") {
                    try StarterPages.load(kind: kind, starter: starter, templateDirectory: Self.template)
                }
            }
        }
    }

    @Test("each page has one h1 and its own address, and the menu is short", arguments: kinds)
    func shape(_ kind: SiteKind) throws {
        let starter = try pages(kind)
        #expect(starter.pages.first?.path == "/")
        #expect(Set(starter.pages.map(\.path)).count == starter.pages.count)
        // Only the blog is a page that the starter doesn't write.
        #expect(starter.pages.filter(\.sections.isEmpty).allSatisfy { $0.path == "/blog/" && $0.label != nil })
        #expect((3...6).contains(starter.pages.count), "\(starter.pages.count)")
        for page in starter.pages where !page.sections.isEmpty {
            let text = starter.render(page)
            #expect(text.components(separatedBy: "<h1>").count == 2, "\(page.id)")
            #expect(page.path.hasPrefix("/") && page.path.hasSuffix("/"))
            #expect(page.path == "/" || page.label != nil)
            #expect(page.note != nil, "\(page.id)")
            #expect(!text.contains("{") || text.contains("limit={") || text.contains("next={") || text.contains("<ContactForm"), "\(page.id)")
        }
    }

    /// An integration and a page set (``SitePageSets``) keep a page that is there already, so their
    /// own page would be missing.
    @Test("no page has the address of an integration's page or of a page that comes later", arguments: kinds)
    func otherAddresses(_ kind: SiteKind) throws {
        let taken = Set(IntegrationCatalog.all.flatMap(\.operations).compactMap { operation in
            if case .copyFile(_, let file, _) = operation { file.raw } else { nil }
        })
        #expect(taken.contains("src/pages/book.astro"))
        let starter = try pages(kind)
        let sets = Set(SitePageSets.all.map(\.name)).subtracting(starter.pageSets)
        #expect(sets.contains("resume"))
        for page in starter.pages where !page.sections.isEmpty {
            #expect(!sets.contains(page.path.trimmingCharacters(in: ["/"])), "\(page.path)")
            // Contact Form's own page only has the form, and the starter's form follows its settings.
            guard page.path != "/", page.path != "/contact/" else { continue }
            #expect(!taken.contains("src/pages\(page.path.dropLast()).astro"), "\(page.path)")
        }
    }

    @Test("a group starts with a sign-up form that its owner can change (#2946)")
    func signUpForm() throws {
        for kind in Self.kinds where kind.starter == "organization" {
            let site = FileManager.default.temporaryDirectory.appendingPathComponent("StarterPages-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: site) }
            let starter = try pages(kind)
            try starter.write(into: site, templateDirectory: Self.template)
            let form = try #require(try SiteFormsStore(sourceDirectory: site).load().first)
            #expect(form.id == "join")
            #expect(form.name == starter.pages.first { $0.id == "join" }?.label)
            #expect(form.fields.prefix(2).map(\.type) == [.text, .email])
            #expect(form.fields.allSatisfy { $0.isComplete && !$0.asksForPrivateDetails })
            #expect(Set(form.fields.map(\.id)).count == form.fields.count)
            let page = try String(contentsOf: site.appendingPathComponent("src/pages/join.astro"), encoding: .utf8)
            #expect(page.contains(#"<SiteForm form="join" />"#))
            #expect(!page.contains("ContactForm"))
            #expect(starter.hasForm)
            #expect(!starter.configValues.contains { $0.0 == "CONTACT_PROVIDER" })
        }
        #expect(try pages(#require(Self.kinds.first { $0.id == "campaign" })).forms.first?.fields[2].options.first == "Knock on doors")
        // Health sites keep the plain contact form.
        #expect(try pages(#require(Self.kinds.first { $0.id == "dentist" })).forms.isEmpty)
    }

    @Test("the form follows the site's Contact Form settings")
    func formSettings() throws {
        let kind = try #require(Self.kinds.first { $0.id == "restaurant" })
        let starter = try pages(kind)
        let page = try #require(starter.pages.first { $0.sections.contains { if case .form = $0 { true } else { false } } })
        let text = starter.render(page)
        #expect(text.contains(#"import { readConfig, asContactProvider } from "../../scripts/config";"#))
        #expect(text.contains(#"provider={asContactProvider(readConfig("CONTACT_PROVIDER"))}"#))
        #expect(text.contains(#"formEndpoint={readConfig("CONTACT_FORM_ENDPOINT")}"#))
        #expect(text.contains(#"email={readConfig("CONTACT_EMAIL")}"#))
        #expect(text.contains("buttonText="))
    }

    /// What nobody entered can't be on the site: a price, a phone number, a time, a street, a year.
    @Test("what visitors read states no fact that nobody entered", arguments: kinds)
    func noInventedFacts(_ kind: SiteKind) throws {
        let starter = try pages(kind)
        for page in starter.pages {
            let text = starter.render(page).replacingOccurrences(
                of: #"</?h\d>|(limit|next)=\{\d+\}"#, with: "", options: .regularExpression)
            #expect(text.range(of: #"\$|\d|@|\bAnytown\b|\baward|\bbest\b|\bsince\b"#, options: .regularExpression) == nil, "\(page.id): \(text)")
        }
    }

    @Test("each sample is a draft", arguments: kinds)
    func samplesAreDrafts(_ kind: SiteKind) throws {
        let site = FileManager.default.temporaryDirectory.appendingPathComponent("StarterPages-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: site) }
        let starter = try pages(kind)
        let written = try starter.write(into: site, templateDirectory: Self.template)
        let samples = written.filter { $0.hasPrefix("src/content/") }
        #expect(samples.count == starter.items.count + starter.events.count, "two samples with one name")
        for path in samples {
            let text = try String(contentsOf: site.appendingPathComponent(path), encoding: .utf8)
            #expect(text.contains("\ndraft: true\n---\n"), "\(path)")
        }
        // A form has the starter's own questions, or it is the contact form.
        #expect(starter.hasForm == (written.contains("src/components/ContactForm.astro") || written.contains("forms.json")))
    }

    @Test("a bakery's home page is plain markup that the owner can edit")
    func bakery() throws {
        let starter = try #require(try StarterPages.load(kind: "bakery", starter: "food", templateDirectory: Self.template))
        #expect(starter.render(starter.pages[0]) == """
            ---
            import BaseLayout from "../layouts/BaseLayout.astro";
            import ItemList from "../components/ItemList.astro";
            import OwnerNote from "../components/OwnerNote.astro";
            import VisitDetails from "../components/VisitDetails.astro";
            // anglesite:imports — integration component imports are injected here on setup
            ---

            <BaseLayout title="Fresh from the oven" description="Bread, cakes, and a reason to come back tomorrow.">
              <section class="hero">
                <div class="hero-text">
                  <h1>Fresh from the oven</h1>
                  <p>Bread, cakes, and a reason to come back tomorrow.</p>
                  <p class="actions"><a class="button" href="/menu/">Read the menu</a> <a href="/visit/">Hours and Directions</a></p>
                  <!-- anglesite:hero-cta -->
                </div>
              </section>
              <ItemList heading="From the menu" limit={3} empty="The menu is on its way." />
              <section class="section" data-section="hours">
                <h2>Hours and address</h2>
                <VisitDetails />
              </section>
              <OwnerNote note="index" />
            </BaseLayout>

            """)
        #expect(starter.pages.compactMap(\.label) == ["Menu", "Hours and Directions", "Order Ahead", "About"])
    }

    @Test("a sample event is in the owner's own day, some days from now")
    func eventTimes() throws {
        let site = FileManager.default.temporaryDirectory.appendingPathComponent("StarterPages-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: site) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let truck = try #require(try StarterPages.load(kind: "food-truck", starter: "food", templateDirectory: Self.template))
        try truck.write(
            into: site, templateDirectory: Self.template, date: Date(timeIntervalSince1970: 1_798_434_000), calendar: calendar)
        let text = try String(contentsOf: site.appendingPathComponent("src/content/events/lunch-at-library-square.md"), encoding: .utf8)
        #expect(text.contains("start: 2027-01-05T19:00:00Z\nend: 2027-01-05T22:00:00Z\n"), "\(text)")
    }

    @Test("the owner's own headline and words win on the home page, and nowhere else")
    func ownWords() throws {
        let site = FileManager.default.temporaryDirectory.appendingPathComponent("StarterPages-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: site) }
        let bakery = try #require(try StarterPages.load(kind: "bakery", starter: "food", templateDirectory: Self.template))
        let written = try bakery.write(
            into: site, templateDirectory: Self.template, headline: "Rye & \"friends\"", blurb: " We bake {rye}. ")
        let home = try String(contentsOf: site.appendingPathComponent("src/pages/index.astro"), encoding: .utf8)
        // Astro gives a component the characters between the quotes as they are, and escapes them itself.
        #expect(home.contains(#"<BaseLayout title='Rye & "friends"' description="We bake {rye}.">"#))
        #expect(ContentScaffold.componentProp("title", #"The baker's "rye" / day"#) == #"title={"The baker's \"rye\" / day"}"#)
        #expect(home.contains("<h1>Rye &amp; \"friends\"</h1>\n      <p>We bake &#123;rye&#125;.</p>"))
        // The menu page is the list of items, so the site gets no other list.
        #expect(bakery.pageSets == ["items"])
        #expect(!written.contains { $0.hasPrefix("src/pages/items/") })
        #expect(bakery.configValues.map(\.0) == ["SITE_KIND", "CONTACT_PROVIDER"])
        var config = "PAGE_SETS=blog\n"
        SitePageSets.markAdded(["items", "blog"], in: &config)
        #expect(config == "PAGE_SETS=blog,items\n")
    }

    /// The pages of a made-up kind, `kind`, from a template that has only them and the blog's list.
    private func madeUp(_ kind: String, region: String? = nil, _ body: (StarterPages, URL) throws -> Void) throws {
        let template = FileManager.default.temporaryDirectory.appendingPathComponent("StarterPages-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: template) }
        let blog = "src/pages/blog/index.astro"
        for folder in ["integrations/site-kinds/pages", "src/pages/blog"] {
            try FileManager.default.createDirectory(
                at: template.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try FileManager.default.copyItem(
            at: Self.template.appendingPathComponent(blog), to: template.appendingPathComponent(blog))
        try #"{"kinds": {"kind": \#(kind)}}"#.write(
            to: template.appendingPathComponent("integrations/site-kinds/pages/starter.json"), atomically: true, encoding: .utf8)
        let pages = try StarterPages.load(kind: "kind", starter: "starter", templateDirectory: template, region: region)
        try body(#require(pages), template)
    }

    @Test("what to do in an emergency has the number of the owner's country, or none", arguments: [
        ("US", "911"), ("gb", "999"), ("DE", "112"),
        // Japan has one number for the police and another for fire.
        ("JP", "the emergency number"), (nil, "the emergency number"),
    ])
    func emergency(_ region: String?, _ number: String) throws {
        let kind = #"""
            {"words": {"safety": "Go outside and call {emergency}."}, "pages": [{"id": "home", "path": "/", "title": "Home",
             "description": "", "sections": [{"type": "text", "heading": "First, stay safe", "text": ["{safety}"]}]}]}
            """#
        try madeUp(kind, region: region) { starter, _ in
            #expect(starter.render(starter.pages[0]).contains("Go outside and call \(number)."))
        }
    }

    @Test("each photo has its file, its size, an alternative text and a free license")
    func pictures() throws {
        let folder = Self.template.appendingPathComponent("integrations/site-kinds/pictures")
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".avif") }
        let withPicture = try Self.kinds.filter { try pages($0).picture != nil }
        #expect(Set(files) == Set(withPicture.map { "\($0.id).avif" }))
        for kind in withPicture {
            let picture = try #require(try pages(kind).picture)
            #expect(!picture.alt.isEmpty && !picture.title.isEmpty && !picture.author.isEmpty, "\(kind.id)")
            #expect(picture.source.hasPrefix("https://"), "\(kind.id)")
            // Many titles end with a ten-digit photo id. The publish check would take it for a phone
            // number, so the titles are without it, and the addresses have its first digit as `%37`.
            #expect(PublicPhoneNumbers.numbers(in: "\(picture.title) \(picture.author) \(picture.source)").isEmpty, "\(kind.id)")
            let path = switch picture.license {
            case "Public domain": ""
            case "CC0": "publicdomain/zero/"
            case let license where license.hasPrefix("CC BY-SA "): "licenses/by-sa/"
            case let license where license.hasPrefix("CC BY "): "licenses/by/"
            default: "no free license"
            }
            #expect(path.isEmpty ? picture.licenseURL == nil : picture.licenseURL?.hasPrefix("https://creativecommons.org/\(path)") == true, "\(kind.id)")
        }
    }

    @Test("a photo of a real place asks the owner for one of their own, and its text names no place")
    func realPlaces() throws {
        let kind = try #require(Self.kinds.first { $0.id == "city" })
        let starter = try pages(kind)
        for withPicture in [true, false] {
            let site = FileManager.default.temporaryDirectory.appendingPathComponent("StarterPages-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: site) }
            _ = try starter.write(into: site, templateDirectory: Self.template, withPicture: withPicture)
            let note = try String(contentsOf: site.appendingPathComponent("src/owner-notes/index.md"), encoding: .utf8)
            #expect(note.contains("It shows San Jose City Hall.") == withPicture)
            let home = try String(contentsOf: site.appendingPathComponent("src/pages/index.astro"), encoding: .utf8)
            #expect(!home.contains("San Jose"))
        }
        for (kind, picture) in try StarterPages.pictures(templateDirectory: Self.template) where picture.shows != nil {
            #expect(picture.alt.range(of: "San|Santa|Mountain View|Sacramento|Berkeley|Palo Alto|Oakland|California|Mendocino", options: .regularExpression) == nil, "\(kind)")
        }
    }

    @Test("the app's credits have each photo, with its author and links")
    func photoCredits() throws {
        let credits = try StarterPhotoCredit.load(templateDirectory: Self.template)
        #expect(Set(credits.map(\.id)) == Set(try StarterPages.pictures(templateDirectory: Self.template).keys))
        #expect(credits.count > 90)
        for credit in credits {
            #expect(!credit.title.isEmpty && !credit.author.isEmpty, "\(credit.id)")
            #expect(credit.source?.scheme == "https", "\(credit.id)")
            #expect((credit.licenseURL == nil) == (credit.license == "Public domain"), "\(credit.id)")
        }
    }

    @Test("REUSE.toml has each photo under the license that its credit names")
    func pictureLicenses() throws {
        let reuse = try String(contentsOf: Self.template.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("REUSE.toml"), encoding: .utf8)
        var listed: [String: String] = [:]
        for block in reuse.components(separatedBy: "[[annotations]]") {
            guard let license = block.firstMatch(of: /SPDX-License-Identifier = "([^"]+)"/)?.1 else { continue }
            for file in block.matches(of: /site-kinds\/pictures\/([a-z0-9-]+)\.avif/) { listed[String(file.1)] = String(license) }
        }
        var credited: [String: String] = [:]
        for kind in Self.kinds {
            guard let license = try pages(kind).picture?.license else { continue }
            credited[kind.id] = switch license {
            case "CC0": "CC0-1.0"
            case "Public domain": "LicenseRef-Public-Domain"
            default: license.replacingOccurrences(of: " ", with: "-")
            }
        }
        #expect(listed == credited)
    }

    @Test("the home page has the kind's photo with its credit, or the owner's own picture")
    func homePicture() throws {
        let bakery = try #require(try StarterPages.load(kind: "bakery", starter: "food", templateDirectory: Self.template))
        let own = FileManager.default.temporaryDirectory.appendingPathComponent("StarterPages-\(UUID().uuidString)")
        let site = FileManager.default.temporaryDirectory.appendingPathComponent("StarterPages-\(UUID().uuidString)")
        defer { for folder in [own, site] { try? FileManager.default.removeItem(at: folder) } }
        let written = try bakery.write(into: site, templateDirectory: Self.template)
        #expect(written.filter { $0.hasPrefix("public/") } == ["public/images/bakery.avif"])
        #expect(written.contains("src/data/picture-credits.json") && written.contains("src/components/PictureCredits.astro"))
        let home = try String(contentsOf: site.appendingPathComponent("src/pages/index.astro"), encoding: .utf8)
        #expect(home.contains(#"<img src="/images/bakery.avif" alt=""#) && home.contains("<PictureCredits />"))

        #expect(try !bakery.write(into: own, templateDirectory: Self.template, withPicture: false).contains { $0.contains("icture") })
    }

    @Test("the blog has the name that the starter gives it, in the menu and on the page")
    func blogName() throws {
        let site = FileManager.default.temporaryDirectory.appendingPathComponent("StarterPages-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: site) }
        let kind = #"{"pages": [{"id": "news", "path": "/blog/", "label": "Outages", "title": "", "description": "", "sections": []}]}"#
        try madeUp(kind) { starter, template in _ = try starter.write(into: site, templateDirectory: template) }
        let blog = try String(contentsOf: site.appendingPathComponent("src/pages/blog/index.astro"), encoding: .utf8)
        #expect(blog.contains(#"title="Outages""#) && blog.contains("<h1>Outages</h1>") && !blog.contains("first post"))
        let menu = try String(contentsOf: site.appendingPathComponent("src/data/first-links.json"), encoding: .utf8)
        #expect(menu == """
            [
              { "path": "/blog/", "label": "Outages" },
              { "path": "/timeline/", "label": "Timeline" }
            ]

            """)
    }

    @Test("the blank site's own pages go, also the one at an address that the starter doesn't have")
    func blankPagesGo() throws {
        let site = FileManager.default.temporaryDirectory.appendingPathComponent("StarterPages-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: site) }
        for name in ["index.astro", "about.md", "indiemark.astro", "404.astro"] {
            let file = site.appendingPathComponent("src/pages/\(name)")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "blank".write(to: file, atomically: true, encoding: .utf8)
        }
        let bar = try #require(try StarterPages.load(kind: "bar", starter: "food", templateDirectory: Self.template))
        let own = bar.pages.filter { !$0.sections.isEmpty }.map { $0.path == "/" ? "index.astro" : "\($0.path.dropFirst().dropLast()).astro" }
        try bar.write(into: site, templateDirectory: Self.template)
        let pages = try FileManager.default.contentsOfDirectory(atPath: site.appendingPathComponent("src/pages").path).sorted()
        #expect(pages == (own + ["404.astro"]).sorted())
        let about = try? String(contentsOf: site.appendingPathComponent("src/pages/about.astro"), encoding: .utf8)
        #expect(about != "blank")
        // The blog and the timeline have their links from the day that the owner writes something.
        let menu = try String(contentsOf: site.appendingPathComponent("src/data/first-links.json"), encoding: .utf8)
        #expect(menu.hasSuffix("""
              { "path": "/blog/", "label": "Blog", "needs": "blog" },
              { "path": "/timeline/", "label": "Timeline" }
            ]

            """))
    }

    @Test("each note that stays is on a page")
    func notesOnPages() throws {
        let site = FileManager.default.temporaryDirectory.appendingPathComponent("StarterPages-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: site) }
        try FileManager.default.createDirectory(at: site.appendingPathComponent("src/pages"), withIntermediateDirectories: true)
        for path in ["src/owner-notes", "src/pages/index.astro", "src/pages/about.astro", "src/pages/indiemark.astro", "src/pages/blog"] {
            try FileManager.default.copyItem(
                at: Self.template.appendingPathComponent(path), to: site.appendingPathComponent(path))
        }
        let bakery = try #require(try StarterPages.load(kind: "bakery", starter: "food", templateDirectory: Self.template))
        try bakery.write(into: site, templateDirectory: Self.template)
        let pages = site.appendingPathComponent("src/pages")
        let texts = (FileManager.default.enumerator(atPath: pages.path)?.compactMap { $0 as? String } ?? [])
            .filter { $0.hasSuffix(".astro") }
            .compactMap { try? String(contentsOf: pages.appendingPathComponent($0), encoding: .utf8) }
        let notes = try FileManager.default.contentsOfDirectory(atPath: site.appendingPathComponent("src/owner-notes").path)
        #expect(!notes.isEmpty)
        for note in notes {
            #expect(texts.contains { $0.contains("note=\"\(note.dropLast(3))\"") }, "\(note)")
        }
    }

    @Test("a write that fails leaves the blank site as it was")
    func failedWrite() throws {
        let site = FileManager.default.temporaryDirectory.appendingPathComponent("StarterPages-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: site) }
        for path in ["src/pages/index.astro", "src/pages/about.astro", "src/owner-notes/home.md"] {
            let file = site.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "blank".write(to: file, atomically: true, encoding: .utf8)
        }
        // A file where the folder of the samples has to be.
        try "in the way".write(to: site.appendingPathComponent("src/content"), atomically: true, encoding: .utf8)
        let bakery = try #require(try StarterPages.load(kind: "bakery", starter: "food", templateDirectory: Self.template))
        #expect(throws: (any Error).self) { try bakery.write(into: site, templateDirectory: Self.template) }
        // Windows gives a file in a folder with a backslash.
        let files = FileManager.default.enumerator(atPath: site.path)?.compactMap { $0 as? String }
            .map { $0.replacingOccurrences(of: "\\", with: "/") }
            .filter { ["astro", "md", "json", "avif"].contains(($0 as NSString).pathExtension) } ?? []
        #expect(files.sorted() == ["src/owner-notes/home.md", "src/pages/about.astro", "src/pages/index.astro"])
        for file in files {
            #expect(try String(contentsOf: site.appendingPathComponent(file), encoding: .utf8) == "blank", "\(file)")
        }
    }

    @Test("a kind that has no pages yet gets none")
    func unknownKind() throws {
        #expect(try StarterPages.load(kind: "nothing", starter: "food", templateDirectory: Self.template) == nil)
        #expect(try StarterPages.load(kind: "nothing", starter: "nothing", templateDirectory: Self.template) == nil)
    }
}
