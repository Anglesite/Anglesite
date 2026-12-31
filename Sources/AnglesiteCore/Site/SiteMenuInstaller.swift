import Foundation

/// Makes a site show `src/data/menu.json`.
///
/// A new site does already. The header of a site from an earlier version of Anglesite is the site's own
/// file, so the template's change to it never reaches that site. When its owner first saves a menu, this
/// brings the site what the menu needs. A file that the owner changed stays as it is.
enum SiteMenuInstaller {
    typealias InstallError = SiteMenuStore.InstallError

    /// A header that Anglesite shipped before the menu had folders.
    struct EarlierHeader: Equatable {
        /// Where it is in the site.
        let path: String
        /// The theme pack that it is from, or `nil` for the template's own.
        let pack: String?

        /// The version of today, relative to the template.
        var templatePath: String { (pack.map { "packs/\($0)/" } ?? "") + path }
    }

    static let layoutPath = "src/layouts/BaseLayout.astro"
    private static let navPath = "src/components/Nav.astro"
    private static let lookPath = "src/styles/look.css"
    private static let headerPaths = ["src/components/SiteHeader.astro", "src/components/SiteDock.astro"]
    /// What shows the menu. `SiteMenu.astro` imports the others.
    private static let parts = [
        "src/components/SiteMenu.astro", "src/lib/site-menu.ts", "src/lib/site-menu-astro.ts", "src/lib/site-pages.ts",
    ]

    /// SHA-256 of each header that Anglesite shipped before (#2945), and its theme pack.
    private static let earlierHeaders: [String: String?] = [
        "c7f6b008a5624112bd94f6660b45f411883ce555b0ad164f2f436331b6e7cca7": nil,
        "df3a59dfe2d3203036627635f60f56de92c4cc6921a66d84154703fd1c47c7d9": nil,
        "827dea89b4c3e73bdd305885797cf2cc5f7795551bfc044e36252167b53ceb3a": nil,
        "73c4b8a06a9fc895e491bb56deef6c11641a9d9c7804ab20449c25206c2b6f4b": "astropaper",
        "0db68a8ecf61a59a610382b5a36c104b3efb82ba28ba418b2f948be562c97f88": "astropaper",
        "8af6503244e93d73702a530f5dc65531fbddfa11261204bb4c20983111976696": "astroplate",
        "1fe8bc5a801c6736cf230fc67a4b6438956cb7c89812d253c9caf740ec866e60": "astroplate",
        "1ce4de72e21f013dd0f0f0378ac5bfff04c7f06d28477c09a9eb01740161fdd4": "astroplate",
        "25ee2070bb207de895676e6886a10f2491fa99e6b1079837b15f5135d29534ab": "astrowind",
        "07f09f062575be1095929863424173cff07e59b498fd0a1b919bc9a045f51afb": "astrowind",
        "e6dcd97b665543668ffce401888d242b983102289996c8e01f965c869b8c2086": "astrowind",
        "17d13b272f7f4b76744f3df593d15a0f20742041b0a1bfc6eed2d7a1a923e3d3": "cactus",
        "631c0523e608aa2233726ad1625c124638480acb7c39174a478800ed9e7d00c4": "cactus",
        "39141e3e4ea985e5f0169e9a062e78b0161bdf29d962a560ebbb1aab47762dfc": "cactus",
        "540c3ab73d2cfb57ac3e5d061bac53293bd9a3836d8dcc0baf5c513c8c8566ea": "cactus",
        "261a7fa04c9e575b5b744b19feea2c071c438b622d951be330a08913ac8c5072": "starfolio",
        "bb329a2118e900ccec78283a9b61b44a170fb9f9aa9e64b1298246748274e292": "starfolio",
    ]

    /// The site's header, when it is one that Anglesite shipped before and the owner didn't change it.
    static func earlierHeader(in sourceDirectory: URL) -> EarlierHeader? {
        for path in headerPaths {
            guard let contents = text(path, in: sourceDirectory),
                  let pack = earlierHeaders[PortableSHA256.hexDigest(of: Array(contents.utf8))] else { continue }
            return EarlierHeader(path: path, pack: pack)
        }
        return nil
    }

    /// Whether the site has a header at all. The template has had one since Dec 27, 2026.
    static func hasHeader(in sourceDirectory: URL) -> Bool {
        headerPaths.contains { text($0, in: sourceDirectory) != nil }
    }

    /// Whether the site's header shows the menu by itself.
    static func headerShowsMenu(in sourceDirectory: URL) -> Bool {
        headerPaths.contains { text($0, in: sourceDirectory)?.contains("headerMenu(") == true }
    }

    /// Brings the site the files that the menu needs.
    ///
    /// The site's header is the template's of today, or it becomes that, or it is the owner's own. Beside a
    /// header of the owner's own, and on a site from before the template had a header, the menu goes where
    /// Anglesite's marks are in the layout.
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
        let nav = text(navPath, in: sourceDirectory)
        let hasEarlierNav = nav.map { IntegrationScaffolder.isUneditedEarlierVersion($0, of: navPath) } ?? false
        if hasEarlierNav { files.append((navPath, try template("integrations/components/Nav.astro"))) }
        let navShowsMenu = layout.contains("<Nav ") && (hasEarlierNav || nav?.contains("navMenu(") == true)
        if !headerShowsMenu(in: sourceDirectory) {
            if let header = earlierHeader(in: sourceDirectory) {
                files.append((header.path, try template(header.templatePath)))
                if let look = text(lookPath, in: sourceDirectory) {
                    let updated = stylingFolders(look)
                    if updated != look { files.append((lookPath, updated)) }
                }
            } else if !navShowsMenu {
                let updated = try showingMenu(layout)
                if updated != layout { files.append((layoutPath, updated)) }
            }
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

    /// A theme's style file, with its rules for the links of the menu for the title of a folder too. The
    /// template's own style files have the same change.
    static func stylingFolders(_ look: String) -> String {
        look.replacingOccurrences(
            of: #"(?m)^( *)nav a \{"#, with: "$1nav a:not(.nav-folder a),\n$1nav .nav-item {", options: .regularExpression)
    }

    private static func text(_ path: String, in directory: URL) -> String? {
        try? String(contentsOf: directory.appendingPathComponent(path), encoding: .utf8)
    }
}
