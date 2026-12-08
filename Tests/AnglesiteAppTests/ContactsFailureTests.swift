import Testing
import Foundation
import AnglesiteCore
@testable import AnglesiteAppCore

/// The Contacts pane's and the screening model's failure copy (#2292): each summary names what
/// happened, what is safe, and a next step, and never quotes the thrown error, which stays in
/// `detail`.
@Suite("ContactsFailure and KevModelFailure (#2292)")
struct ContactsFailureTests {
    private struct Boom: LocalizedError {
        var errorDescription: String? { "The file “contacts.json” couldn’t be saved in the folder “Config”." }
    }

    @Test("contact write failures keep the raw reason for Show Details only")
    func writeCopy() {
        let add = ContactsFailure.add("Alice", Boom())
        #expect(add.summary
            == "Anglesite couldn't add “Alice” to your contacts. Your other contacts are unchanged. Click Add Contact… to try again.")
        #expect(!add.summary.contains("contacts.json"))
        #expect(add.detail?.contains("contacts.json") == true)

        #expect(ContactsFailure.update("Alice", Boom()).summary
            == "Anglesite couldn't save your changes to “Alice”. The contact is unchanged. Choose Edit… on the contact to try again.")
        #expect(ContactsFailure.remove("Alice", Boom()).summary
            == "Anglesite couldn't delete “Alice”. It is still in your contacts. Choose Delete on the contact to try again.")
        #expect(ContactsFailure.scan(Boom()).summary
            == "Anglesite couldn't search your Contacts. Your contacts list is unchanged. Click Find in Contacts… to try again.")
    }

    @Test("a contact with no name is named by its web address")
    func label() {
        let me = URL(string: "https://alice.example/")!
        #expect(ContactsFailure.label(displayName: "  ", me: me) == "alice.example")
        #expect(ContactsFailure.label(displayName: "Alice", me: me) == "Alice")
    }

    @Test("screening model failures say what is safe only when it is known")
    func screeningModelCopy() {
        let download = KevModelFailure.download(Boom())
        #expect(download.summary
            == "Anglesite couldn't download the screening model. Nothing was installed. Check your internet connection, then click Try Again.")
        #expect(download.detail?.contains("contacts.json") == true)

        #expect(KevModelFailure.download(KevModelDownloadError.fetchFailed("https://example.invalid/a")).summary
            == "Anglesite couldn't download the screening model. Nothing was installed. Check your internet connection, then click Try Again.")
        let full = KevModelFailure.download(
            KevModelDownloadError.insufficientDiskSpace(required: 1_000_000_000, available: 10))
        let size = ByteCountFormatter.string(fromByteCount: 1_000_000_000, countStyle: .file)
        #expect(full.summary
            == "Your Mac doesn't have enough free space for the screening model (\(size)). Nothing was installed. Free up some space, then click Try Again.")
        #expect(KevModelFailure.download(KevModelDownloadError.fileDigestMismatch(path: "model.safetensors")).summary
            == "Anglesite couldn't download the screening model. Nothing was installed. Click Try Again.")

        #expect(KevModelFailure.remove(Boom()).summary
            == "Anglesite couldn't remove the screening model. Click Try Again.")

        let noLocation = KevModelFailure.noInstallLocation
        #expect(noLocation.summary == "Anglesite couldn't download the screening model. Nothing was installed.")
        #expect(noLocation.detail != nil)
    }
}
