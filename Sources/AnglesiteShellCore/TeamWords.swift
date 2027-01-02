import AnglesiteCore
import Foundation

/// The words for a site that several people edit, in the shells that have no String Catalog yet: joining a
/// site, the team's status, Publish, and the questions about a text that two people changed. They are the
/// Mac app's English words, and a test compares them.
public enum TeamWords {
    // MARK: Times

    /// A time near now as a person says it, such as "5 minutes ago". Foundation has this only on Apple's
    /// systems.
    static func ago(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let minutes = Int(now.timeIntervalSince(date) / 60)
        func some(_ count: Int, _ unit: String) -> String { "\(count) \(unit)\(count == 1 ? "" : "s") ago" }
        // The clock of a teammate's computer can be some minutes ahead.
        if minutes < 1 { return "just now" }
        if minutes < 60 { return some(minutes, "minute") }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days == 0 || minutes < 360 { return some(minutes / 60, "hour") }
        return days == 1 ? "yesterday" : some(days, "day")
    }

    /// A size, such as "3.4 MB".
    public static func size(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file)) }

    // MARK: The status

    /// The team's part of the command bar: who changed what last, and if this person's copy has it.
    public static func title(of status: SharedSiteSchedule.Status, now: Date = .now) -> String {
        if status.needsNewerApp { return "Update Anglesite" }
        if status.isWaiting { return "Changes wait" }
        if status.problem != nil { return "Couldn't check for changes" }
        guard let publish = status.newest else { return "Up to date with your team" }
        let name = publish.author.isEmpty ? "A teammate" : publish.author
        let time = ago(publish.date, now: now)
        return switch status.subject {
        case .page(let page)?: "\(name) changed “\(page)”, \(time)"
        case .pages(let count)?: "\(name) changed \(count) pages, \(time)"
        case .site?, nil: "\(name) changed the site, \(time)"
        }
    }

    public static func explanation(of status: SharedSiteSchedule.Status) -> String {
        if status.needsNewerApp { return newerAppStatus }
        if status.isWaiting { return waiting }
        return status.problem == nil ? upToDate : problem
    }

    static let newerAppStatus = "A teammate has a newer version of Anglesite. You can go on with your pages. Update Anglesite to get its new functions for this site."
    static let waiting = "Your team has changes for this site. They come in when you stop typing."
    static let problem = "Your work is saved on this PC. Anglesite tries again each minute and gets your team's changes when it can."
    static let upToDate = "Your copy has everything that your team published."
    /// Below the explanation, when two people changed the same text.
    public static let sameText = "You and a teammate changed the same text. Yours stays in your copy, and Anglesite asks which one to keep when you publish."

    public static func checked(_ date: Date, now: Date = .now) -> String { "Last checked \(ago(date, now: now))" }

    // MARK: The publish status

    /// What the command bar says about this person's own changes.
    public static func title(hasChanges: Bool, live: SharedSiteLiveState?) -> String {
        if case .failed = live { return "Not live" }
        if hasChanges { return "Changes not published" }
        return switch live {
        case .building: "Going live…"
        case .live: "Live"
        case .failed, .unknown, nil: "No changes to publish"
        }
    }

    public static func explanation(hasChanges: Bool, live: SharedSiteLiveState?) -> String {
        if case .failed = live { return "Visitors don't see your last publish yet. Click to see why." }
        if hasChanges { return "You have changes that only you can see. Click to publish them." }
        return switch live {
        case .building: "Cloudflare builds the site with your changes. This takes some minutes."
        case .live: "Visitors see your last publish"
        case .unknown: "Everything you changed is published. Anglesite can't see if visitors have it already."
        case .failed, nil: "Everything you changed is published"
        }
    }

    public static let notLiveTitle = "Your changes aren't live"
    public static let notLive = [
        "Cloudflare couldn't build the site with your changes, so visitors still see the version before. Nothing is lost: your team has your changes.",
        "Correct the page that you changed last, then publish again. If you don't see what is wrong, send the report to the person who has the Cloudflare account.",
    ]

    // MARK: Publish

    public static let publishTitle = "Publish your changes?"
    public static let onlyYours = "Only your changes go public. Your teammates' changes stay with them until they publish."
    public static let messageTitle = "What did you change?"
    public static let messageExample = "New dates for the spring classes"
    public static let messageReaders = "Your team sees this with your name."
    public static let nothingToSend = "Everything you changed is published already."
    public static let newerApp = "A teammate has a newer version of Anglesite, and this one can't check the site. Update Anglesite, then publish. Your changes are saved."
    public static let published = "Your changes are published"

    public static func step(_ step: SharedSitePublisher.Step) -> String {
        switch step {
        case .gettingChanges: "Getting your team's changes…"
        case .checking: "Checking your site…"
        case .sending: "Publishing…"
        }
    }

    /// One line of the list of changes.
    public static func text(of item: SharedSitePublisher.Review.Item) -> (title: String, detail: String) {
        switch item {
        case .page(let name, .added): (name, "New")
        case .page(let name, .deleted): (name, "Deleted")
        case .page(let name, .changed): (name, "Changed")
        case .media: ("Pictures and files", "Changed")
        case .wholeSite: ("Design, menus or settings", "Can change all pages")
        case .app: ("Anglesite's own files", "Kept up to date by Anglesite")
        }
    }

    /// For the site's history, when the person writes nothing.
    public static func fallbackMessage(_ review: SharedSitePublisher.Review) -> String {
        for case .page(let name, _) in review.items { return "Changed “\(name)”" }
        return "Changed the site"
    }

    /// Why nothing was published.
    public static func failure(_ failure: SharedSitePublishModel.Failure) -> OwnerFailure {
        switch failure {
        case .notChecked(let detail):
            .init(summary: "Anglesite's safety check couldn't run, so nothing was published. Your changes are saved. When the preview shows, try again.", detail: detail)
        case .notSent(let detail):
            .init(summary: "Anglesite couldn't publish your changes. They are saved on this PC. Check your internet connection, then try again.", detail: detail)
        }
    }

    // MARK: The same text

    public static func title(of questions: [SharedSiteQuestion]) -> String {
        let names = Set(questions.map(\.theirs.author))
        if names.count == 1, let name = names.first ?? nil { return "You and \(name) changed the same text" }
        return "You and your team changed the same text"
    }

    /// The button that takes what is chosen.
    public static func use(_ questions: [SharedSiteQuestion], _ choices: [SharedSiteQuestion.ID: SharedTextMerge.Choice]) -> String {
        guard questions.count == 1, let question = questions.first else { return "Use These Texts" }
        return switch choices[question.id] ?? question.suggestion {
        case .ours: "Use Yours"
        case .theirs: question.theirs.author.map { "Use \($0)'s" } ?? "Use Your Teammate's"
        case .both: "Use Both"
        }
    }

    public static func place(of question: SharedSiteQuestion) -> String {
        let name = question.page ?? question.path
        guard let detail = question.place.last else { return "On \(name)" }
        return "On \(name), \(detail.replacing("-", with: " ").trimmingCharacters(in: .whitespaces))"
    }

    /// Whose text it is, and when it was written.
    public static func owner(of version: SharedSiteQuestion.Version, isOurs: Bool) -> String {
        let name = isOurs ? "Yours" : version.author ?? "Your teammate"
        let time = version.date?.formatted(date: version.date.map(Calendar.current.isDateInToday) == true ? .omitted : .abbreviated, time: .shortened)
        return [name, time, isOurs ? nil : "published"].compactMap { $0 }.joined(separator: ", ")
    }

    /// What a card of a question shows: the text, or what is in its place.
    public static func content(of version: SharedSiteQuestion.Version, text: String?) -> String {
        if version.isDeleted { return "Deleted" }
        return text ?? size(Int64(version.contents?.count ?? 0))
    }

    public static let both = "Both, one after the other"
    public static let otherText = "The other text stays in the site's history on this PC."

    // MARK: The safety check

    public static let blockedTitle = "Your changes weren't published"
    public static let blocked = "Anglesite's safety check found something that shouldn't go public. Nothing was published — your live site hasn't changed, and your edits are saved."
    public static let blockedNext = "Fix each item below, then publish again."

    /// What the safety check found, as a person should read it.
    public struct Finding: Equatable, Sendable {
        public let title: String
        public let consequence: String
        /// The address of the page that has it.
        public let page: String?
        /// The technical text.
        public let detail: String?
        public let repair: FindingRepair?
    }

    public static func finding(_ failure: PreDeployCheck.ScanFailure) -> Finding {
        let (title, consequence) = words(for: failure)
        let isRestored = failure.category == .appOwnedScriptRestored
        let place = failure.location.map { $0.detailLine(file: failure.file) } ?? failure.file
        var seen = Set<String>()
        let lines = [isRestored ? nil : failure.message, failure.detail, failure.remediation, isRestored ? nil : place]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && seen.insert($0).inserted }
        let page = failure.file.flatMap(PreDeployCheck.pageAddress(forPublishedFile:))
        return Finding(
            title: title, consequence: consequence, page: page, detail: lines.isEmpty ? nil : lines.joined(separator: "\n"),
            repair: FindingRepair(
                fix: failure.fix, file: failure.file, page: page, reveal: FindingReveal(category: failure.category, location: failure.location)))
    }

    private static func words(for failure: PreDeployCheck.ScanFailure) -> (String, String) {
        switch failure.category {
        case .piiEmail: ("A personal email address", "Anyone visiting your site could read it, and spammers collect addresses like this.")
        case .piiPhone: ("A phone number", "Anyone visiting your site could read it.")
        case .piiSSN: ("A Social Security number", "Anyone visiting your site could read it and use it to steal an identity.")
        case .exposedToken: ("A password or access key", "Anyone who found it could use it to get into your accounts.")
        case .thirdPartyScript: ("Tracking code from another company", "It would share what your visitors do on your site with that company.")
        case .keystaticRoute: ("Your editing pages", "The pages you use to edit your site would be open to everyone.")
        case .cspMisconfigured:
            ("Missing protection against harmful code", "Your site would lose the protection that stops other sites' code from running on your pages.")
        case .embedMediaHotlink:
            ("Media loaded from another service", "Embedded media would load straight from that service, which can track your visitors and may stop working if it's removed there.")
        case .wellKnownCollision:
            ("Two files for the same special address", "Apps and other sites look for this address, and with two files there, neither can be relied on.")
        case .anglesiteConfigInvalid:
            ("Your site's settings can't be read", "Anglesite can't check your site safely until its settings can be read.")
        case .restrictedContentInSource, .restrictedContentInDist:
            ("Content you limited to certain people", "It would be visible to everyone, not just the people you chose.")
        case .envFileInHistory:
            ("Passwords or keys in earlier versions", "Earlier saved versions of your site hold a settings file that can contain passwords or keys. Sending your site the usual way would send those versions too.")
        case .sharedFile:
            ("A file that your team can't get", "Its name or its size doesn't work on every computer of your team, so their copies would stop getting changes.")
        case .appOwnedScriptRestored: ("Safety check restored", failure.message)
        case .other:
            ("Something that shouldn't go public", "The safety check found a problem it can't describe more simply. Show Details says what it found.")
        }
    }

    /// The buttons of a finding, and what they say after that.
    public enum Repair {
        public static let allowNumber = "Allow This Number…"
        public static let allowExplanation = "Everyone can read a number that you allow, on every page of your site."
        public static let allowed = "Allowed. This number no longer stops a publish."
        public static let numberNotFound = "Anglesite couldn't find this number in your site's files. Choose Show the Page, then type the number there yourself or delete it."
        public static let numberNotAllowed = "Anglesite couldn't allow this number. Try again."
        public static let removeFile = "Remove It"
        public static let removed = "Fixed. The file stays on this PC, and Anglesite won't send it. If it holds passwords or keys that were backed up or published before, change them."
        public static let notRemoved = "Anglesite couldn't remove it. Show Details says how to fix it by hand."
    }

    // MARK: Join a site

    public static let joinTitle = "Join a Site"
    public static let signIn = "Your team keeps the site on GitHub. Sign in with the GitHub account that your team added to the site."
    public static let token = "Create a token on GitHub, then paste it here. It is a long password that only Anglesite uses. Anglesite keeps it on this PC."
    public static let createToken = "Create a Token on GitHub"
    /// The page of GitHub that makes a token with the one right that a team's site needs.
    public static let tokenPage = URL(string: "https://github.com/settings/tokens/new?scopes=repo&description=Anglesite")!
    public static let loading = "Getting your sites from GitHub…"
    public static let firstDownload = "You get a full copy on this computer. The first download can take some minutes. After that, only changes download."
    public static let checkingFiles = "Checking the files…"
    public static let isHere = "On this PC"

    public static func signedIn(_ login: String) -> String { "Signed in to GitHub as \(login)" }

    public static func noSites(_ login: String) -> String {
        "This account has no site that it can edit. Ask the person who made the site to add \(login) to it on GitHub, then try again."
    }

    public static func folder(_ url: URL) -> String {
        "The site goes in the folder \(url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? url.path)"
    }

    /// How much of a download is here.
    public static func progress(_ received: Int64, of size: Int64?) -> String {
        size.map { "\(self.size(received)) of about \(self.size($0))" } ?? self.size(received)
    }

    public static func failure(_ failure: JoinSiteModel.Failure) -> OwnerFailure {
        func copy(_ happened: String, _ next: String, _ detail: String) -> OwnerFailure {
            .init(summary: OwnerPhrasing.compose(happened: happened, safe: nil, next: next), detail: detail)
        }
        return switch failure {
        // The verifier's words are the Mac's.
        case .token(let message, let detail): .init(summary: message.replacing("this Mac", with: "this PC"), detail: detail)
        case .signInEnded: .init(summary: "GitHub doesn't accept the sign-in any more. Sign in again.", detail: nil)
        case .noConnection(let detail): copy("Anglesite couldn't reach GitHub.", "Check your internet connection, then try again.", detail)
        case .noList(let detail): copy("Anglesite couldn't get your sites from GitHub.", "Try again in a few minutes.", detail)
        case .folderInCloud(let path): .init(summary: "A site that a team edits can't be in OneDrive. Choose another folder.", detail: path)
        case .notOpened(let packageName, let detail):
            copy("The site is on this PC, but Anglesite couldn't open it.", "Choose File ▸ Open Site…, then choose “\(packageName)”.", detail)
        case .notASite: .init(summary: "This isn't a site that Anglesite can open. Ask the person who made it.", detail: nil)
        case .fileNames(let paths):
            .init(
                summary: "Some files in this site have names that don't work on every computer. Ask the person who made the site to rename them.",
                detail: paths.joined(separator: "\n"))
        case .notDownloaded(let detail):
            .init(summary: "Anglesite couldn't download the site. Check your internet connection and the free space on this PC, then try again.", detail: detail)
        }
    }
}
