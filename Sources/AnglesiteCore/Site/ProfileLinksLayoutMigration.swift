import Foundation

/// Makes the home page of a site from before #2695 link to the owner's profiles on other services.
///
/// The links are one line in `BaseLayout.astro`, which is the site's own file, so the template's
/// change to it never reaches a site that already exists. A site that needs them mostly does exist
/// already: the links come from a Mastodon account that was moved to it (#2671). So this step makes
/// the template's own change (``edits``), and only that change. Every template since July 2026, and
/// every theme pack, has the two lines it goes beside.
///
/// It runs only for a site that has such links, and once the site has the template's copy of the
/// scripts that the line loads. A layout that has a `rel="me"` link of its own is left alone, because
/// its owner already decided this. Best-effort, like every step of ``ExistingSiteMigration``.
public enum ProfileLinksLayoutMigration {
    /// The file this step changes, relative to `Source/`.
    public static let layoutPath = "src/layouts/BaseLayout.astro"
    /// The template scripts that the new line loads. Each must be the template's copy first, or the
    /// site's next build would fail.
    static let scriptsTheLineLoads = [
        "src/lib/profile-links.ts", "src/lib/profile-address.ts", "scripts/anglesite-config.ts", "scripts/config.ts",
    ]

    /// One exact text change: `old` must occur exactly once in the layout.
    struct Edit: Sendable, Equatable {
        let old: String
        let new: String
    }

    /// The template's change to the layout, as text edits.
    static let edits: [Edit] = [
        Edit(
            old: "\n// anglesite:imports — ",
            new: "\nimport { relMeLinks } from \"../lib/profile-links.ts\";\n// anglesite:imports — "),
        Edit(
            old: "\n    <slot name=\"head\" />\n",
            new: "\n    {relMeLinks(Astro.url.pathname).map((href) => <link rel=\"me\" href={href} />)}"
                + "\n    <slot name=\"head\" />\n"),
    ]

    /// Whether the home page links to the owner's profiles.
    public enum Layout: Sendable, Equatable {
        /// It does, by the template's line.
        case linksProfiles
        /// It doesn't yet, and ``apply(sourceDirectory:templateDirectory:)`` can change that.
        case older
        /// It is the owner's own in this respect: it has `rel="me"` links already, or it isn't laid
        /// out as the template's.
        case ownersOwn
    }

    /// The state of the site whose `Source/` is `sourceDirectory`.
    public static func layout(sourceDirectory: URL) -> Layout {
        guard let contents = try? String(
            contentsOf: sourceDirectory.appendingPathComponent(layoutPath), encoding: .utf8) else { return .ownersOwn }
        return layout(of: contents)
    }

    static func layout(of contents: String) -> Layout {
        if contents.contains("relMeLinks(") { return .linksProfiles }
        return updating(contents) == nil ? .ownersOwn : .older
    }

    /// `contents` with every edit in ``edits`` made, or `nil` when it isn't the template's to change.
    static func updating(_ contents: String) -> String? {
        guard !contents.contains("relMeLinks"), !contents.contains("rel=\"me\"") else { return nil }
        var updated = contents
        for edit in edits {
            guard updated.components(separatedBy: edit.old).count == 2 else { return nil }
            updated = updated.replacingOccurrences(of: edit.old, with: edit.new)
        }
        return updated
    }

    /// Makes the change if the site needs it and can take it. Returns whether it was made.
    static func apply(sourceDirectory: URL, templateDirectory: URL?) throws -> Bool {
        guard let templateDirectory,
              !ProfileLinkCheck.links(sourceDirectory: sourceDirectory).isEmpty,
              scriptsTheLineLoads.allSatisfy({ path in
                  guard let script = try? Data(contentsOf: sourceDirectory.appendingPathComponent(path)) else { return false }
                  return script == (try? Data(contentsOf: templateDirectory.appendingPathComponent(path)))
              })
        else { return false }
        let file = sourceDirectory.appendingPathComponent(layoutPath)
        guard let contents = try? String(contentsOf: file, encoding: .utf8),
              let updated = updating(contents) else { return false }
        try updated.write(to: file, atomically: true, encoding: .utf8)
        return true
    }
}
