// Tests/AnglesiteCoreTests/IntegrationScaffolderTests.swift
import Testing
import Foundation
@testable import AnglesiteCore

@Suite struct IntegrationScaffolderTests {
    func makeSource(withLayout: Bool = false) -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("apply-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: root.appendingPathComponent("src/layouts"), withIntermediateDirectories: true)
        if withLayout {
            try! "<body>\n<slot/>\n<!-- anglesite:body-end -->\n</body>\n"
                .write(to: root.appendingPathComponent("src/layouts/BaseLayout.astro"), atomically: true, encoding: .utf8)
        }
        return root
    }
    func collect(_ stream: AsyncStream<IntegrationScaffolder.SetupStep>) async -> [IntegrationScaffolder.SetupStep] {
        var out: [IntegrationScaffolder.SetupStep] = []
        for await s in stream { out.append(s) }
        return out
    }

    @Test func appliesCreateFileAndConfig() async {
        let src = makeSource()
        let plan = OperationPlan(integrationID: .donations, steps: [
            .createFile(relativePath: "src/components/DonationButton.astro", contents: "BTN"),
            .upsertConfig([ConfigKV(key: "DONATIONS_PROVIDER", value: "stripe")]),
            .addCSP(["js.stripe.com"]),
        ], warnings: [])
        let steps = await collect(IntegrationScaffolder().apply(plan, in: src))
        #expect(steps.contains(.done(integrationID: "donations")))
        #expect(try! String(contentsOf: src.appendingPathComponent("src/components/DonationButton.astro"), encoding: .utf8) == "BTN")
        let cfg = try! String(contentsOf: src.appendingPathComponent(".site-config"), encoding: .utf8)
        #expect(cfg.contains("DONATIONS_PROVIDER=stripe"))
        #expect(cfg.contains("SCRIPT_ALLOW=js.stripe.com"))
    }

    /// The form shipped before the site's own Worker was a choice. With it left in place, a site that
    /// moves from Formspree would show a form that goes nowhere.
    @Test func replacesTheOldContactFormUnlessTheOwnerEditedIt() async throws {
        let old = #"""
            ---
            interface Props {
              provider?: "formspree" | "mailto";
              formEndpoint?: string;
              email?: string;
              buttonText?: string;
            }
            const {
              provider = "formspree",
              formEndpoint = "",
              email = "",
              buttonText = "Send Message",
            } = Astro.props;
            ---
            {provider === "mailto" ? (
              <a href={`mailto:${email}`} class="contact-form contact-form--mailto">
                {buttonText}
              </a>
            ) : (
              <form action={formEndpoint} method="POST" class="contact-form contact-form--formspree">
                <label for="contact-name">Name</label>
                <input id="contact-name" type="text" name="name" required />
                <label for="contact-email">Email</label>
                <input id="contact-email" type="email" name="email" required />
                <label for="contact-message">Message</label>
                <textarea id="contact-message" name="message" required></textarea>
                <button type="submit">{buttonText}</button>
              </form>
            )}

            """#
        let path = "src/components/ContactForm.astro"
        let plan = OperationPlan(
            integrationID: .contact, steps: [.createFile(relativePath: path, contents: "NEW")], warnings: [])
        for (existing, expected) in [(old, "NEW"), (old + "<!-- mine -->", old + "<!-- mine -->")] {
            let src = makeSource()
            defer { try? FileManager.default.removeItem(at: src) }
            let url = src.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try existing.write(to: url, atomically: true, encoding: .utf8)
            _ = await collect(IntegrationScaffolder().apply(plan, in: src))
            #expect(try String(contentsOf: url, encoding: .utf8) == expected)
        }
    }

    @Test func injectAnchorIsIdempotent() async {
        let src = makeSource(withLayout: true)
        let plan = OperationPlan(integrationID: .booking, steps: [
            .injectAnchor(relativeFile: "src/layouts/BaseLayout.astro", anchor: "<!-- anglesite:body-end -->",
                          id: "booking", snippet: "<BookingWidget/>", style: .html),
        ], warnings: [])
        _ = await collect(IntegrationScaffolder().apply(plan, in: src))
        _ = await collect(IntegrationScaffolder().apply(plan, in: src))  // twice
        let layout = try! String(contentsOf: src.appendingPathComponent("src/layouts/BaseLayout.astro"), encoding: .utf8)
        #expect(layout.components(separatedBy: "<!-- anglesite:booking-body-end:start -->").count == 2)  // exactly one block
    }

    @Test func injectAnchorFailsWhenAnchorMissing() async {
        let src = makeSource(withLayout: false)
        try! "<body></body>".write(to: src.appendingPathComponent("src/layouts/BaseLayout.astro"), atomically: true, encoding: .utf8)
        let plan = OperationPlan(integrationID: .booking, steps: [
            .injectAnchor(relativeFile: "src/layouts/BaseLayout.astro", anchor: "<!-- anglesite:body-end -->",
                          id: "booking", snippet: "<X/>", style: .html),
        ], warnings: [])
        let steps = await collect(IntegrationScaffolder().apply(plan, in: src))
        #expect(steps.contains { if case .failed = $0 { return true }; return false })
        // The owner is told the place is missing; the file and anchor are only the detail (#2292).
        guard case .failed(_, let problem, let detail)? = steps.last else {
            Issue.record("expected a failed terminal step"); return
        }
        #expect(problem == .placeNotFound)
        #expect(detail.contains("src/layouts/BaseLayout.astro"))
    }

    @Test func aMissingPlaceStopsBeforeWritingAnything() async {
        // The imports anchor exists, the body-end one doesn't: the setup must stop before the
        // first injection or the new component is written, so the site is unchanged (#2465 review).
        let src = makeSource(withLayout: false)
        let layoutURL = src.appendingPathComponent("src/layouts/BaseLayout.astro")
        let layout = "---\n// anglesite:imports\n---\n<body></body>\n"
        try! layout.write(to: layoutURL, atomically: true, encoding: .utf8)
        let plan = OperationPlan(integrationID: .booking, steps: [
            .createFile(relativePath: "src/components/Booking.astro", contents: "<X/>"),
            .injectAnchor(relativeFile: "src/layouts/BaseLayout.astro", anchor: "// anglesite:imports",
                          id: "booking", snippet: "import X from '../components/Booking.astro';", style: .line),
            .injectAnchor(relativeFile: "src/layouts/BaseLayout.astro", anchor: "<!-- anglesite:body-end -->",
                          id: "booking", snippet: "<X/>", style: .html),
            .upsertConfig([ConfigKV(key: "BOOKING", value: "cal")]),
        ], warnings: [])
        let steps = await collect(IntegrationScaffolder().apply(plan, in: src))
        guard case .failed(_, let problem, let detail)? = steps.last else {
            Issue.record("expected a failed terminal step"); return
        }
        #expect(problem == .placeNotFound)
        #expect(detail.contains("body-end"))
        #expect(!steps.contains(.writingFiles))
        #expect(try! String(contentsOf: layoutURL, encoding: .utf8) == layout)
        #expect(!FileManager.default.fileExists(atPath: src.appendingPathComponent("src/components/Booking.astro").path))
        #expect(!FileManager.default.fileExists(atPath: src.appendingPathComponent(".site-config").path))
    }

    /// An import writes `index.md` in place of the template's `index.astro`.
    @Test func aMissingPageStopsBeforeWritingAnything() async {
        let src = makeSource()
        let plan = OperationPlan(integrationID: .booking, steps: [
            .createFile(relativePath: "src/components/Booking.astro", contents: "<X/>"),
            .injectAnchor(relativeFile: "src/pages/index.astro", anchor: "<!-- anglesite:hero-cta -->",
                          id: "booking", snippet: "<X/>", style: .html),
        ], warnings: [])
        let steps = await collect(IntegrationScaffolder().apply(plan, in: src))
        #expect(steps == [.failed(step: "writingFiles", problem: .pageNotFound, detail: "src/pages/index.astro")])
        #expect(!FileManager.default.fileExists(atPath: src.appendingPathComponent("src/components/Booking.astro").path))
    }

    @Test func preflightUsesAFileThePlanCreates() async {
        // An injection into a file an earlier step creates must not fail the check.
        let src = makeSource()
        let plan = OperationPlan(integrationID: .booking, steps: [
            .createFile(relativePath: "src/pages/new.astro", contents: "<!-- anglesite:body-end -->\n"),
            .injectAnchor(relativeFile: "src/pages/new.astro", anchor: "<!-- anglesite:body-end -->",
                          id: "booking", snippet: "<X/>", style: .html),
        ], warnings: [])
        let steps = await collect(IntegrationScaffolder().apply(plan, in: src))
        #expect(steps.contains(.done(integrationID: "booking")))
    }

    @Test func warnsRatherThanClobberingHandEditedFile() async {
        let src = makeSource()
        let path = src.appendingPathComponent("src/components/DonationButton.astro")
        try! FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! "HAND EDITED".write(to: path, atomically: true, encoding: .utf8)
        let plan = OperationPlan(integrationID: .donations, steps: [
            .createFile(relativePath: "src/components/DonationButton.astro", contents: "NEW"),
        ], warnings: [])
        let steps = await collect(IntegrationScaffolder().apply(plan, in: src))
        #expect(steps.contains { if case .warning = $0 { return true }; return false })
        #expect(try! String(contentsOf: path, encoding: .utf8) == "HAND EDITED")  // not clobbered
    }

    /// A plan with both a .upsertConfig and a .addCSP must produce a single .site-config containing both,
    /// proving neither step clobbers the other (they're batched into one read-modify-write).
    @Test func batchesConfigWritesIntoSinglePass() async {
        let src = makeSource()
        let plan = OperationPlan(integrationID: .donations, steps: [
            .upsertConfig([ConfigKV(key: "DONATIONS_PROVIDER", value: "stripe")]),
            .addCSP(["js.stripe.com"]),
        ], warnings: [])
        let steps = await collect(IntegrationScaffolder().apply(plan, in: src))
        #expect(steps.contains(.done(integrationID: "donations")))
        let cfg = try! String(contentsOf: src.appendingPathComponent(".site-config"), encoding: .utf8)
        #expect(cfg.contains("DONATIONS_PROVIDER=stripe"))
        #expect(cfg.contains("SCRIPT_ALLOW=js.stripe.com"))
    }

    @Test func appendLineCreatesFileWhenMissing() async {
        let src = makeSource()
        let plan = OperationPlan(integrationID: .redirects, steps: [
            .appendLine(relativePath: "public/_redirects", line: "/old /new 301"),
        ], warnings: [])
        let steps = await collect(IntegrationScaffolder().apply(plan, in: src))
        #expect(steps.contains(.done(integrationID: "redirects")))
        let contents = try! String(contentsOf: src.appendingPathComponent("public/_redirects"), encoding: .utf8)
        #expect(contents == "/old /new 301\n")
    }

    @Test func appendLineAppendsRatherThanOverwritingExistingFile() async {
        let src = makeSource()
        let path = src.appendingPathComponent("public/_redirects")
        try! FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! "/first /a 301\n".write(to: path, atomically: true, encoding: .utf8)
        let plan = OperationPlan(integrationID: .redirects, steps: [
            .appendLine(relativePath: "public/_redirects", line: "/second /b 302"),
        ], warnings: [])
        _ = await collect(IntegrationScaffolder().apply(plan, in: src))
        let contents = try! String(contentsOf: path, encoding: .utf8)
        #expect(contents == "/first /a 301\n/second /b 302\n")
    }

    @Test func appliesLineStyleInjectIntoFrontmatter() async {
        let src = makeSource()  // existing helper that returns a temp dir
        let rel = "src/layouts/BaseLayout.astro"
        let url = src.appendingPathComponent(rel)
        try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! "---\n// anglesite:imports\n---\n<body><!-- anglesite:body-end --></body>".write(to: url, atomically: true, encoding: .utf8)
        let plan = OperationPlan(integrationID: .booking, steps: [
            .injectAnchor(relativeFile: rel, anchor: "// anglesite:imports", id: "booking",
                          snippet: "import BookingWidget from \"../components/BookingWidget.astro\";", style: .line),
        ], warnings: [])
        var last: IntegrationScaffolder.SetupStep?
        for await s in IntegrationScaffolder().apply(plan, in: src) { last = s }
        #expect(last == .done(integrationID: "booking"))
        let out = try! String(contentsOf: url, encoding: .utf8)
        #expect(out.contains("// anglesite:booking-imports:start\nimport BookingWidget"))
    }
}
