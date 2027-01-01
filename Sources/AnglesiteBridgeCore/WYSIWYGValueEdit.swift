import AnglesiteCore
import Foundation

/// The webview-agnostic half of Format ▸ Phrase ▸ Date or Time… and Ruby Annotation… (#2831): elements with
/// a value that the page doesn't show, or shows over the text. It is `WYSIWYGLinkEdit` with another value:
/// `beginValueEdit` holds the selection, and then one of `commitValueEdit` or `cancelLinkEdit` releases it.
public enum WYSIWYGValueEdit {
    public enum Kind: String, Sendable {
        case time, ruby
    }

    public typealias Reading = RubyReading

    /// What a window gives the text.
    public enum Value: Equatable, Sendable {
        case text(String)
        /// A `<ruby>` with a reading over each part of its text.
        case readings([Reading])

        /// The `value` argument of `commitScript`.
        public var jsValue: Any {
            switch self {
            case .text(let text): text
            case .readings(let readings): readings.map { ["text": $0.text, "value": $0.value] }
            }
        }
    }

    /// The fields of Format ▸ Phrase ▸ Ruby Annotation…: one reading over all of the text, or one over each
    /// character.
    public struct RubyFields: Equatable, Sendable {
        public private(set) var isSplit: Bool
        public var whole: String
        public var parts: [Reading]

        public init(_ context: Context) {
            isSplit = context.readings.count > 1
            whole = isSplit ? "" : context.value ?? ""
            parts = isSplit ? context.readings : context.characters.map { Reading(text: $0, value: "") }
        }

        /// One character has only one way.
        public var canSplit: Bool { parts.count > 1 }

        /// Keeps what was typed where the other way can show it: readings with a space between them are
        /// one for each character when there are as many.
        public mutating func split(_ isSplit: Bool) {
            guard isSplit != self.isSplit else { return }
            self.isSplit = isSplit
            if isSplit, parts.allSatisfy(\.value.isEmpty) {
                let words = whole.split(whereSeparator: \.isWhitespace)
                if words.count == parts.count { for i in parts.indices { parts[i].value = String(words[i]) } }
            } else if !isSplit, whole.isEmpty {
                whole = parts.map(\.value).joined()
            }
        }

        /// `nil` with nothing in the fields: then the text has no reading.
        public var value: Value? {
            func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard isSplit else {
                let reading = trimmed(whole)
                return reading.isEmpty ? nil : .text(reading)
            }
            let readings = parts.map { Reading(text: $0.text, value: trimmed($0.value)) }
            return readings.allSatisfy(\.value.isEmpty) ? nil : .readings(readings)
        }
    }

    /// `beginValueEdit`'s reply.
    public struct Context: Equatable, Sendable {
        /// The value that the text has now. `nil` when the text isn't such an element yet.
        public var value: String?
        /// The selected text, without a reading.
        public var text: String
        public var rect: WYSIWYGLinkEdit.ViewportRect
        /// The readings of a `<ruby>` that has more than one.
        public var readings: [Reading]
        /// The parts of the text for a reading over each character.
        public var characters: [String]

        public init(
            value: String?, text: String, rect: WYSIWYGLinkEdit.ViewportRect, readings: [Reading] = [], characters: [String] = []
        ) {
            self.value = value
            self.text = text
            self.rect = rect
            self.readings = readings
            self.characters = characters
        }

        public init?(jsReply: Any?) {
            guard let object = jsReply as? [String: Any],
                  let text = object["text"] as? String,
                  let rect = WYSIWYGLinkEdit.ViewportRect(jsObject: object["rect"])
            else { return nil }
            let readings = (object["readings"] as? [[String: String]] ?? []).compactMap { reading in
                reading["text"].map { Reading(text: $0, value: reading["value"] ?? "") }
            }
            self.init(
                value: object["value"] as? String, text: text, rect: rect, readings: readings,
                characters: object["characters"] as? [String] ?? [])
        }
    }

    public static let beginScript = "return window.__anglesiteWysiwygRichTextEditor?.beginValueEdit(kind) ?? null"

    /// Pass the value as the `value` argument (`Value.jsValue`), or null to take the element off. Its reply is a
    /// `WYSIWYGLinkEdit.CommitResult`.
    public static let commitScript =
        "return window.__anglesiteWysiwygRichTextEditor?.commitValueEdit(kind, value) ?? \"stale\""

    /// A `datetime` of the two forms that the date fields can show: a date, or a date and a time
    /// (https://html.spec.whatwg.org/multipage/text-level-semantics.html#the-time-element). Others, such as
    /// a duration or a week, stay text. The time has no time zone: it is the time at the place.
    public struct DateValue: Equatable, Sendable {
        public var date: Date
        public var hasTime: Bool

        public init(date: Date, hasTime: Bool) {
            self.date = date
            self.hasTime = hasTime
        }

        public init?(attribute: String, calendar: Calendar = Calendar(identifier: .gregorian)) {
            guard let match = attribute.wholeMatch(of: /(\d{4})-(\d\d)-(\d\d)(?:[T ](\d\d):(\d\d)(?::00)?)?/) else { return nil }
            let (_, year, month, day, hour, minute) = match.output
            let parts = DateComponents(
                year: Int(year), month: Int(month), day: Int(day), hour: hour.flatMap { Int($0) }, minute: minute.flatMap { Int($0) })
            guard parts.isValidDate(in: calendar), let date = calendar.date(from: parts) else { return nil }
            self.init(date: date, hasTime: hour != nil)
        }

        public func attribute(calendar: Calendar = Calendar(identifier: .gregorian)) -> String {
            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            func digits(_ value: Int?, _ count: Int) -> String {
                let text = String(value ?? 0)
                return String(repeating: "0", count: max(0, count - text.count)) + text
            }
            let day = "\(digits(parts.year, 4))-\(digits(parts.month, 2))-\(digits(parts.day, 2))"
            return hasTime ? "\(day)T\(digits(parts.hour, 2)):\(digits(parts.minute, 2))" : day
        }
    }
}
