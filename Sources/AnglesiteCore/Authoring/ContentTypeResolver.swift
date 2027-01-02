import Foundation

/// Resolves a project-relative file path to its content type, so the app can open typed files in
/// the form editor. Collection entries are matched by their `src/content/<collection>/` directory;
/// a site's own collections by the folder and files its content config names (#2675). Pure, no I/O.
public enum ContentTypeResolver {
    /// The content type owning `path`, or `nil` when the file isn't typed content. `path` is
    /// project-relative; leading `./`/`/` and backslash separators are normalized, and matching is
    /// case-insensitive so a case-insensitive APFS volume's spelling still resolves.
    public static func descriptor(
        forRelativePath path: String,
        registry: ContentTypeRegistry = ContentTypeRegistry()
    ) -> ContentTypeDescriptor? {
        // An entry of one of the site's own collections. One whose schema can't be read has no
        // form: its entries open with the plain title and description fields.
        if let own = registry.all.first(where: { $0.declaration?.contains(path) == true }) {
            return own.declaration?.hasReadableFields == true ? own : nil
        }

        let normalized = normalize(path)

        // An entry of a collection of Anglesite's, by directory.
        let parts = normalized.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if parts.count >= 4, parts[0] == "src", parts[1] == "content" {
            let collection = parts[2]
            if let match = registry.all.first(where: { $0.declaration == nil && $0.collection == collection }) {
                return match
            }
        }

        return nil
    }

    private static func normalize(_ path: String) -> String {
        var p = path.replacingOccurrences(of: "\\", with: "/")
        while p.hasPrefix("./") { p.removeFirst(2) }
        while p.hasPrefix("/") { p.removeFirst() }
        // Lowercase so a case-insensitive APFS volume returning `src/content/Notes/` still resolves.
        // Collection names are all lowercase by convention.
        return p.lowercased()
    }
}
