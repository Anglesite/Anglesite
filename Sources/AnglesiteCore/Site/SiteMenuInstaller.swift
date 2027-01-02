import Foundation

/// Makes a site show `src/data/menu.json`.
///
/// The template's header does already. A site whose header or layout is the owner's own can lack it. When
/// the owner first saves a menu, this brings the site what the menu needs. A header that the owner changed
/// stays as it is.
enum SiteMenuInstaller {
    typealias InstallError = SiteMenuStore.InstallError

    static let layoutPath = "src/layouts/BaseLayout.astro"
    private static let navPath = "src/components/Nav.astro"
    private static let headerPaths = ["src/components/SiteHeader.astro", "src/components/SiteDock.astro"]
    /// What shows the menu. `SiteMenu.astro` imports the others.
    private static let parts = [
        "src/components/SiteMenu.astro", "src/lib/site-menu.ts", "src/lib/site-menu-astro.ts", "src/lib/site-pages.ts",
    ]

    /// Whether the site has a header at all.
    static func hasHeader(in sourceDirectory: URL) -> Bool {
        headerPaths.contains { text($0, in: sourceDirectory) != nil }
    }

    /// Whether the site's header shows the menu by itself.
    static func headerShowsMenu(in sourceDirectory: URL) -> Bool {
        headerPaths.contains { text($0, in: sourceDirectory)?.contains("headerMenu(") == true }
    }

    /// Brings the site the files that the menu needs.
    ///
    /// The template's header shows the menu by itself. Beside a header of the owner's own, and on a site
    /// with no header, the menu goes where Anglesite's marks are in the layout.
    ///
    /// - Returns: The files that changed, relative to `Source/`.
    /// - Throws: A ``SiteMenuStore/InstallError`` with nothing written, or a write error.
    static func install(sourceDirectory: URL, templateDirectory: URL?) throws -> [String] {
        var files: [(path: String, contents: String)] = []
        func template(_ path: String) throws -> String {
            guard let templateDirectory, let contents = text(path, in: templateDirectory) else {
                throw InstallError.missingTemplateFile(path)
            }
            return contents
        }

        for part in parts where text(part, in: sourceDirectory) == nil {
            files.append((part, try template(part)))
        }
        // The older settings' menu shows the new one, in a header that doesn't.
        let layout = text(layoutPath, in: sourceDirectory) ?? ""
        let navShowsMenu = layout.contains("<Nav ") && text(navPath, in: sourceDirectory)?.contains("navMenu(") == true
        if !headerShowsMenu(in: sourceDirectory), !navShowsMenu {
            let updated = try showingMenu(layout)
            if updated != layout { files.append((layoutPath, updated)) }
        }

        for file in files {
            let url = sourceDirectory.appendingPathComponent(file.path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try file.contents.write(to: url, atomically: true, encoding: .utf8)
        }
        return files.map(\.path)
    }

    /// `layout` with the menu at Anglesite's marks.
    static func showingMenu(_ layout: String) throws -> String {
        let imports = """
            import SiteMenu from "../components/SiteMenu.astro";
            import { ownMenu } from "../lib/site-menu-astro.ts";
            """
        let steps: [(snippet: String, anchor: String, style: MarkerInjector.CommentStyle)] = [
            (imports, "// anglesite:imports", .line),
            ("<SiteMenu links={ownMenu ?? []} />", "<!-- anglesite:nav -->", .html),
        ]
        return try steps.reduce(layout) { contents, step in
            switch MarkerInjector.inject(
                snippet: step.snippet, withID: "site-menu", atAnchor: step.anchor, into: contents, style: step.style) {
            case .success(let updated): return updated
            case .failure(.anchorNotFound(let anchor)): throw InstallError.noPlace(anchor)
            }
        }
    }

    private static func text(_ path: String, in directory: URL) -> String? {
        try? String(contentsOf: directory.appendingPathComponent(path), encoding: .utf8)
    }
}
