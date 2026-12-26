import Testing
import Foundation
@testable import AnglesiteIntents
import AnglesiteCore

extension AppIntentsTests {
    @Suite("DomainIntents")
    struct DomainIntentsTests {
        @Test("ListDNSRecordsIntent summarizes the domain's records")
        func listSummarizes() async throws {
            let fake = FakeDomainOps(records: [
                DNSRecord(id: "r1", type: "MX", name: "example.com", content: "mail.example.com", ttl: 1, proxied: false),
            ])
            var intent = ListDNSRecordsIntent()
            intent.domain = "example.com"
            let dialog = await DomainOperationsOverride.$scoped.withValue(fake) {
                await intent.performForTesting()
            }
            #expect(dialog.contains("1 DNS record"))
            #expect(dialog.contains("Email routing"))
        }

        @Test("ListDNSRecordsIntent reports zero records in plain English")
        func listEmpty() async throws {
            let fake = FakeDomainOps(records: [])
            var intent = ListDNSRecordsIntent()
            intent.domain = "example.com"
            let dialog = await DomainOperationsOverride.$scoped.withValue(fake) {
                await intent.performForTesting()
            }
            #expect(dialog == "example.com has no DNS records.")
        }

        @Test("ListDNSRecordsIntent surfaces a failure")
        func listFails() async throws {
            let fake = FakeDomainOps(listError: .noToken)
            var intent = ListDNSRecordsIntent()
            intent.domain = "example.com"
            let dialog = await DomainOperationsOverride.$scoped.withValue(fake) {
                await intent.performForTesting()
            }
            // Owner copy from the shared failure dialog (#2292): it names the missing sign-in
            // and where to fix it.
            #expect(dialog == DomainDialogs.failed(.noToken, action: .list, domain: "example.com"))
            #expect(dialog.contains("signed in to Cloudflare"))
            #expect(dialog.contains("Publish Site"))
        }

        @Test("a sign-in that Cloudflare refuses points at Sign Out and Publish Site")
        func refusedSignIn() {
            // Settings can only sign out, and Publish Site asks only when no sign-in is stored.
            let dialog = DomainDialogs.failed(.cloudflare(.unauthorized), action: .add, domain: "example.com")
            #expect(dialog.contains("Sign out of Cloudflare in Anglesite's Settings"))
            #expect(dialog.contains("Publish Site"))
        }

        @Test("AddDNSRecordIntent adds the record and reports success")
        func addSucceeds() async throws {
            let fake = FakeDomainOps()
            var intent = AddDNSRecordIntent()
            intent.domain = "example.com"
            intent.type = "TXT"
            intent.name = "_atproto"
            intent.content = "did=did:plc:abc"
            intent.ttl = 1
            let dialog = await DomainOperationsOverride.$scoped.withValue(fake) {
                await intent.applyForTesting()
            }
            #expect(dialog.contains("Added"))
            #expect(fake.addedRecords.count == 1)
            #expect(fake.addedRecords.first?.name == "_atproto")
            #expect(fake.addedRecords.first?.priority == nil)
        }

        @Test("AddDNSRecordIntent threads priority through for MX records")
        func addMXWithPriority() async throws {
            let fake = FakeDomainOps()
            var intent = AddDNSRecordIntent()
            intent.domain = "example.com"
            intent.type = "MX"
            intent.name = "example.com"
            intent.content = "mail.example.com"
            intent.ttl = 1
            intent.priority = 10
            let dialog = await DomainOperationsOverride.$scoped.withValue(fake) {
                await intent.applyForTesting()
            }
            #expect(dialog.contains("Added"))
            #expect(fake.addedRecords.first?.priority == 10)
        }

        @Test("DeleteDNSRecordIntent deletes the record and reports success")
        func deleteSucceeds() async throws {
            let fake = FakeDomainOps()
            var intent = DeleteDNSRecordIntent()
            intent.domain = "example.com"
            intent.recordID = "r1"
            let dialog = await DomainOperationsOverride.$scoped.withValue(fake) {
                await intent.applyForTesting()
            }
            #expect(dialog.contains("Deleted"))
            #expect(fake.deletedRecordIDs == ["r1"])
        }

        private static let mail = DNSRecord(
            id: "r1", type: "MX", name: "example.com", content: "mail.example.com", ttl: 1, proxied: false)

        /// Runs the full delete, with the lookup and the question, and returns the deleted ids.
        private func deleted(
            _ recordID: String, from fake: FakeDomainOps, answer: ConfirmationDecision
        ) async throws -> [String] {
            try await DomainOperationsOverride.$scoped.withValue(fake) {
                try await ConfirmationOverride.$scoped.withValue(answer) {
                    var intent = DeleteDNSRecordIntent()
                    intent.domain = "example.com"
                    intent.recordID = recordID
                    _ = try await intent.perform()
                }
            }
            return fake.deletedRecordIDs
        }

        @Test("DeleteDNSRecordIntent deletes only a record it can name, and only on a yes (#2755)")
        func deleteAsks() async throws {
            #expect(try await deleted("r1", from: FakeDomainOps(records: [Self.mail]), answer: .confirm) == ["r1"])
            #expect(try await deleted("r1", from: FakeDomainOps(records: [Self.mail]), answer: .decline) == [])
            #expect(try await deleted("r2", from: FakeDomainOps(records: [Self.mail]), answer: .confirm) == [])
            #expect(try await deleted("r1", from: FakeDomainOps(listError: .noToken), answer: .confirm) == [])
        }

        @Test("the DNS questions name the record and its value (#2755)")
        func questions() {
            #expect(DomainDialogs.addConfirmation(
                type: "TXT", name: "_atproto", content: "did=did:plc:abc", domain: "example.com")
                == "Add a TXT record for _atproto to example.com? Its value is “did=did:plc:abc”.")
            #expect(DomainDialogs.deleteConfirmation(Self.mail, domain: "example.com")
                == "Delete the MX record for example.com from example.com? Email routing: “mail.example.com”. This can't be undone.")
            // A host keeps its end, which says where the domain will point. Other values keep the start.
            let long = String(repeating: "x", count: 60)
            #expect(DomainDialogs.addConfirmation(
                type: "cname", name: "www", content: "shop.\(long).example.net", domain: "example.com")
                .hasSuffix(".example.net”."))
            #expect(DomainDialogs.addConfirmation(
                type: "TXT", name: "@", content: "v=spf1 \(long)", domain: "example.com").contains("“v=spf1 "))
        }

        @Test("DNS failure dialogs never quote Cloudflare's status or message (#2292)")
        func failureDialogs() {
            let refused = DomainDialogs.failed(.cloudflare(.api(message: "record exists")), action: .add, domain: "example.com")
            #expect(refused == "Cloudflare didn't add the record to example.com. Your other DNS records are unchanged. Cloudflare refused the request. Open Manage Domain in Anglesite to see why.")
            #expect(!refused.contains("record exists"))
            let busy = DomainDialogs.failed(.cloudflare(.http(status: 503)), action: .list, domain: "example.com")
            #expect(busy == "Anglesite couldn't read the DNS records for example.com. Your DNS records are unchanged. Try again in a few minutes.")
            #expect(!busy.contains("503"))
            let offline = DomainDialogs.failed(.connection(detail: "URLError -1009"), action: .delete, domain: "example.com")
            #expect(offline == "Anglesite couldn't reach Cloudflare. The record is still there. Check your internet connection, then try again.")
            // An unconfirmed delete makes no promise that the record is still there (#2454 review).
            let unconfirmed = DomainDialogs.failed(.writeUnconfirmed(detail: "HTTP 502"), action: .delete, domain: "example.com")
            #expect(unconfirmed == "Anglesite couldn't confirm that Cloudflare deleted the record from example.com. List the records to check before you try again.")
        }
    }
}

final class FakeDomainOps: DomainOperationsService, @unchecked Sendable {
    private let records: [DNSRecord]
    private let listError: DomainOperationError?
    private(set) var addedRecords: [(name: String, type: String, priority: Int?)] = []
    private(set) var deletedRecordIDs: [String] = []

    init(records: [DNSRecord] = [], listError: DomainOperationError? = nil) {
        self.records = records
        self.listError = listError
    }

    func listRecords(domain: String) async -> Result<[DNSRecord], DomainOperationError> {
        if let listError { return .failure(listError) }
        return .success(records)
    }
    func addRecord(
        domain: String, type: String, name: String, content: String, ttl: Int, priority: Int?,
        purpose: String?, sourceDirectory: URL?
    ) async -> Result<Void, DomainOperationError> {
        addedRecords.append((name: name, type: type, priority: priority))
        return .success(())
    }
    func deleteRecord(
        domain: String, recordID: String, type: String?, name: String?, content: String?,
        sourceDirectory: URL?
    ) async -> Result<Void, DomainOperationError> {
        deletedRecordIDs.append(recordID)
        return .success(())
    }
}
