import Foundation

/// A visitor's answer to one field of an owner's form, as the site's Worker staged it
/// (`FormAnswer` in `Resources/Template/src/lib/form-fields.ts`).
public struct FormAnswer: Sendable, Equatable, Codable {
    /// An answer's value, in the shape that its field's type gives it.
    public enum Value: Sendable, Equatable {
        /// What the visitor wrote, or the one choice. Empty when there is no answer.
        case text(String)
        /// Each of the choices, in the form's order.
        case choices([String])
        /// Whether the check box is on.
        case checked(Bool)
    }

    /// The field's id in the form.
    public let field: String
    /// The question as the visitor saw it. The owner can change or remove it later.
    public let label: String
    /// The answer. Untrusted input.
    public let value: Value

    /// Creates an answer, mainly for tests and previews.
    public init(field: String, label: String, value: Value) {
        self.field = field
        self.label = label
        self.value = value
    }
}

extension FormAnswer.Value: Codable {
    /// Reads a string, a list of strings or a Boolean.
    /// - Throws: `DecodingError` for each other value.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let checked = try? container.decode(Bool.self) {
            self = .checked(checked)
        } else if let choices = try? container.decode([String].self) {
            self = .choices(choices)
        } else {
            self = .text(try container.decode(String.self))
        }
    }

    /// Writes the value in the shape that the Worker uses.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .text(let text): try container.encode(text)
        case .choices(let choices): try container.encode(choices)
        case .checked(let checked): try container.encode(checked)
        }
    }
}

extension InboxKVClient.Submission {
    /// The id of the form that sent this message. The contact form with the three fixed fields sends none.
    public var formID: String { form ?? SiteForm.contactID }

    /// The visitor's answers by question. The contact form's three fields count as questions too.
    var answersByField: [FormAnswer] {
        if let answers { return answers }
        let values = ["from": from, "subject": subject, "message": message]
        return SiteForm.contact().fields.map { FormAnswer(field: $0.id, label: $0.label, value: .text(values[$0.id] ?? "")) }
    }
}
