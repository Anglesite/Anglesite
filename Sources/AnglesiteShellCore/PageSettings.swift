import AnglesiteCore
import Foundation
import Observation

/// The settings of the page or post that the preview shows: its title, its address, and for a page in
/// Markdown its description and its text. Each change is saved when the owner leaves the field.
@MainActor @Observable
public final class PageSettings {
    /// The page or post.
    public private(set) var item: SiteItem
    /// What search engines show under the title. `nil` where the page's file has no place for it.
    public private(set) var description: String?
    /// The text of a post, in Markdown. `nil` for a page, whose text is on the page itself.
    public private(set) var text: String?
    /// Whether the title can change here. A page can also take it from code.
    public private(set) var canChangeTitle = false

    @ObservationIgnored private let actions: SiteActions
    /// The files and the addresses that it had before its address changed.
    @ObservationIgnored private var earlierFiles: Set<String> = []
    @ObservationIgnored private var earlierRoutes: [String] = []

    /// - Parameters:
    ///   - item: The page or post.
    ///   - actions: Writes the changes.
    public init(_ item: SiteItem, actions: SiteActions) {
        (self.item, self.actions) = (item, actions)
        read()
    }

    /// Takes what the site's files say now. While the page moves, the list of pages still has the old file.
    public func update(_ item: SiteItem) {
        guard actions.contents(of: item.file) != nil else { return }
        self.item = item
        read()
    }

    /// Whether the page was in this file before its address changed. The list of pages can still have it there.
    public func hasLeft(_ file: String) -> Bool { earlierFiles.contains(file) && actions.contents(of: file) == nil }

    /// Whether the preview shows this page at `route`. The list of pages gets a new address a moment later.
    public func isPage(at route: String) -> Bool {
        (earlierRoutes + [item.route].compactMap(\.self)).contains { PreviewNavigation.isSamePage($0, route) }
    }

    private func read() {
        let contents = actions.contents(of: item.file) ?? ""
        let ending = (item.file as NSString).pathExtension.lowercased()
        let isMarkdown = ["md", "mdx", "mdoc", "markdown"].contains(ending)
        // Not from the list of pages, which follows the files a moment later.
        if !contents.isEmpty {
            let now = ContentScanner.titleAndDraft(inText: contents, isEntry: item.collection != nil)
            item.title = now.title ?? item.title
            item.isDraft = now.isDraft
        }
        description = isMarkdown ? PageMetadataEditor.read(contents).description : nil
        text = isMarkdown && item.collection != nil
            ? FrontmatterDocument.parse(contents).body.trimmingCharacters(in: .newlines) : nil
        canChangeTitle = if case .success = PageTitleEditor.rewrite(contents: contents, fileExtension: ending, newTitle: "Title") { true } else { false }
    }

    /// The part of the address that can change: for a page all of it, and for a post the last part.
    public var address: String {
        let parts = (item.route ?? "").split(separator: "/")
        return item.collection == nil ? parts.joined(separator: "/") : parts.last.map(String.init) ?? ""
    }

    /// What comes before the part that can change.
    public var addressStart: String {
        guard item.collection != nil, let parts = item.route?.split(separator: "/").dropLast(), !parts.isEmpty else { return "/" }
        return "/" + parts.joined(separator: "/") + "/"
    }

    /// Whether the address can change. The one of the home page can't, and the site can work one out in code.
    public var canChangeAddress: Bool { !item.isHome && item.route != nil }

    // MARK: Changes

    public func setTitle(_ title: String) async -> SiteActions.Outcome {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        read()
        defer { read() }
        guard title != item.title else { return .done(route: nil) }
        guard !title.isEmpty else { return .failed(ShellFailureCopy.emptyTitle) }
        let ending = (item.file as NSString).pathExtension
        return await actions.edit(item.file, ContentUndoCoordinator.renameActionName()) {
            try? PageTitleEditor.rewrite(contents: $0, fileExtension: ending, newTitle: title).get()
        }
    }

    public func setDescription(_ new: String) async -> SiteActions.Outcome {
        guard new != description else { return .done(route: nil) }
        description = new
        return await actions.edit(item.file, "Change Description") {
            var metadata = PageMetadataEditor.read($0)
            metadata.description = new.trimmingCharacters(in: .whitespacesAndNewlines)
            return PageMetadataEditor.write(metadata, into: $0)
        }
    }

    public func setText(_ new: String) async -> SiteActions.Outcome {
        // A text box of Windows ends its lines with a carriage return.
        let new = new.replacing("\r\n", with: "\n").replacing("\r", with: "\n")
        guard new != text else { return .done(route: nil) }
        text = new
        return await actions.edit(item.file, "Change Text") {
            var document = FrontmatterDocument.parse($0)
            document.body = "\n\(new.trimmingCharacters(in: .newlines))\n"
            return document.serialized()
        }
    }

    public func setAddress(_ new: String) async -> SiteActions.Outcome {
        guard new != address else { return .done(route: nil) }
        let (outcome, file) = await actions.relocate(item, to: new)
        if case .done(let route?) = outcome {
            earlierFiles.insert(item.file)
            if let route = item.route { earlierRoutes.append(route) }
            earlierFiles.remove(file)
            (item.file, item.route) = (file, route)
            read()
        }
        return outcome
    }

    public func setDraft(_ isDraft: Bool) async -> SiteActions.Outcome {
        read()
        defer { read() }
        guard isDraft != item.isDraft else { return .done(route: nil) }
        return await actions.setDraft(isDraft, of: item)
    }
}
