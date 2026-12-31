import Foundation
import Testing
import AnglesiteTestSupport
@testable import AnglesiteCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The storage for messages on Cloudflare, with what the site's Worker staged there.
private actor StagedMessages {
    private(set) var staged: [InboxKVClient.Submission]
    /// Whether Cloudflare refuses to delete.
    private let keepsAll: Bool

    init(_ staged: [InboxKVClient.Submission], keepsAll: Bool = false) {
        self.staged = staged
        self.keepsAll = keepsAll
    }

    func respond(to request: URLRequest) -> (Data, HTTPURLResponse) {
        let path = request.url!.path
        let id = String(path.components(separatedBy: "/values/inbox:").last ?? "")
        if request.httpMethod == "DELETE" {
            if keepsAll { return answer(Data(), 500) }
            staged.removeAll { $0.id == id }
            return answer(Data(#"{"success": true}"#.utf8))
        }
        if path.hasSuffix("/keys") {
            let names = staged.map { ["name": "inbox:\($0.id)"] }
            return answer(try! JSONSerialization.data(withJSONObject: ["success": true, "result": names]))
        }
        guard let message = staged.first(where: { $0.id == id }) else { return answer(Data(), 404) }
        return answer(try! JSONEncoder().encode(message))
    }

    private func answer(_ data: Data, _ status: Int = 200) -> (Data, HTTPURLResponse) {
        let url = URL(string: "https://api.cloudflare.com/")!
        return (data, HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    nonisolated var client: InboxKVClient {
        InboxKVClient(accountID: "acct", namespaceID: "ns", apiToken: "token") { await self.respond(to: $0) }
    }
}

@Suite("Messages from the site's form")
struct FormMessagesTests {
    private static func message(
        _ id: String, subject: String = "Hello", from: String = "visitor@example.com", at time: String = "2026-12-30T10:00:00Z"
    ) -> InboxKVClient.Submission {
        .init(id: id, subject: subject, from: from, message: "Do you have it in blue?\n\nThanks", receivedAt: time)
    }

    /// A new site package, with a `Config/` and a `Source/`.
    private static func withSite(
        isolation: isolated (any Actor)? = #isolation,
        _ body: (_ config: URL, _ source: URL) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("form-messages-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let config = root.appendingPathComponent("Config", isDirectory: true)
        let source = root.appendingPathComponent("Source", isDirectory: true)
        for folder in [config, source] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try await body(config, source)
    }

    private static func files(in folder: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? ["can't be read"]
    }

    // MARK: - The files

    @Test("a message comes back from its file as the visitor wrote it, the newest first")
    func roundTrip() async throws {
        try await Self.withSite { config, _ in
            let store = FormMessageStore(configDirectory: config)
            #expect(store.messages().isEmpty)
            let old = Self.message("a1", subject: #"A "quote" / 日本語"#, at: "2026-12-29T10:00:00Z")
            let new = Self.message("b2")
            try store.save(old)
            try store.save(new)
            try store.save(new)
            #expect(store.messages() == [new, old])

            try store.delete(id: "b2")
            try store.delete(id: "b2")
            #expect(store.messages() == [old])
        }
    }

    @Test("a file has one shape, so that a later version of the app can read it")
    func fileFormat() async throws {
        try await Self.withSite { config, _ in
            try FormMessageStore(configDirectory: config).save(Self.message("a1"))
            let text = try String(contentsOf: config.appendingPathComponent("messages/a1.json"), encoding: .utf8)
            #expect(text == """
                {
                  "from" : "visitor@example.com",
                  "id" : "a1",
                  "message" : "Do you have it in blue?\\n\\nThanks",
                  "receivedAt" : "2026-12-30T10:00:00Z",
                  "subject" : "Hello"
                }
                """)
        }
    }

    @Test("the answers to an owner's form stay as the Worker wrote them")
    func ownerFormAnswers() async throws {
        try await Self.withSite { config, _ in
            let staged = Data(#"""
                {"id": "a1", "receivedAt": "2026-12-30T10:00:00Z", "form": "volunteer", "subject": "Volunteer sign-up",
                 "from": "noor@example.com", "message": "How do you want to help?\nBeds", "answers": [
                    {"field": "mail", "label": "Your email", "value": "noor@example.com"},
                    {"field": "help", "label": "How do you want to help?", "value": ["Beds"]},
                    {"field": "ok", "label": "Keep my details.", "value": false}]}
                """#.utf8)
            let message = try JSONDecoder().decode(InboxKVClient.Submission.self, from: staged)
            #expect(message.form == "volunteer")
            #expect(message.answers == [
                FormAnswer(field: "mail", label: "Your email", value: .text("noor@example.com")),
                FormAnswer(field: "help", label: "How do you want to help?", value: .choices(["Beds"])),
                FormAnswer(field: "ok", label: "Keep my details.", value: .checked(false)),
            ])
            let store = FormMessageStore(configDirectory: config)
            try store.save(message)
            #expect(store.messages() == [message])
        }
    }

    @Test("an id can't name a file in another folder", arguments: ["../../Source/index", "/etc/x", "..", "", "a\\b", "é"])
    func unsafeID(id: String) async throws {
        try await Self.withSite { config, source in
            let store = FormMessageStore(configDirectory: config)
            try store.save(Self.message(id))
            #expect(Self.files(in: store.folder).count == 1)
            #expect(Self.files(in: source).isEmpty)
            #expect(store.messages().map(\.id) == [id])
            try store.delete(id: id)
            #expect(store.messages().isEmpty)
            #expect(Self.files(in: source).isEmpty)
        }
    }

    // MARK: - From Cloudflare

    @Test("a pull moves the messages to Config, and none to Source")
    func pull() async throws {
        try await Self.withSite { config, source in
            let cloud = StagedMessages([Self.message("a1"), Self.message("b2")])
            #expect(await InboxSubmissionSync.pull(client: cloud.client, configDirectory: config) == .received(2))
            #expect(Set(FormMessageStore(configDirectory: config).messages().map(\.id)) == ["a1", "b2"])
            #expect(await cloud.staged.isEmpty)
            #expect(Self.files(in: source).isEmpty)
            #expect(await InboxSubmissionSync.pull(client: cloud.client, configDirectory: config) == .received(0))
        }
    }

    @Test("a message that can't be written stays on Cloudflare")
    func writeFails() async throws {
        try await Self.withSite { config, _ in
            // A file where the folder has to be.
            try Data().write(to: config.appendingPathComponent(FormMessageStore.folderName))
            let cloud = StagedMessages([Self.message("a1")])
            #expect(await InboxSubmissionSync.pull(client: cloud.client, configDirectory: config) == .received(0, failed: 1))
            #expect(await cloud.staged.map(\.id) == ["a1"])
        }
    }

    @Test("a message that Cloudflare keeps arrives again as the same one")
    func deleteFails() async throws {
        try await Self.withSite { config, _ in
            let cloud = StagedMessages([Self.message("a1")], keepsAll: true)
            for _ in 0..<2 {
                #expect(await InboxSubmissionSync.pull(client: cloud.client, configDirectory: config) == .received(1))
            }
            #expect(FormMessageStore(configDirectory: config).messages().count == 1)
        }
    }

    @Test("an entry that can't be read is counted, and one that is gone isn't", arguments: [(500, 1), (404, 0)])
    func unreadable(status: Int, failed: Int) async throws {
        try await Self.withSite { config, _ in
            let client = InboxKVClient(accountID: "acct", namespaceID: "ns", apiToken: "token") { request in
                let isList = request.url!.path.hasSuffix("/keys")
                let http = HTTPURLResponse(
                    url: request.url!, statusCode: isList ? 200 : status, httpVersion: nil, headerFields: nil)!
                return (Data(#"{"success": true, "result": [{"name": "inbox:a1"}]}"#.utf8), http)
            }
            #expect(await InboxSubmissionSync.pull(client: client, configDirectory: config) == .received(0, failed: failed))
        }
    }

    @Test("a deleted message's id stays while Cloudflare lists it, and for a day after")
    func deletedIDs() async throws {
        try await Self.withSite { config, _ in
            let store = FormMessageStore(configDirectory: config)
            for id in ["a1", "b2"] {
                try store.save(Self.message(id))
                try store.delete(id: id)
                #expect(try !store.save(Self.message(id)))
            }
            store.forgetDeletedIDs(except: [])
            #expect(Set(Self.files(in: store.folder)) == ["a1.deleted", "b2.deleted"])
            store.forgetDeletedIDs(except: ["b2"], now: Date(timeIntervalSinceNow: 2 * FormMessageStore.deletedIDLifetime))
            #expect(Self.files(in: store.folder) == ["b2.deleted"])
            #expect(store.messages().isEmpty)
        }
    }

    @Test("a refused list isn't an empty one")
    func unreachable() async throws {
        try await Self.withSite { config, _ in
            let client = InboxKVClient(accountID: "acct", namespaceID: "ns", apiToken: "token") { request in
                (Data("no".utf8), HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!)
            }
            #expect(await InboxSubmissionSync.pull(client: client, configDirectory: config) == .unreachable)
        }
    }

    // MARK: - What the owner sees

    @Test("the menu item is there for a site with a form or with messages")
    @MainActor
    func availability() async throws {
        try await Self.withSite { config, _ in
            let model = FormMessagesModel { _ in .notConfigured }
            model.configure(configDirectory: config)
            await model.refresh(settings: SiteSettings())
            #expect(!model.isAvailable)
            await model.refresh(settings: SiteSettings(inboxCaptureEnabled: true))
            #expect(model.isAvailable)
            // Inbox Capture is off again, and messages can still wait on Cloudflare.
            await model.refresh(settings: SiteSettings(
                provisionedWorkerResources: .init(inboxKVNamespaceID: "ns"), inboxCaptureEnabled: false))
            #expect(model.isAvailable)
            await model.refresh(settings: nil)
            #expect(!model.isAvailable)
            try FormMessageStore(configDirectory: config).save(Self.message("a1"))
            await model.refresh(settings: nil)
            #expect(model.isAvailable)
        }
    }

    @Test("a check shows the new messages, and a deleted one doesn't come back")
    @MainActor
    func checkAndDelete() async throws {
        try await Self.withSite { config, _ in
            // Cloudflare can still list a message for a minute after it is gone.
            let cloud = StagedMessages([Self.message("a1"), Self.message("b2")], keepsAll: true)
            let model = FormMessagesModel { await InboxSubmissionSync.pull(client: cloud.client, configDirectory: $0) }
            await model.check()
            #expect(model.lastCheck == nil, "no site is open")
            model.configure(configDirectory: config)
            await model.check()
            #expect(model.messages.map(\.id) == ["b2", "a1"])
            #expect(model.lastCheck == .received(2))

            await model.delete(Self.message("b2"))
            #expect(model.deleteFailure == nil)
            #expect(model.messages.map(\.id) == ["a1"])
            await model.check()
            #expect(model.messages.map(\.id) == ["a1"])
            #expect(FormMessageStore(configDirectory: config).messages().map(\.id) == ["a1"])
        }
    }

    @Test("a message that is deleted while a check runs doesn't come back")
    @MainActor
    func deleteDuringCheck() async throws {
        try await Self.withSite { config, _ in
            let cloud = StagedMessages([Self.message("a1")], keepsAll: true)
            try FormMessageStore(configDirectory: config).save(Self.message("a1"))
            let (started, start) = AsyncStream.makeStream(of: Void.self)
            let (goOn, release) = AsyncStream.makeStream(of: Void.self)
            let model = FormMessagesModel { config in
                start.finish()
                for await _ in goOn {}
                return await InboxSubmissionSync.pull(client: cloud.client, configDirectory: config)
            }
            model.configure(configDirectory: config)
            let check = Task { await model.check() }
            for await _ in started {}
            await model.delete(Self.message("a1"))
            release.finish()
            await check.value
            #expect(model.lastCheck == .received(0))
            #expect(model.messages.isEmpty)
            #expect(FormMessageStore(configDirectory: config).messages().isEmpty)
        }
    }

    @Test("Reply writes to the visitor alone")
    func reply() {
        #expect(FormMessagesModel.replyURL(to: Self.message("a1", subject: "Price & size?\nBcc: x"))?.absoluteString
            == "mailto:visitor@example.com?subject=Re:%20Price%20%26%20size?%20Bcc:%20x")
        for from in ["Kim", "", "a@example.com,b@example.com", "a,b@example.com", "a@example.com?bcc=b", "a@example.com&cc=b", "a b@example.com"] {
            #expect(FormMessagesModel.replyURL(to: Self.message("a1", from: from)) == nil, "\(from)")
        }
    }

    @Test("the time that the Worker writes can be read", arguments: ["2026-12-30T10:00:00Z", "2026-12-30T10:00:00.000Z"])
    func date(text: String) {
        #expect(FormMessagesModel.date(of: Self.message("a1", at: text)) == Date(timeIntervalSince1970: 1_798_624_800))
        #expect(FormMessagesModel.date(of: Self.message("a1", at: "today")) == nil)
    }

    // MARK: - The owner's forms (#2946)

    private static func answered(
        _ id: String, form: String = "volunteer", at time: String = "2026-12-30T10:00:00Z", _ answers: [FormAnswer]
    ) -> InboxKVClient.Submission {
        .init(id: id, subject: "Volunteer sign-up", from: "", message: "", receivedAt: time, form: form, answers: answers)
    }

    @Test("an export has a column for each question, also for one that the owner deleted")
    func export() {
        let form = SiteForm(id: "volunteer", name: "Volunteers", fields: [
            .init(id: "ok", type: .checkbox, label: "Keep my details."),
            .init(id: "help", type: .choices, label: "How can you help?", options: ["Beds", "Sale"]),
        ])
        let csv = FormAnswersCSV(received: "Received", yes: "Yes", no: "No", timeZone: TimeZone(secondsFromGMT: 0)!)
        #expect(csv.text([
            Self.answered("b2", [
                .init(field: "help", label: "Help?", value: .choices(["Beds", "Sale"])),
                .init(field: "ok", label: "Keep my details.", value: .checked(true)),
            ]),
            Self.answered("a1", at: "2026-12-29T09:05:00Z", [
                .init(field: "old", label: "Say \"hi\"", value: .text("Hi,\nNoor")),
                .init(field: "ok", label: "Keep my details.", value: .checked(false)),
            ]),
        ], form: form) == "\u{FEFF}" + """
            "Received","Keep my details.","How can you help?","Say ""hi""\"
            "2026-12-30 10:00","Yes","Beds, Sale",""
            "2026-12-29 09:05","No","","Hi,\nNoor"

            """.replacingOccurrences(of: "\"\n", with: "\"\r\n"))
        // The contact form from before the owner's forms.
        #expect(csv.text([Self.message("a1", subject: "Seeds", from: "sam@example.com")], form: nil).contains(
            "\"Your email\",\"Subject\",\"Message\"\r\n\"2026-12-30 10:00\",\"sam@example.com\",\"Seeds\","))
    }

    @Test("a spreadsheet can't run an answer", arguments: [
        ("=1+1", "'=1+1"), ("+1 408 555 0100", "'+1 408 555 0100"), ("-5", "'-5"), ("@SUM(A1)", "'@SUM(A1)"),
        ("＝1", "'＝1"), ("\t=1", "'\t'=1"), ("\r=1", "'\r'=1"), ("  =1", "  '=1"), ("\"=1", "\"\"'=1"),
        ("a;=1", "a;'=1"), ("a\n=1", "a\n'=1"), ("a;\"=1", "a;\"\"'=1"), ("a\r\n@x", "a\r\n'@x"),
        ("1+1=2", "1+1=2"), ("a, -5", "a, -5"), ("me@example.com", "me@example.com"), ("", ""),
    ])
    func formulas(answer: String, cell: String) {
        #expect(FormAnswersCSV.cell(answer) == "\"\(cell)\"")
    }

    @Test("messages are deleted only after the time that their form keeps them")
    @MainActor
    func timeLimit() async throws {
        try await Self.withSite { config, source in
            let store = FormMessageStore(configDirectory: config)
            func ago(_ days: Double) -> String { Date(timeIntervalSinceNow: -days * 86_400).ISO8601Format() }
            for message in [
                Self.answered("old", at: ago(100), []), Self.answered("new", at: ago(80), []),
                Self.answered("other", form: "other", at: ago(1000), []), Self.answered("noDate", at: "?", []),
                Self.message("contact", at: ago(1000)),
            ] { try store.save(message) }
            let forms = SiteFormsStore(sourceDirectory: source)
            var form = SiteForm(id: "volunteer", name: "Volunteers", fields: [.init(type: .text, label: "Name")])

            let model = FormMessagesModel { _ in .notConfigured }
            model.configure(configDirectory: config)
            _ = try forms.save([form])
            await model.refresh(settings: nil)
            #expect(model.messages.count == 5)

            form.deleteAfterMonths = 3
            // A file that can't be read deletes nothing.
            try Data("[".utf8).write(to: source.appendingPathComponent(SiteFormsStore.path))
            await model.refresh(settings: nil)
            #expect(model.messages.count == 5)

            let editor = SiteFormsModel()
            _ = try forms.save([form])
            editor.configure(sourceDirectory: source, configDirectory: config)
            await editor.load()
            #expect(await editor.messagesOlder(than: 3) == 1)
            #expect(await editor.messagesOlder(than: 2) == 2)

            await model.refresh(settings: nil)
            #expect(Set(model.messages.map(\.id)) == ["new", "other", "noDate", "contact"])
            #expect(Set(store.messages().map(\.id)) == ["new", "other", "noDate", "contact"])
        }
    }

    @Test("the filter has each form that sent a message, by its name now")
    @MainActor
    func filter() async throws {
        try await Self.withSite { config, source in
            let store = FormMessageStore(configDirectory: config)
            for message in [Self.answered("a1", []), Self.answered("b2", form: "gone", []), Self.message("c3")] { try store.save(message) }
            _ = try SiteFormsStore(sourceDirectory: source).save([.init(id: "volunteer", name: "Helpers", fields: [])])
            let model = FormMessagesModel { _ in .notConfigured }
            model.configure(configDirectory: config)
            await model.check()
            #expect(model.senders == [
                .init(id: "contact", name: "Contact"), .init(id: "volunteer", name: "Helpers"), .init(id: "gone", name: "Volunteer sign-up"),
            ])
            #expect(model.shownMessages.count == 3)
            model.filter = "volunteer"
            #expect(model.shownMessages.map(\.id) == ["a1"])
            await model.delete(Self.answered("a1", []))
            await model.check()
            #expect(model.filter == nil)
        }
    }
}
