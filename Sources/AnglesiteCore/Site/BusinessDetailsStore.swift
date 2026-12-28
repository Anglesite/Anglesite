import Foundation

/// How visitors reach the business behind a site: what Website Settings ▸ Website ▸ Business
/// Details shows and saves.
///
/// Everything here is public. The site shows it on every page (`Hcard.astro`), and the publish check
/// lets this phone number and email address pass (`profileContacts` in the template's
/// `scripts/pre-deploy-check.ts`).
public struct BusinessDetails: Sendable, Equatable {
    /// The name that visitors know the business by.
    public var name: String
    /// One phone number, as the owner writes it.
    public var telephone: String
    /// An address that everyone may write to.
    public var email: String
    /// The street and number.
    public var streetAddress: String
    /// The town or city.
    public var locality: String
    /// The state, province or region.
    public var region: String
    /// The ZIP or postal code.
    public var postalCode: String
    /// The opening hours, one line for each group of days.
    public var hours: [String]

    /// Defaults to a business with nothing filled in.
    public init(
        name: String = "", telephone: String = "", email: String = "", streetAddress: String = "",
        locality: String = "", region: String = "", postalCode: String = "", hours: [String] = []
    ) {
        self.name = name
        self.telephone = telephone
        self.email = email
        self.streetAddress = streetAddress
        self.locality = locality
        self.region = region
        self.postalCode = postalCode
        self.hours = hours
    }

    /// One line of the business details, by its key in the file.
    public enum Field: String, Sendable, CaseIterable {
        case name, telephone, email, streetAddress, locality, region, postalCode, hours
    }

    /// The text fields.
    static let textFields: [(field: Field, path: WritableKeyPath<BusinessDetails, String> & Sendable)] = [
        (.name, \.name), (.telephone, \.telephone), (.email, \.email), (.streetAddress, \.streetAddress),
        (.locality, \.locality), (.region, \.region), (.postalCode, \.postalCode),
    ]

    /// The fields whose value isn't the same as in `other`.
    public func fields(changedFrom other: BusinessDetails) -> Set<Field> {
        var changed = Set(Self.textFields.filter { self[keyPath: $0.path] != other[keyPath: $0.path] }.map(\.field))
        if hours != other.hours { changed.insert(.hours) }
        return changed
    }

    /// These details with the value of each of `fields` from `other`.
    public func taking(_ fields: Set<Field>, from other: BusinessDetails) -> BusinessDetails {
        var copy = self
        for (field, path) in Self.textFields where fields.contains(field) {
            copy[keyPath: path] = other[keyPath: path]
        }
        if fields.contains(.hours) { copy.hours = other.hours }
        return copy
    }

    /// The fields that don't hold what the publish check can let pass: one phone number, and one
    /// bare email address (`profileContacts` in the template's `scripts/pre-deploy-check.ts`). It
    /// would stop the site on every page, because every page shows them.
    public var unpublishableFields: Set<Field> {
        let details = trimmed
        var fields: Set<Field> = []
        // Digits with the usual separators, up to the 15 of the longest number in the world, then
        // perhaps an extension.
        let phone = /\+?[\d\s().\/\-\u{2010}-\u{2015}]+(?:(?:ext\.?|x|#)\s*\d+)?/.ignoresCase()
        let number = details.telephone.prefix { !"xe#".contains($0.lowercased()) }.filter(\.isNumber)
        if !details.telephone.isEmpty, details.telephone.wholeMatch(of: phone) == nil || !(3...15).contains(number.count) {
            fields.insert(.telephone)
        }
        if !details.email.isEmpty, details.email.wholeMatch(of: /[^\s@,;:<>"]+@[^\s@,;:<>"]+\.[^\s@,;:<>".]+/) == nil {
            fields.insert(.email)
        }
        return fields
    }

    /// The same details without the space around each value and without empty lines of hours.
    public var trimmed: BusinessDetails {
        var copy = self
        for (_, path) in Self.textFields {
            copy[keyPath: path] = copy[keyPath: path].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        copy.hours = hours.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return copy
    }
}

/// Reads and writes ``BusinessDetails`` in the site's profile, `Source/src/data/profile.json`.
///
/// The file can also hold a person's profile, or keys that the app doesn't know. A save changes only
/// the values that the owner changed, and leaves the rest of the text as it is.
public struct BusinessDetailsStore: Sendable {
    /// The profile's path in the site's `Source/`.
    public static let relativePath = "src/data/profile.json"

    /// The file is there, but it isn't a JSON object. Saving would lose what is in it.
    public struct UnreadableProfile: Error, Equatable {}

    private let fileURL: URL

    /// Roots the store at the site's `Source/` folder.
    public init(sourceDirectory: URL) {
        fileURL = sourceDirectory.appendingPathComponent(Self.relativePath)
    }

    /// The site's details, with nothing filled in when it has no profile yet.
    ///
    /// - Throws: ``UnreadableProfile``, or the read error.
    public func load() throws -> BusinessDetails {
        try read().details
    }

    /// The site's details, and the fields whose value in the file has a form that the app can't
    /// show, such as hours that aren't a list of lines. Such a field reads as empty, so the owner
    /// must not edit it: a save would replace what is there.
    ///
    /// - Throws: ``UnreadableProfile``, or the read error.
    public func read() throws -> (details: BusinessDetails, unsupported: Set<BusinessDetails.Field>) {
        let profile = try profileText().flatMap { try JSONSerialization.jsonObject(with: Data($0.text.utf8)) as? [String: Any] } ?? [:]
        var details = BusinessDetails()
        var unsupported: Set<BusinessDetails.Field> = []
        for (field, path) in BusinessDetails.textFields {
            guard let value = profile[field.rawValue], !(value is NSNull) else { continue }
            // An owner or an import can write a phone number or a ZIP code without quotes.
            if let text = (value as? String) ?? (value as? NSNumber)?.stringValue {
                details[keyPath: path] = text
            } else {
                unsupported.insert(field)
            }
        }
        if let value = profile[BusinessDetails.Field.hours.rawValue], !(value is NSNull) {
            if let lines = value as? [String] { details.hours = lines } else { unsupported.insert(.hours) }
        }
        return (details, unsupported)
    }

    /// Saves the values that the owner changed, and leaves everything else in the file as it is, also
    /// a value that something else changed since `loaded`. An empty field takes its key out. A site
    /// with no profile gets none for details that are all empty, because a profile puts the owner's
    /// card on every page.
    ///
    /// - Parameters:
    ///   - details: The details as the owner has them now.
    ///   - loaded: The details that the owner started from.
    /// - Returns: Whether the file changed.
    /// - Throws: ``UnreadableProfile``, or the read or write error.
    @discardableResult
    public func save(_ details: BusinessDetails, changedFrom loaded: BusinessDetails) throws -> Bool {
        let details = details.trimmed
        let changed = details.fields(changedFrom: loaded.trimmed)
        let old = try profileText()
        guard !changed.isEmpty, old != nil || details != BusinessDetails(),
              var profile = old ?? JSONObjectText("{\n  \"type\": \"businessProfile\"\n}\n") else { return false }
        for (field, path) in BusinessDetails.textFields where changed.contains(field) {
            let value = details[keyPath: path]
            if value.isEmpty { profile.remove(field.rawValue) } else { try profile.set(field.rawValue, to: value) }
        }
        if changed.contains(.hours) {
            let key = BusinessDetails.Field.hours.rawValue
            if details.hours.isEmpty { profile.remove(key) } else { try profile.set(key, to: details.hours) }
        }
        guard profile.text != old?.text else { return false }
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(profile.text.utf8).write(to: fileURL, options: .atomic)
        return true
    }

    /// `nil` for a site with no profile.
    private func profileText() throws -> JSONObjectText? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        guard let text = String(data: try Data(contentsOf: fileURL), encoding: .utf8), let profile = JSONObjectText(text) else {
            throw UnreadableProfile()
        }
        return profile
    }
}
