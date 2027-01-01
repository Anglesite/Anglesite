import Foundation

/// Reads and writes the owner's forms, `Source/forms.json` (#2946). The file is in git with the pages
/// that show the forms, because the build and the site's Worker read it. The answers never are
/// (``FormMessageStore``).
public struct SiteFormsStore: Sendable {
    /// The file, relative to `Source/`.
    public static let path = "forms.json"
    /// The component that shows the contact form, relative to `Source/`.
    static let contactFormPath = "src/components/ContactForm.astro"

    private let store: CodableFileStore<[SiteForm]>
    private let sourceDirectory: URL

    /// Creates a store for one site. Reads and writes nothing.
    public init(sourceDirectory: URL) {
        self.sourceDirectory = sourceDirectory
        store = .json(fileURL: sourceDirectory.appendingPathComponent(Self.path))
    }

    /// The forms in the file; none when there is no file.
    /// - Throws: When the file is there but can't be read, for example after a change by hand.
    public func load() throws -> [SiteForm] { try store.load() ?? [] }

    /// Writes all forms.
    ///
    /// When `forms` has the contact form, the site's contact form component is changed to show that one.
    ///
    /// - Returns: The files that were written, relative to `Source/`.
    /// - Throws: When a file can't be written.
    public func save(_ forms: [SiteForm]) throws -> [String] {
        try store.save(forms)
        guard forms.contains(where: { $0.id == SiteForm.contactID }), hasPlainContactForm else { return [Self.path] }
        try Self.contactForm.write(to: contactFormURL, atomically: true, encoding: .utf8)
        return [Self.path, Self.contactFormPath]
    }

    /// The contact form as a form that the owner can change, or `nil` when the site has none that the
    /// app can change: no contact form, one that the owner edited in code, or one that goes to
    /// another service.
    public func unchangedContactForm() -> SiteForm? {
        guard hasPlainContactForm else { return nil }
        let config = self.config
        func value(_ key: String) -> String? { Self.value(key, in: config) }
        if let provider = value("CONTACT_PROVIDER") {
            guard provider == "cloudflare" else { return nil }
        } else if value("CONTACT_FORM_ENDPOINT") != nil {
            return nil
        }
        return .contact(button: value("CONTACT_BUTTON_TEXT"))
    }

    /// Whether a publish has made the site's Turnstile widget (#2946).
    var hasTurnstileWidget: Bool { Self.value(TurnstileWidgets.siteKeyName, in: config) != nil }

    private var config: String {
        (try? String(contentsOf: sourceDirectory.appendingPathComponent(".site-config"), encoding: .utf8)) ?? ""
    }

    private static func value(_ key: String, in config: String) -> String? {
        SiteConfigFile.value(forKey: key, in: config).flatMap { $0.isEmpty ? nil : $0 }
    }

    private var contactFormURL: URL { sourceDirectory.appendingPathComponent(Self.contactFormPath) }

    /// Whether the contact form is byte for byte one that Anglesite shipped and that sends to the
    /// site's own Worker, so replacing it loses no edit of the owner's.
    private var hasPlainContactForm: Bool {
        guard let contents = try? String(contentsOf: contactFormURL, encoding: .utf8) else { return false }
        return Self.shippedContactForms.contains(PortableSHA256.hexDigest(of: Array(contents.utf8)))
    }

    /// SHA-256 of each version of `integrations/components/ContactForm.astro` that has the three fixed
    /// fields. A test looks for the template's own file here: add a line when it changes.
    static let shippedContactForms: Set<String> = [
        "d8d18b457119a113c29c3badb62e0c9ac0dc3e5cf8aeb4d5d10673d139bfedbb",
        "452a0556ad96db0d1b3d19bc2b2cdb1bb5d965a6dc4f15f4d53bcdd171221871",
        "759be524e9171fa0e903c78683c22c2b0b44a4d3a9be015a1204e303a88a13de",
    ]

    /// The contact form component of a site whose owner changed the fields. The pages that use it stay
    /// as they are.
    static let contactForm = """
        ---
        // The fields are in forms.json, where Website ▸ Forms… writes them. The form sends to /inbox.
        import SiteForm from "./SiteForm.astro";

        interface Props {
          [setting: string]: unknown;
        }
        ---

        <SiteForm form="contact" />

        """
}
