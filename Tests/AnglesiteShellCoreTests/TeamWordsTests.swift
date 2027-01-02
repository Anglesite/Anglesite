import Foundation
import Testing
@testable import AnglesiteCore
@testable import AnglesiteShellCore

private let sources = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "Sources")

@Suite("The words for a site that several people edit")
struct TeamWordsTests {
    /// The Mac app has its words in its own files, where Xcode finds them for the String Catalog.
    @Test("are the same as the Mac app's, but for the names of the computer and of its cloud")
    func matchTheMac() throws {
        /// The code in a text, such as `\(name)`, has other names in the other app.
        func plain(_ code: String) -> String { code.replacing(/\\\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\)/, with: "%") }
        let app = try ["JoinSiteView", "SharedSiteStatusView", "SharedSitePublishSheetView", "SharedSiteQuestionsView", "SharedSiteModels+Mac",
                       "OwnerFacingCopy", "BlockedDeploySheetView", "AllowPhoneNumberButton"]
            .map { plain(try String(contentsOf: sources.appending(path: "AnglesiteApp/\($0).swift"), encoding: .utf8)) }.joined()
        let words = plain(try String(contentsOf: sources.appending(path: "AnglesiteShellCore/TeamWords.swift"), encoding: .utf8))
        // The times are the only words that the Mac has from the system.
        let own = try #require(words.range(of: "// MARK: The status")).lowerBound
        let code = words[own...].split(separator: "\n").filter { !$0.contains("///") && !$0.contains("// ") }.joined(separator: "\n")
        let texts = code.matches(of: /"([^"\n]{4,})"/).map { String($0.1) }
        #expect(texts.count > 100)
        for text in texts where !["this Mac", "this PC"].contains(text) {
            let onMac = text.replacing("this PC", with: "this Mac").replacing("OneDrive", with: "iCloud Drive")
            #expect(app.contains(onMac), "\(onMac)")
        }
    }

    @Test("a time is in the words of a person", arguments: [
        (30, "just now"), (-200, "just now"), (60, "1 minute ago"), (3_000, "50 minutes ago"), (7_300, "2 hours ago"),
        (18_000, "5 hours ago"), (86_400, "yesterday"), (3 * 86_400, "3 days ago"),
    ])
    func times(seconds: Double, words: String) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        // Two hours after midnight, so that "5 hours ago" is the day before.
        let now = Date(timeIntervalSince1970: 1_798_855_200)
        #expect(TeamWords.ago(now.addingTimeInterval(-seconds), now: now, calendar: calendar) == words)
    }

    @Test("the status says the most important thing first")
    func status() {
        var status = SharedSiteSchedule.Status()
        #expect(TeamWords.title(of: status) == "Up to date with your team")
        let now = Date(timeIntervalSince1970: 1_798_855_200)
        status.newest = SharedCopyPublish(version: SharedCopyVersion(String(repeating: "a", count: 40))!, author: "Ben", date: now, message: "May")
        status.subject = .page("About")
        #expect(TeamWords.title(of: status, now: now) == "Ben changed “About”, just now")
        status.problem = "offline"
        #expect(TeamWords.title(of: status) == "Couldn't check for changes")
        status.isWaiting = true
        #expect(TeamWords.title(of: status) == "Changes wait")
        #expect(TeamWords.title(hasChanges: true, live: .building) == "Changes not published")
        #expect(TeamWords.title(hasChanges: true, live: .failed(report: nil)) == "Not live")
        #expect(TeamWords.title(hasChanges: false, live: nil) == "No changes to publish")
    }

    @Test("a question names the page, the people and the button")
    func question() {
        func question(author: String?, text: String?) -> SharedSiteQuestion {
            SharedSiteQuestion(
                path: "src/pages/index.md", page: "Home", place: ["body", "opening-hours"],
                ours: .init(text: "June", contents: nil, date: nil, author: nil), theirs: .init(text: text, contents: nil, date: nil, author: author),
                canKeepBoth: true, index: 0)
        }
        let one = question(author: "Ben", text: nil)
        #expect(TeamWords.title(of: [one]) == "You and Ben changed the same text")
        #expect(TeamWords.title(of: [one, question(author: nil, text: "May")]) == "You and your team changed the same text")
        #expect(TeamWords.place(of: one) == "On Home, opening hours")
        #expect(TeamWords.use([one], [one.id: .theirs]) == "Use Ben's" && TeamWords.use([one, one], [:]) == "Use These Texts")
        #expect(TeamWords.owner(of: one.theirs, isOurs: false) == "Ben, published" && TeamWords.content(of: one.theirs, text: nil) == "Deleted")
    }

    @Test("a finding has its page, its technical text and its repair")
    func finding() {
        let phone = TeamWords.finding(.init(
            category: .piiPhone, message: "Possible phone found", file: "dist/contact/index.html",
            location: .init(line: 20, column: 4, excerpt: "•••-•••-••42"), fix: .allowPhone))
        #expect(phone.title == "A phone number" && phone.page == "/contact/" && phone.repair == .allowPhone(excerpt: "•••-•••-••42"))
        #expect(phone.detail?.hasPrefix("Possible phone found\n") == true)
        let key = TeamWords.finding(.init(category: .exposedToken, message: "Possible AWS key exposed", file: "src/pages/about.astro"))
        #expect(key.title == "A password or access key" && key.page == "/about" && key.repair == nil)
        let restored = TeamWords.finding(.init(category: .appOwnedScriptRestored, message: "It is back.", file: "scripts/a.ts"))
        #expect(restored.consequence == "It is back." && restored.detail == nil)
    }

    @Test("the program's folder has the template and the version, and a closed site has no safety check")
    func parts() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "parts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder.appending(path: "Template/scripts"), withIntermediateDirectories: true)
        #expect(ShellModel.version(programFolder: folder) == nil)
        try Data("0.1.0\r\n".utf8).write(to: folder.appending(path: "version.txt"))
        try Data().write(to: folder.appending(path: "Template/scripts/themes.ts"))
        #expect(ShellModel.version(programFolder: folder) == "0.1.0")
        #expect(ShellModel.template(programFolder: folder)?.path == folder.appending(path: "Template").path)
        #expect(await ShellModel(makeRuntime: { _ in fatalError("no site opens") }).safetyCheck() == nil)
    }
}
