import Testing
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AnglesiteCore

/// Runs `EmailForwardingSetup` through the real Cloudflare client against a small fake of the
/// API, so the request shapes and the order of the steps are tested together.
@Suite struct EmailForwardingSetupTests {
    private final class FakeCloudflare: @unchecked Sendable {
        struct Record { var id: String; var type: String; var name: String; var content: String }
        private let lock = NSLock()
        var records: [Record] = []
        var destinations: [(email: String, verified: Bool)] = []
        /// (address, destination, enabled)
        var rules: [(String, String, Bool)] = []
        var isEnabled = false
        var failPath: (path: String, status: Int)?
        var failDeleteOfID: String?
        /// "METHOD path" of every write, in order.
        private(set) var writes: [String] = []
        private var nextID = 0

        func handle(_ request: URLRequest) -> (Data, HTTPURLResponse) {
            lock.lock(); defer { lock.unlock() }
            let method = request.httpMethod ?? "GET"
            let path = request.url!.path.replacingOccurrences(of: "/client/v4", with: "")
            let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            if method != "GET" { writes.append("\(method) \(path)") }
            if let failPath, failPath.path == "\(method) \(path)" { return reply(["success": false], failPath.status) }
            switch (method, path) {
            case ("GET", "/zones"):
                return ok([["id": "z1", "name": "example.com", "status": "active"]])
            case ("GET", "/zones/z1"):
                return ok(["id": "z1", "account": ["id": "owner-account"]])
            case ("GET", "/zones/z1/dns_records"):
                return ok(records.map {
                    ["id": $0.id, "type": $0.type, "name": $0.name, "content": $0.content, "ttl": 1, "proxied": false]
                })
            case ("POST", "/zones/z1/dns_records"):
                nextID += 1
                let name = body["name"] as? String ?? ""
                records.append(.init(
                    id: "new\(nextID)", type: body["type"] as? String ?? "",
                    name: name == "@" ? "example.com" : name, content: body["content"] as? String ?? ""))
                return ok(["id": "new\(nextID)"])
            case ("DELETE", _) where path.hasPrefix("/zones/z1/dns_records/"):
                let id = path.split(separator: "/").last.map(String.init)
                if id == failDeleteOfID { return reply(["success": false], 400) }
                records.removeAll { $0.id == id }
                return ok(["id": id ?? ""])
            case ("GET", "/zones/z1/email/routing"):
                return ok(["enabled": isEnabled])
            case ("POST", "/zones/z1/email/routing/dns"):
                if records.contains(where: { $0.type == "MX" && !$0.content.hasSuffix(".mx.cloudflare.net") }) {
                    return reply(["success": false, "errors": [["code": 2008, "message": "Non-Cloudflare MX records exist"]]], 400)
                }
                isEnabled = true
                if records.contains(where: { $0.type == "MX" }) { return ok(["enabled": true]) }
                records.append(.init(id: "mx1", type: "MX", name: "example.com", content: "route1.mx.cloudflare.net"))
                if !records.contains(where: { $0.type == "TXT" && $0.content.contains("v=spf1") }) {
                    records.append(.init(
                        id: "spf", type: "TXT", name: "example.com",
                        content: "\"v=spf1 include:_spf.mx.cloudflare.net ~all\""))
                }
                return ok(["enabled": true])
            case ("GET", "/zones/z1/email/routing/rules"):
                return ok(rules.map { rule in
                    ["enabled": rule.2, "name": "",
                     "matchers": [["type": "literal", "field": "to", "value": rule.0]],
                     "actions": [["type": "forward", "value": [rule.1]]]] as [String: Any]
                } + [["enabled": false, "matchers": [["type": "all"]], "actions": [["type": "drop"]]]])
            case ("POST", "/zones/z1/email/routing/rules"):
                let matcher = (body["matchers"] as? [[String: Any]])?.first
                let action = (body["actions"] as? [[String: Any]])?.first
                guard matcher?["type"] as? String == "literal", matcher?["field"] as? String == "to",
                      let address = matcher?["value"] as? String, action?["type"] as? String == "forward",
                      let target = (action?["value"] as? [String])?.first,
                      destinations.contains(where: { $0.email == target && $0.verified })
                else { return reply(["success": false], 400) }
                rules.append((address, target, true))
                return ok(["id": "rule"])
            case ("GET", "/accounts/owner-account/email/routing/addresses"):
                return ok(destinations.map { destination in
                    ["email": destination.email, "verified": destination.verified ? "2026-12-22T00:00:00Z" as Any : NSNull()]
                })
            case ("POST", "/accounts/owner-account/email/routing/addresses"):
                let email = body["email"] as? String ?? ""
                destinations.append((email, false))
                return ok(["email": email, "verified": NSNull()])
            default:
                return reply(["success": false], 404)
            }
        }

        func confirmDestinations() { destinations = destinations.map { ($0.email, true) } }

        private func ok(_ result: Any) -> (Data, HTTPURLResponse) {
            reply(["success": true, "errors": [], "result": result], 200)
        }
        private func reply(_ body: [String: Any], _ status: Int) -> (Data, HTTPURLResponse) {
            (try! JSONSerialization.data(withJSONObject: body),
             HTTPURLResponse(
                url: URL(string: "https://api.cloudflare.com")!, statusCode: status, httpVersion: nil,
                headerFields: nil)!)
        }
    }

    private func setup(_ fake: FakeCloudflare, token: String? = "tok") -> EmailForwardingSetup {
        let client = HTTPCloudflareClient(transport: { fake.handle($0) })
        return EmailForwardingSetup(
            routing: client, reader: client,
            ops: DomainOperations(reader: client, writer: client, tokenProvider: { token }),
            tokenProvider: { token })
    }

    private func request(_ destination: String = "me@icloud.com") throws -> EmailForwardingSetup.Request {
        try EmailForwardingSetup.request(name: "hello", domain: "example.com", destination: destination).get()
    }

    private func siteDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - Input

    @Test func acceptsTheNameAloneOrTheWholeAddress() throws {
        for name in ["hello", " Hello ", "hello@example.com"] {
            let request = try EmailForwardingSetup.request(
                name: name, domain: "Example.com ", destination: " me@icloud.com").get()
            #expect(request.address == "hello@example.com")
            #expect(request.domain == "example.com")
            #expect(request.destination == "me@icloud.com")
        }
    }

    @Test(arguments: [
        ("hello", "", "me@icloud.com", EmailForwardingSetup.Problem.missingDomain),
        ("hello", "example", "me@icloud.com", .missingDomain),
        ("", "example.com", "me@icloud.com", .badName),
        ("hello there", "example.com", "me@icloud.com", .badName),
        ("hello@other.com", "example.com", "me@icloud.com", .badName),
        ("hello", "example.com", "me", .badDestination),
        ("hello", "example.com", "me@", .badDestination),
        ("hello", "example.com", "me@Example.com", .destinationAtSameDomain),
    ])
    func refusesInputItCannotUse(name: String, domain: String, destination: String, problem: EmailForwardingSetup.Problem) {
        #expect(EmailForwardingSetup.request(name: name, domain: domain, destination: destination) == .failure(problem))
    }

    // MARK: - Setup

    @Test func waitsForTheMailboxThenForwards() async throws {
        let fake = FakeCloudflare()
        let site = try siteDirectory()
        defer { try? FileManager.default.removeItem(at: site) }
        let setup = setup(fake)

        #expect(await setup.run(try request(), sourceDirectory: site) == .waitingForConfirmation)
        // Until the owner confirms, only the mailbox is added: mail keeps going where it goes now.
        #expect(fake.writes == ["POST /accounts/owner-account/email/routing/addresses"])
        #expect(try DomainConfigStore(sourceDirectory: site).load().email?.provider == nil)

        // Asking again doesn't send a second confirmation email.
        #expect(await setup.run(try request(), sourceDirectory: site) == .waitingForConfirmation)
        #expect(fake.writes.count == 1)

        fake.confirmDestinations()
        #expect(await setup.run(try request(), sourceDirectory: site) == .forwarding(needsSPFFix: false))
        #expect(fake.isEnabled)
        #expect(fake.rules.map(\.0) == ["hello@example.com"])
        #expect(fake.rules.map(\.1) == ["me@icloud.com"])
        #expect(try DomainConfigStore(sourceDirectory: site).load().email?.provider == "cloudflare-email-routing")
    }

    @Test func runningAgainChangesNothing() async throws {
        let fake = FakeCloudflare()
        fake.destinations = [("me@icloud.com", true)]
        _ = await setup(fake).run(try request(), sourceDirectory: nil)
        let writes = fake.writes
        #expect(await setup(fake).run(try request("Me@iCloud.com"), sourceDirectory: nil) == .forwarding(needsSPFFix: false))
        #expect(fake.writes == writes)
    }

    @Test func turnsEmailRoutingOnAgainWhenItsMailServersAreMissing() async throws {
        let fake = FakeCloudflare()
        fake.isEnabled = true
        fake.destinations = [("me@icloud.com", true)]
        #expect(await setup(fake).run(try request(), sourceDirectory: nil) == .forwarding(needsSPFFix: false))
        #expect(fake.records.filter { $0.type == "MX" }.map(\.content) == ["route1.mx.cloudflare.net"])

        // On, with a null MX: no mail arrives until that goes.
        fake.records = [.init(id: "null", type: "MX", name: "example.com", content: ".")]
        #expect(await setup(fake).run(try request(), sourceDirectory: nil) == .forwarding(needsSPFFix: false))
        #expect(fake.records.filter { $0.type == "MX" }.map(\.content) == ["route1.mx.cloudflare.net"])
    }

    @Test func sendsCloudflaresSpellingOfTheMailbox() async throws {
        let fake = FakeCloudflare()
        fake.destinations = [("me@icloud.com", true)]
        #expect(await setup(fake).run(try request("Me@iCloud.com"), sourceDirectory: nil) == .forwarding(needsSPFFix: false))
        #expect(fake.rules.map(\.1) == ["me@icloud.com"])
    }

    @Test func leavesAnotherMailServiceAlone() async throws {
        let fake = FakeCloudflare()
        fake.destinations = [("me@icloud.com", true)]
        fake.records = [
            .init(id: "1", type: "MX", name: "example.com", content: "in1-smtp.messagingengine.com"),
            .init(id: "2", type: "MX", name: "example.com", content: "in2-smtp.messagingengine.com"),
            .init(id: "3", type: "MX", name: "example.com", content: "mail.unknown.example"),
            .init(id: "4", type: "MX", name: "send.example.com", content: "feedback.example.net"),
        ]
        #expect(await setup(fake).run(try request(), sourceDirectory: nil) == .otherMailService(["Fastmail", nil]))
        #expect(fake.writes.isEmpty)
    }

    @Test func leavesAnotherRuleForTheAddressAlone() async throws {
        let fake = FakeCloudflare()
        fake.destinations = [("me@icloud.com", true)]
        fake.rules = [("hello@example.com", "someone@else.example", true)]
        #expect(await setup(fake).run(try request(), sourceDirectory: nil) == .addressHasOtherRule)
        fake.rules = [("hello@example.com", "me@icloud.com", false)]
        #expect(await setup(fake).run(try request(), sourceDirectory: nil) == .addressHasOtherRule)
        #expect(fake.writes.isEmpty)
    }

    @Test func replacesTheNoMailRecordAndUpdatesSPF() async throws {
        // Harden adds a null MX and `-all` to a domain with no mail.
        let fake = FakeCloudflare()
        fake.destinations = [("me@icloud.com", true)]
        fake.records = [
            .init(id: "null", type: "MX", name: "example.com", content: "."),
            .init(id: "old", type: "TXT", name: "example.com", content: "\"v=spf1 include:news.example -all\""),
        ]
        #expect(await setup(fake).run(try request(), sourceDirectory: nil) == .forwarding(needsSPFFix: false))
        #expect(fake.records.filter { $0.type == "MX" }.map(\.content) == ["route1.mx.cloudflare.net"])
        #expect(fake.records.filter { $0.type == "TXT" }.map(\.content)
            == ["v=spf1 include:news.example include:_spf.mx.cloudflare.net -all"])
    }

    @Test func saysWhenTheSPFRecordIsStillWrong() async throws {
        let fake = FakeCloudflare()
        fake.destinations = [("me@icloud.com", true)]
        fake.records = [.init(id: "old", type: "TXT", name: "example.com", content: "v=spf1 include:news.example ~all")]
        fake.failDeleteOfID = "old"
        #expect(await setup(fake).run(try request(), sourceDirectory: nil) == .forwarding(needsSPFFix: true))
        // The next run finishes it.
        fake.failDeleteOfID = nil
        #expect(await setup(fake).run(try request(), sourceDirectory: nil) == .forwarding(needsSPFFix: false))
        #expect(fake.records.filter { $0.type == "TXT" }.count == 1)
    }

    @Test func reportsFailures() async throws {
        let fake = FakeCloudflare()
        #expect(await setup(fake, token: nil).run(try request(), sourceDirectory: nil) == .failed(.noToken))
        let other = try EmailForwardingSetup.request(name: "a", domain: "other.com", destination: "me@icloud.com").get()
        #expect(await setup(fake).run(other, sourceDirectory: nil) == .failed(.zoneNotFound(domain: "other.com")))

        fake.failPath = ("GET /zones/z1/email/routing/rules", 403)
        #expect(await setup(fake).run(try request(), sourceDirectory: nil) == .failed(.cloudflare(.unauthorized)))

        // A 5xx on a write may have gone through; on a read nothing changed.
        fake.failPath = ("POST /accounts/owner-account/email/routing/addresses", 502)
        #expect(await setup(fake).run(try request(), sourceDirectory: nil) == .failed(.writeUnconfirmed(detail: "HTTP 502")))
        fake.failPath = ("GET /zones/z1/email/routing", 502)
        fake.destinations = [("me@icloud.com", true)]
        #expect(await setup(fake).run(try request(), sourceDirectory: nil) == .failed(.cloudflare(.http(status: 502))))
    }

    @Test func cloudflareRefusingBecauseOfOtherMailServersIsNotAFailure() async throws {
        let client = HTTPCloudflareClient(transport: { request in
            (Data(#"{"success":false,"errors":[{"code":2008,"message":"Non-Cloudflare MX records exist"}],"result":null}"#.utf8),
             HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!)
        })
        await #expect(throws: EmailRoutingError.otherMailServers) {
            try await client.enableEmailRouting(zoneID: "z1", apiToken: "t")
        }
    }
}
