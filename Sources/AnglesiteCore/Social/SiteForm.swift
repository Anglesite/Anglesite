import Foundation

/// A form that the owner makes in Website ▸ Forms…, as `Source/forms.json` holds it (#2946).
///
/// The page (`SiteForm.astro`) and the site's Worker read the same file with
/// `Resources/Template/src/lib/form-fields.ts`, so the names here and there must agree.
public struct SiteForm: Sendable, Equatable, Identifiable {
    /// The kinds of field. The raw values are the words in `forms.json`.
    public enum FieldType: String, Sendable, Codable, CaseIterable, Identifiable {
        case text, longText, email, choice, choices, checkbox

        public var id: Self { self }
        /// Whether the visitor chooses from the field's ``Field/options``.
        public var hasOptions: Bool { self == .choice || self == .choices }
    }

    /// One question of a form.
    public struct Field: Sendable, Equatable, Identifiable {
        /// Stays the same when the owner changes the question, so that old and new answers go together.
        public let id: String
        public var type: FieldType
        /// The question as the visitor sees it.
        public var label: String
        /// Text under the question; empty for none.
        public var hint: String
        public var required: Bool
        /// The choices. Kept while the type has none, so that a change of type and back loses nothing.
        public var options: [String]

        /// Creates a field with an id of its own.
        public init(
            id: String = Field.newID(), type: FieldType, label: String, hint: String = "", required: Bool = false,
            options: [String] = []
        ) {
            self.id = id
            self.type = type
            self.label = label
            self.hint = hint
            self.required = required
            self.options = options
        }

        /// An id that no other field has or had: a new question must not get the answers to a deleted one.
        public static func newID() -> String {
            "q-" + UUID().uuidString.lowercased().prefix(8)
        }

        /// Whether the site shows this field. It leaves out one with no question or no choices.
        public var isComplete: Bool {
            !label.trimmed.isEmpty && (!type.hasOptions || options.contains { !$0.trimmed.isEmpty })
        }

        /// Whether the question asks for something that a form is the wrong place for: a password, a
        /// card or ID number, or health. The app warns, and the owner decides.
        public var asksForPrivateDetails: Bool {
            "\(label) \(hint)".range(of: Self.privateDetails, options: [.regularExpression, .caseInsensitive]) != nil
        }

        private static let privateDetails = [
            "passwor", "card number", "credit card", "social security", #"\bssn\b"#, "passport", #"driver.?s? licen"#,
            #"\bid number"#, "tax number", "health", "medical", "medicine", "medication", "diagnos", "symptom", "allerg", "disab",
        ].joined(separator: "|")
    }

    /// The name in a page's source: `<SiteForm form="volunteer" />`. It never changes.
    public let id: String
    public var name: String
    /// The words on the button.
    public var button: String
    /// What the visitor reads after the form was sent.
    public var thanks: String
    public var fields: [Field]
    /// Whether Cloudflare Turnstile must find that a person sends the form.
    public var turnstile: Bool
    /// How many months the app keeps the answers on the owner's Mac before it deletes them; `nil` to
    /// keep them. The site doesn't use it.
    public var deleteAfterMonths: Int?

    /// Creates a form.
    public init(
        id: String, name: String, button: String = "Send", thanks: String = "Thank you. Your message was sent.",
        fields: [Field], turnstile: Bool = false, deleteAfterMonths: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.button = button
        self.thanks = thanks
        self.fields = fields
        self.turnstile = turnstile
        self.deleteAfterMonths = deleteAfterMonths
    }

    /// Whether the site can show this form. It leaves out one with no complete field.
    public var isComplete: Bool { fields.contains(where: \.isComplete) }

    /// The id for a new form called `name`: the name as a web address has it, with a number when
    /// `taken` has that one.
    static func newID(for name: String, taken: Set<String>) -> String {
        let slug = ContentScaffold.slugify(name).prefix(40).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let base = slug.isEmpty ? "form" : slug
        guard taken.contains(base) else { return base }
        return (2...).lazy.map { "\(base)-\($0)" }.first { !taken.contains($0) } ?? base
    }

    // MARK: - The contact form

    /// The id of the site's contact form once the owner has changed its fields.
    public static let contactID = "contact"

    /// The contact form with the three fields that it has until the owner changes them
    /// (`integrations/components/ContactForm.astro`).
    /// - Parameter button: The words on its button now; `nil` for the usual ones.
    static func contact(button: String? = nil) -> SiteForm {
        SiteForm(
            id: contactID, name: "Contact", button: button ?? "Send Message",
            fields: [
                Field(id: "from", type: .email, label: "Your email", required: true),
                Field(id: "subject", type: .text, label: "Subject", required: true),
                Field(id: "message", type: .longText, label: "Message", required: true),
            ])
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

// MARK: - forms.json

extension SiteForm.Field: Codable {
    private enum CodingKeys: String, CodingKey { case id, type, label, hint, required, options }

    /// Reads a field. A key that a person left out gets its usual value.
    /// - Throws: `DecodingError` for a kind of field that this version of the app doesn't know, so that
    ///   it can't write the file without it.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decode(String.self, forKey: .id),
            type: try container.decode(SiteForm.FieldType.self, forKey: .type),
            label: try container.decode(String.self, forKey: .label),
            hint: try container.decodeIfPresent(String.self, forKey: .hint) ?? "",
            required: try container.decodeIfPresent(Bool.self, forKey: .required) ?? false,
            options: try container.decodeIfPresent([String].self, forKey: .options) ?? [])
    }

    /// Writes only what the field has, so that the file stays short.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(type, forKey: .type)
        try container.encode(label, forKey: .label)
        if !hint.isEmpty { try container.encode(hint, forKey: .hint) }
        if required { try container.encode(true, forKey: .required) }
        if type.hasOptions { try container.encode(options, forKey: .options) }
    }
}

extension SiteForm: Codable {
    private enum CodingKeys: String, CodingKey { case id, name, button, thanks, fields, turnstile, deleteAfterMonths }

    /// Reads a form. A key that a person left out gets the value that the site uses for it.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(String.self, forKey: .id)
        self.init(
            id: id,
            name: try container.decodeIfPresent(String.self, forKey: .name) ?? id,
            button: try container.decodeIfPresent(String.self, forKey: .button) ?? "Send",
            thanks: try container.decodeIfPresent(String.self, forKey: .thanks) ?? "Thank you. Your message was sent.",
            fields: try container.decodeIfPresent([Field].self, forKey: .fields) ?? [],
            turnstile: try container.decodeIfPresent(Bool.self, forKey: .turnstile) ?? false,
            deleteAfterMonths: try container.decodeIfPresent(Int.self, forKey: .deleteAfterMonths))
    }

    /// Writes a form. A switch that is off isn't in the file.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(button, forKey: .button)
        try container.encode(thanks, forKey: .thanks)
        try container.encode(fields, forKey: .fields)
        if turnstile { try container.encode(true, forKey: .turnstile) }
        try container.encodeIfPresent(deleteAfterMonths, forKey: .deleteAfterMonths)
    }
}
