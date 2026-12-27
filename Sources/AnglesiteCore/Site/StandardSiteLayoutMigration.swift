import Foundation

/// Makes the pages of a site from before #2819 name the right Standard.site record.
///
/// The key of an entry's record comes from the entry's date and address. The link to the record is in
/// `BaseLayout.astro`, and an older one gets only the address, so its link names a record that doesn't
/// exist. The layouts are the site's own files, so the template's change to them never reaches a site
/// that already exists. This step makes that change, and only that change, as text edits. Every
/// template and theme pack that ever had the link has the lines it changes.
///
/// A layout that isn't laid out as the template's stays as it is, and one without the link needs
/// nothing. `BaseLayout.astro` comes first, because a site's build stops at a value that a layout
/// doesn't declare. An EmDash site needs no change: its article page, which the app keeps, has the link.
enum StandardSiteLayoutMigration {
    /// One exact text change: `old` must occur exactly once in the file.
    struct Edit: Sendable, Equatable {
        let old: String
        let new: String
    }

    static let baseLayoutPath = ProfileLinksLayoutMigration.layoutPath
    /// The template script that the changed line calls. It must be the template's copy first.
    static let scriptPath = "scripts/standard-site.ts"

    /// The template's change to `BaseLayout.astro`.
    static let baseLayoutEdits: [Edit] = [
        Edit(
            old: "  documentPath?: string;\n",
            new: """
                  documentPath?: string;
                  /** The date of the entry on this page, as its record's key needs it (#2819). Omit it for an
                   * entry that has no publish date, such as an event. */
                  documentDate?: Date;

                """),
        Edit(old: "lang, documentPath", new: "lang, documentPath, documentDate"),
        Edit(
            old: "standardSiteIdentity.siteID, documentPath)",
            new: "standardSiteIdentity.siteID, documentPath, documentDate)"),
    ]

    /// The template's change to each layout that gives `BaseLayout.astro` an entry with a date.
    static let entryLayoutEdits: [(path: String, edit: Edit)] = [
        ("src/layouts/BlogPost.astro", Edit(old: address, new: address + " documentDate={pubDate}")),
        ("src/layouts/Hentry.astro", Edit(old: address, new: address + "\n  documentDate={d.publishDate}")),
        ("src/layouts/Hreview.astro", Edit(old: address, new: address + " documentDate={d.publishDate}")),
    ]
    private static let address = "documentPath={Astro.url.pathname}"

    /// What ``apply(sourceDirectory:templateDirectory:)`` did.
    struct Outcome: Sendable, Equatable {
        /// The layouts it changed.
        var changed: [String] = []
        /// The layouts that need the change but aren't laid out as the template's.
        var left: [String] = []
        /// The layouts that couldn't be written. The next open of the site tries again.
        var failed: [String] = []
    }

    /// `contents` with every one of `edits` made, or `nil` when it isn't the template's to change.
    static func updating(_ contents: String, with edits: [Edit]) -> String? {
        var updated = contents
        for edit in edits {
            guard updated.components(separatedBy: edit.old).count == 2 else { return nil }
            updated = updated.replacingOccurrences(of: edit.old, with: edit.new)
        }
        return updated
    }

    /// Makes the change in each layout that needs it and can take it.
    static func apply(sourceDirectory: URL, templateDirectory: URL?) -> Outcome {
        var outcome = Outcome()
        func read(_ path: String, in directory: URL) -> String? {
            try? String(contentsOf: directory.appendingPathComponent(path), encoding: .utf8)
        }
        func change(_ path: String, _ contents: String, with edits: [Edit]) {
            guard let updated = updating(contents, with: edits) else {
                outcome.left.append(path)
                return
            }
            do {
                try updated.write(to: sourceDirectory.appendingPathComponent(path), atomically: true, encoding: .utf8)
                outcome.changed.append(path)
            } catch {
                outcome.failed.append(path)
            }
        }

        guard let baseLayout = read(baseLayoutPath, in: sourceDirectory),
              baseLayout.contains("standardSiteDocumentURI(") else { return outcome }
        if !baseLayout.contains("documentDate") {
            guard let templateDirectory, let script = read(scriptPath, in: templateDirectory),
                  script == read(scriptPath, in: sourceDirectory) else { return outcome }
            change(baseLayoutPath, baseLayout, with: baseLayoutEdits)
            guard outcome.changed == [baseLayoutPath] else { return outcome }
        }
        for (path, edit) in entryLayoutEdits {
            guard let layout = read(path, in: sourceDirectory), layout.contains("documentPath="),
                  !layout.contains("documentDate=") else { continue }
            change(path, layout, with: [edit])
        }
        return outcome
    }
}
