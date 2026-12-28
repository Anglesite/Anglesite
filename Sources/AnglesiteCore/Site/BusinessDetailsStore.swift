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

    /// The text fields with the key that each has in the file.
    static let textFields: [(key: String, path: WritableKeyPath<BusinessDetails, String> & Sendable)] = [
        ("name", \.name), ("telephone", \.telephone), ("email", \.email), ("streetAddress", \.streetAddress),
        ("locality", \.locality), ("region", \.region), ("postalCode", \.postalCode),
    ]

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
/// The file can also hold a person's profile, or keys that the app doesn't know. Those stay as they
/// are: a save changes only the keys of ``BusinessDetails``.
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
        let profile = try readProfile() ?? [:]
        var details = BusinessDetails()
        for (key, path) in BusinessDetails.textFields {
            // An owner or an import can write a phone number or a ZIP code without quotes.
            details[keyPath: path] = (profile[key] as? String) ?? (profile[key] as? NSNumber)?.stringValue ?? ""
        }
        details.hours = (profile["hours"] as? [Any] ?? []).compactMap { $0 as? String }
        return details
    }

    /// Saves the details and leaves every other key alone. An empty field takes its key out. A site
    /// with no profile gets none for details that are all empty, because a profile puts the owner's
    /// card on every page.
    ///
    /// - Returns: Whether the file changed.
    /// - Throws: ``UnreadableProfile``, or the read or write error.
    @discardableResult
    public func save(_ details: BusinessDetails) throws -> Bool {
        let details = details.trimmed
        guard try load() != details else { return false }
        var profile = try readProfile() ?? ["type": "businessProfile"]
        for (key, path) in BusinessDetails.textFields {
            let value = details[keyPath: path]
            profile[key] = value.isEmpty ? nil : value
        }
        profile["hours"] = details.hours.isEmpty ? nil : details.hours
        var data = try JSONSerialization.data(
            withJSONObject: profile, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        data.append(0x0A)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
        return true
    }

    /// `nil` for a site with no profile.
    private func readProfile() throws -> [String: Any]? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        guard let profile = try? JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any] else {
            throw UnreadableProfile()
        }
        return profile
    }
}
