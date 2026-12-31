import Foundation

/// Who made a photo that the New Site window shows for a kind of site. The licenses ask for this
/// credit wherever the photo is, so the app has them in its Acknowledgments window. A site with the
/// photo has the credit on its own page.
public struct StarterPhotoCredit: Sendable, Identifiable, Hashable {
    /// The id of the ``SiteKind`` that has the photo.
    public let id: String
    /// The photo's title.
    public let title: String
    /// Who made it.
    public let author: String
    /// The license's name, for example "CC BY-SA 4.0".
    public let license: String
    /// The license's text; `nil` for a photo in the public domain.
    public let licenseURL: URL?
    /// The page that the photo is from.
    public let source: URL?

    /// Creates a credit.
    public init(id: String, title: String, author: String, license: String, licenseURL: URL?, source: URL?) {
        self.id = id
        self.title = title
        self.author = author
        self.license = license
        self.licenseURL = licenseURL
        self.source = source
    }

    /// Reads the credits of all the photos in the template, by title.
    public static func load(templateDirectory: URL) throws -> [StarterPhotoCredit] {
        try StarterPages.pictures(templateDirectory: templateDirectory).map { kind, picture in
            StarterPhotoCredit(
                id: kind, title: picture.title, author: picture.author, license: picture.license,
                licenseURL: picture.licenseURL.flatMap(URL.init(string:)), source: URL(string: picture.source))
        }
        .sorted { ($0.title.lowercased(), $0.id) < ($1.title.lowercased(), $1.id) }
    }
}
