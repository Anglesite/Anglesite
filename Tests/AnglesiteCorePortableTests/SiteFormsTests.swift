import Foundation
import Testing
import AnglesiteTestSupport
@testable import AnglesiteCore

@Suite("The owner's forms (#2946)")
@MainActor
struct SiteFormsTests {
    private static let template = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/Template", isDirectory: true)

    private static let volunteer = SiteForm(
        id: "volunteer", name: "Volunteer sign-up", button: "Sign me up", thanks: "See you soon.",
        fields: [
            .init(id: "q-1", type: .email, label: "Your email", hint: "Only for this.", required: true),
            .init(id: "q-2", type: .choices, label: "How do you want to help?", options: ["Beds", "Plant sale"]),
        ])

    /// A site package with a `Source/` and a `Config/`.
    private final class Site {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("site-forms-\(UUID().uuidString)", isDirectory: true)
        var source: URL { root.appendingPathComponent("Source", isDirectory: true) }
        var config: URL { root.appendingPathComponent("Config", isDirectory: true) }

        init(contactForm: String? = nil, settings: String = "") throws {
            for folder in [source, config] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
            try write(settings, ".site-config")
            if let contactForm { try write(contactForm, SiteFormsStore.contactFormPath) }
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        func write(_ text: String, _ path: String) throws {
            let url = source.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }

        func read(_ path: String) -> String? { try? String(contentsOf: source.appendingPathComponent(path), encoding: .utf8) }
        var forms: [SiteForm] { (try? SiteFormsStore(sourceDirectory: source).load()) ?? [] }
    }

    /// What was committed.
    private actor Commits {
        private(set) var paths: [[String]] = []
        func add(_ new: [String]) { paths.append(new) }
    }

    /// A model that shows `site`. It saves only when a test asks for it.
    private static func model(
        _ site: Site, access: InboxCaptureAccess = .allowed, commits: Commits = Commits()
    ) async -> SiteFormsModel {
        let model = SiteFormsModel(
            checkAccess: { access }, checkTurnstileAccess: { access }, pause: { throw CancellationError() },
            commit: { _, paths, _ in await commits.add(paths); return "sha" })
        model.configure(sourceDirectory: site.source, configDirectory: site.config)
        await model.load()
        return model
    }

    private static func shippedContactForm() throws -> String {
        try String(contentsOf: template.appendingPathComponent("integrations/components/ContactForm.astro"), encoding: .utf8)
    }

    // MARK: - The file

    @Test("the file has the words that the page and the Worker read, and nothing that a field doesn't have")
    func fileFormat() throws {
        let site = try Site()
        #expect(try SiteFormsStore(sourceDirectory: site.source).save([Self.volunteer]) == ["forms.json"])
        #expect(site.read("forms.json") == """
            [
              {
                "button" : "Sign me up",
                "fields" : [
                  {
                    "hint" : "Only for this.",
                    "id" : "q-1",
                    "label" : "Your email",
                    "required" : true,
                    "type" : "email"
                  },
                  {
                    "id" : "q-2",
                    "label" : "How do you want to help?",
                    "options" : [
                      "Beds",
                      "Plant sale"
                    ],
                    "type" : "choices"
                  }
                ],
                "id" : "volunteer",
                "name" : "Volunteer sign-up",
                "thanks" : "See you soon."
              }
            ]
            """)
        #expect(site.forms == [Self.volunteer])
    }

    @Test("the kinds of field are the ones that the site knows")
    func fieldTypes() throws {
        let source = try String(contentsOf: Self.template.appendingPathComponent("src/lib/form-fields.ts"), encoding: .utf8)
        let words = SiteForm.FieldType.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ", ")
        #expect(source.contains("FIELD_TYPES = [\(words)]"))
    }

    @Test("a file that a person changed gets the usual values, and one that can't be read is never written")
    func changedByHand() async throws {
        let site = try Site()
        try site.write(#"[{"id": "a", "fields": [{"id": "x", "type": "text", "label": "Name"}]}]"#, "forms.json")
        #expect(site.forms.first?.name == "a")
        #expect(site.forms.first?.button == "Send")

        let later = #"[{"id": "a", "fields": [{"id": "x", "type": "color", "label": "Color"}]}]"#
        try site.write(later, "forms.json")
        let model = await Self.model(site)
        #expect(model.loadFailure != nil)
        #expect(model.addForm(named: "New", fields: []) == nil)
        await model.flush()
        #expect(site.read("forms.json") == later)
    }

    @Test("a form's id comes from its name and is its own", arguments: [
        ("Volunteer sign-up", "volunteer-sign-up-2"), ("Café Été", "cafe-ete"), ("予約", "form"), ("Contact", "contact-2"),
    ])
    func formID(name: String, id: String) {
        #expect(SiteForm.newID(for: name, taken: ["volunteer-sign-up", "contact"]) == id)
        #expect(id.wholeMatch(of: /[a-z0-9][a-z0-9-]{0,49}/) != nil)
        #expect(SiteForm.newID(for: String(repeating: "long ", count: 40), taken: []).count <= 40)
        #expect(SiteForm.Field.newID().wholeMatch(of: /[a-z0-9][a-z0-9-]{0,49}/) != nil)
    }

    @Test("a question for private details gets a warning", arguments: [
        ("Your password", true), ("Driver's license", true), ("Do you have allergies?", true), ("Your SSN", true),
        ("Your name", false), ("Which lesson do you want?", false), ("How do you want to help?", false),
    ])
    func privateDetails(question: String, isPrivate: Bool) {
        #expect(SiteForm.Field(type: .text, label: question).asksForPrivateDetails == isPrivate)
    }

    // MARK: - The contact form

    @Test("the template's contact form is one that the app can change")
    func contactFormIsKnown() throws {
        let site = try Site(contactForm: Self.shippedContactForm(), settings: "CONTACT_BUTTON_TEXT=Say Hello\n")
        #expect(SiteFormsStore(sourceDirectory: site.source).unchangedContactForm() == .contact(button: "Say Hello"))
    }

    @Test("a contact form that the owner edited in code, or that goes to another service, isn't offered")
    func otherContactForms() throws {
        let shipped = try Self.shippedContactForm()
        for site in try [
            Site(), Site(contactForm: shipped + "\n"), Site(contactForm: shipped, settings: "CONTACT_PROVIDER=formspree\n"),
            Site(contactForm: shipped, settings: "CONTACT_FORM_ENDPOINT=https://formspree.io/f/x\n"),
        ] {
            #expect(SiteFormsStore(sourceDirectory: site.source).unchangedContactForm() == nil)
        }
    }

    @Test("the contact form changes in the site only when the owner changes it")
    func editContactForm() async throws {
        let site = try Site(contactForm: Self.shippedContactForm())
        let commits = Commits()
        let model = await Self.model(site, commits: commits)
        #expect(model.forms.map(\.id) == ["contact"])
        #expect(!model.canDelete(model.forms[0]))

        model.addForm(named: "Volunteer", fields: [.init(type: .text, label: "Your name")])
        await model.flush()
        #expect(site.forms.map(\.id) == ["volunteer"])
        #expect(site.read(SiteFormsStore.contactFormPath) == (try Self.shippedContactForm()))

        model.selectedFormID = "contact"
        model.editForm { $0.button = "Say hello" }
        await model.flush()
        #expect(site.forms.map(\.id) == ["contact", "volunteer"])
        #expect(site.read(SiteFormsStore.contactFormPath) == SiteFormsStore.contactForm)

        // Now it is in the file for good, also with the words that it had before.
        model.editForm { $0.button = "Send Message" }
        await model.flush()
        #expect(site.forms.map(\.id) == ["contact", "volunteer"])
        let again = await Self.model(site)
        #expect(again.forms.map(\.id) == ["contact", "volunteer"])
        await SettingsCommitter.settled(in: site.source)
        #expect(await commits.paths == [["forms.json"], ["forms.json", SiteFormsStore.contactFormPath], ["forms.json"]])
    }

    // MARK: - Changes

    @Test("fields keep their id when they move or change, and the one beside a deleted one is selected")
    func editFields() async throws {
        let site = try Site()
        _ = try SiteFormsStore(sourceDirectory: site.source).save([Self.volunteer])
        let model = await Self.model(site)
        #expect(model.selectedFieldID == "q-1")
        #expect(!model.canMoveSelectedField(by: -1))
        model.moveSelectedField(by: 1)
        #expect(model.selectedForm?.fields.map(\.id) == ["q-2", "q-1"])
        model.moveFields(from: [1], to: 0)
        #expect(model.selectedForm?.fields.map(\.id) == ["q-1", "q-2"])
        model.moveFields(from: [0], to: 2)
        #expect(model.selectedForm?.fields.map(\.id) == ["q-2", "q-1"])

        model.editField { $0.label = "Email" }
        model.addField(.init(id: "q-3", type: .checkbox, label: "I agree."))
        #expect(model.selectedFieldID == "q-3")
        model.deleteSelectedField()
        #expect(model.selectedFieldID == "q-1")
        await model.flush()
        #expect(site.forms.first?.fields.map(\.label) == ["How do you want to help?", "Email"])
    }

    @Test("a deleted form leaves the file, and the next one is shown")
    func deleteForm() async throws {
        let site = try Site()
        var other = SiteForm(id: "other", name: "Other", fields: [])
        #expect(!other.isComplete)
        other.fields = [.init(type: .choice, label: "Which?", options: ["", " "])]
        #expect(!other.isComplete)
        _ = try SiteFormsStore(sourceDirectory: site.source).save([Self.volunteer, other])
        let model = await Self.model(site)
        model.delete(Self.volunteer)
        #expect(model.selectedFormID == "other")
        await model.flush()
        #expect(site.forms.map(\.id) == ["other"])
    }

    @Test("a change that can't be written says so, and the next try writes it")
    func saveFails() async throws {
        let site = try Site()
        let model = await Self.model(site)
        // A folder where the file has to be.
        let file = site.source.appendingPathComponent("forms.json")
        model.addForm(named: "Volunteer", fields: [.init(type: .text, label: "Your name")])
        try FileManager.default.createDirectory(at: file.appendingPathComponent("x"), withIntermediateDirectories: true)
        await model.flush()
        #expect(model.saveFailure != nil)
        try FileManager.default.removeItem(at: file)
        await model.flush()
        #expect(model.saveFailure == nil)
        #expect(site.forms.map(\.name) == ["Volunteer"])
    }

    @Test("a change to one site isn't lost when the window shows another")
    func otherSite() async throws {
        let first = try Site(), second = try Site()
        let model = await Self.model(first)
        model.addForm(named: "First", fields: [.init(type: .text, label: "Your name")])
        model.configure(sourceDirectory: second.source, configDirectory: second.config)
        #expect(model.forms.isEmpty)
        await model.flush()
        #expect(first.forms.map(\.name) == ["First"])
        #expect(second.read("forms.json") == nil)
    }

    // MARK: - Messages

    @Test("a sign-in that can't store messages leaves Inbox Capture off", arguments: [
        (InboxCaptureAccess.allowed, true), (.notSignedIn, true), (.unknown, true), (.notAllowed, false),
    ])
    func startReceiving(access: InboxCaptureAccess, isOn: Bool) async throws {
        let site = try Site()
        let model = await Self.model(site, access: access)
        await model.refresh(settings: nil)
        #expect(model.isAvailable)
        #expect(!model.isReceiving)
        await model.startReceiving()
        #expect(model.isReceiving == isOn)
        #expect(model.access == access)
        let settings = try await SiteConfigStore(configDirectory: site.config).load()
        #expect((settings.inboxCaptureEnabled ?? false) == isOn)
    }

    @Test("the check for robots is off at first, and turning it on asks about the sign-in")
    func turnstile() async throws {
        let site = try Site()
        let model = await Self.model(site, access: .notAllowed)
        model.addForm(named: "Volunteer", fields: [.init(type: .text, label: "Your name")])
        await model.flush()
        #expect(site.read("forms.json")?.contains("turnstile") == false)
        #expect(model.turnstileAccess == nil)

        await model.setTurnstile(true)
        await model.flush()
        #expect(site.forms.map(\.turnstile) == [true])
        #expect(model.turnstileAccess == .notAllowed)
        #expect(!model.hasTurnstileWidget)

        // A publish wrote the key.
        try site.write("TURNSTILE_SITE_KEY=0x4AAA\n", ".site-config")
        await model.load()
        #expect(model.hasTurnstileWidget)
    }

    // MARK: - On a page

    @Test("a page for a form shows it")
    func page() {
        let page = ContentScaffold.renderPage(
            title: "Volunteer sign-up", layoutImport: ContentScaffold.layoutImport(normalizedRoute: "/help/volunteer"),
            template: .form(Self.volunteer))
        #expect(page == """
            ---
            import BaseLayout from "../../layouts/BaseLayout.astro";
            import SiteForm from "../../components/SiteForm.astro";
            ---

            <BaseLayout title="Volunteer sign-up" description="Volunteer sign-up.">
              <h1>Volunteer sign-up</h1>
              <SiteForm form="volunteer" />
            </BaseLayout>

            """)
        #expect(!ContentScaffold.PageTemplate.builtIns.contains(.form(Self.volunteer)))
    }

    @Test("the blocks have one for each form that the site can show")
    func blocks() throws {
        let manifest = try BlockManifest.load(siteDirectory: Self.template)
        let paragraph = WYSIWYGSlashMenuItem(id: "p", title: "Paragraph", symbolName: "p", block: .init(kind: .text, componentName: "p"))
        func entries(_ forms: [SiteForm]) -> [WYSIWYGBlockPaletteEntry] {
            WYSIWYGBlockPalette.entries(text: [paragraph], image: paragraph, manifest: manifest, forms: forms)
                .filter { $0.componentName == WYSIWYGBlockPalette.formComponent }
        }
        #expect(entries([]).isEmpty)
        let found = entries([Self.volunteer, .contact(), .init(id: "empty", name: "Empty", fields: [])])
        #expect(found.map(\.displayName) == ["Volunteer sign-up", "Contact"])
        #expect(found.first?.props.first?.enumOptions == ["volunteer", "contact"])

        let block = try #require(found.first?.item.block)
        let json = try String(decoding: JSONEncoder().encode(block), as: UTF8.self)
        #expect(json.contains(#""props":{"form":"volunteer"}"#))
        let page = BlockModel(path: "src/pages/a.astro", version: "1", rootIds: [], blocks: [:])
        guard case .insertBlock(_, _, _, _, let content) = page.inserting(block, at: page.placeForNewBlock(after: nil)) else {
            Issue.record("not an insert")
            return
        }
        #expect(content.props == ["form": .string("volunteer")])
        #expect(content.manifestName == "Form")
    }
}
