import AnglesiteCore
import Foundation

/// The words of the summary before an import (#1615): what comes into the new site, and what stays on the
/// old one, with what the owner can do about it.
enum ImportOutlineCopy {
    struct Row: Identifiable, Equatable {
        let id: ImportOutline.Reason
        let title: String
        /// What it means, and the names.
        let text: String
    }

    /// How many names a row shows at most.
    static let nameLimit = 5

    /// One line for each kind of content.
    static func comes(_ outline: ImportOutline) -> [String] {
        let counts = outline.plan.counts
        func line(_ name: String, _ text: (Int) -> AttributedString) -> String? {
            counts[name].flatMap { $0 > 0 ? inflected(text($0)) : nil }
        }
        var lines = [
            line("blog") { AttributedString(localized: "^[\($0) post](inflect: true)") },
            line("pages") { AttributedString(localized: "^[\($0) page](inflect: true)") },
            line("notes") { AttributedString(localized: "^[\($0) note](inflect: true)") },
            line("photos") { AttributedString(localized: "^[\($0) photo](inflect: true)") },
            line("bookmarks") { AttributedString(localized: "^[\($0) bookmark](inflect: true)") },
            line("replies") { AttributedString(localized: "^[\($0) reply](inflect: true)") },
            line("likes") { AttributedString(localized: "^[\($0) like](inflect: true)") },
        ].compactMap { $0 }
        let pictures = outline.plan.imageCount
        if pictures > 0 { lines.append(inflected(AttributedString(localized: "^[\(pictures) picture](inflect: true)"))) }
        if outline.fileCount > 0 { lines.append(inflected(AttributedString(localized: "^[\(outline.fileCount) file](inflect: true), such as PDFs"))) }
        if outline.hasMenu { lines.append(String(localized: "Your menu")) }
        if !outline.passwordDrafts.isEmpty {
            lines.append(String(localized: "As drafts, because they have a password: \(names(outline.passwordDrafts, of: outline.passwordDrafts.count)). Their pictures and files stay on your old website."))
        }
        if outline.switchedOffPagesUnknown {
            lines.append(String(localized: "Pages that are switched off on your old website, if you have any. Anglesite couldn't find out which pages these are."))
        }
        return lines
    }

    static func stays(_ outline: ImportOutline) -> [Row] {
        outline.left.map { group in
            var text = meaning(of: group.reason)
            if !group.names.isEmpty { text += "\n" + names(group.names, of: group.count) }
            return Row(id: group.reason, title: title(group.reason, count: group.count), text: text)
        }
    }

    private static func title(_ reason: ImportOutline.Reason, count: Int) -> String {
        let text: AttributedString = switch reason {
        case .switchedOff: AttributedString(localized: "^[\(count) page](inflect: true) that you left out")
        case .password: AttributedString(localized: "^[\(count) page](inflect: true) with a password")
        case .notPublished: AttributedString(localized: "^[\(count) unpublished post](inflect: true)")
        case .emptyPages: AttributedString(localized: "^[\(count) empty page](inflect: true)")
        case .noText: AttributedString(localized: "^[\(count) page](inflect: true) without text")
        case .missingParts: AttributedString(localized: "^[\(count) page](inflect: true) with a missing part")
        case .askedNotTo: AttributedString(localized: "^[\(count) page](inflect: true) that programs must not open")
        case .locked: AttributedString(localized: "^[\(count) page](inflect: true) not open to everyone")
        case .noAnswer: AttributedString(localized: "^[\(count) page](inflect: true) with an error")
        case .tooMany, .notCopiedYet: AttributedString(localized: "^[\(count) more page](inflect: true)")
        case .otherSite: AttributedString(localized: "^[\(count) link](inflect: true) to other websites")
        case .notAPage: AttributedString(localized: "^[\(count) address](inflect: true) without a page")
        case .partOfTheProgram: AttributedString(localized: "^[\(count) page](inflect: true) such as a cart, a search or a calendar")
        case .products: AttributedString(localized: "^[\(count) product](inflect: true)")
        case .orders: AttributedString(localized: "^[\(count) order](inflect: true)")
        case .notInSquarespaceFile: AttributedString(localized: "Products, events, portfolios, videos and other blogs, if you have any")
        case .messages: AttributedString(localized: "^[\(count) message](inflect: true) from visitors")
        case .files: AttributedString(localized: "^[\(count) file](inflect: true) such as films and sound")
        case .menuLinks: AttributedString(localized: "^[\(count) link](inflect: true) in your menu")
        case .events: AttributedString(localized: "^[\(count) event](inflect: true)")
        case .otherContent: AttributedString(localized: "^[\(count) other item](inflect: true)")
        case .forms: AttributedString(localized: "^[\(count) form](inflect: true)")
        case .comments: AttributedString(localized: "^[\(count) comment](inflect: true)")
        case .lists: AttributedString(localized: "^[\(count) list](inflect: true) of posts")
        }
        return inflected(text)
    }

    private static func meaning(of reason: ImportOutline.Reason) -> String {
        switch reason {
        case .switchedOff: String(localized: "Your old website doesn't show them to visitors.")
        case .password: String(localized: "Everyone could open them in your new site. Copy what you need.")
        case .notPublished: String(localized: "These are drafts, posts for later and private posts. To import one, publish it on your old website and make a new file.")
        case .emptyPages: String(localized: "They have no text in the file. Your old website can fill such a page itself, for example with your posts or your products.")
        case .noText: String(localized: "Anglesite can't read them. Copy what you need.")
        case .missingParts: String(localized: "A part of them isn't in your file, and the rest comes. If your old website gave you more files, choose all of them.")
        case .askedNotTo: String(localized: "Your old website asks programs not to open them. Copy what you need.")
        case .locked: String(localized: "They ask for a password or a sign-in. Copy what you need.")
        case .noAnswer: String(localized: "Your old website didn't show them. Look if they still work.")
        case .tooMany: String(localized: "Your old website has more pages than Anglesite can copy.")
        case .notCopiedYet: String(localized: "The copy stopped before them.")
        case .otherSite: String(localized: "They aren't pages of your own website.")
        case .notAPage: String(localized: "They are files, or pages that are too large.")
        case .partOfTheProgram: String(localized: "Your old website makes them itself, and they have nothing of yours.")
        case .products, .events: String(localized: "Anglesite doesn't import them yet. Copy what you need.")
        case .orders: String(localized: "Save them before you close your old website.")
        case .notInSquarespaceFile: String(localized: "Squarespace doesn't put them in its file. Copy what you need. If you have another blog, make a file for it too.")
        case .messages: String(localized: "Save them before you close your old website if you want to keep them.")
        case .files: String(localized: "Anglesite doesn't import files of these kinds. Links to them still open your old website, so save the files before you close it.")
        case .menuLinks: String(localized: "Your new site doesn't have their pages.")
        case .otherContent: String(localized: "A plugin of your old website made them. Copy what you need.")
        case .forms: String(localized: "Their answers go to your old website, so make the forms again in your new site.")
        case .comments: String(localized: "Save them before you close your old website if you want to keep them.")
        case .lists: String(localized: "Your new site makes its own lists.")
        }
    }

    private static func names(_ names: [String], of count: Int) -> String {
        var shown = names.prefix(nameLimit).map(DisplayString.safe)
        if count > shown.count { shown.append(String(localized: "\(count - shown.count) more")) }
        return shown.formatted(.list(type: .and))
    }

    private static func inflected(_ string: AttributedString) -> String { String(string.characters) }
}
