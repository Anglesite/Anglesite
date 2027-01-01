import AnglesiteTestSupport
import Foundation
import Synchronization
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AnglesiteCore

/// Which repositories "Join a Site" shows, from GitHub's answer.
@Suite("GitHubSharedSites")
struct GitHubSharedSitesTests {
    private static let address = "https://api.github.com/graphql"

    /// A repository as GitHub gives it.
    private static func repository(
        _ name: String, config: String? = "SITE_NAME=Our Club\n", permission: String = "WRITE", branch: String? = "main", isDisabled: Bool = false
    ) -> [String: Any] {
        [
            "nameWithOwner": "club/\(name)", "name": name, "owner": ["login": "club"], "url": "https://github.com/club/\(name)",
            "diskUsage": 2048, "isDisabled": isDisabled, "viewerPermission": permission,
            "defaultBranchRef": branch.map { ["name": $0] } ?? NSNull(), "config": config.map { ["text": $0] } ?? NSNull(),
        ]
    }

    private static func page(_ repositories: [Any], name: Any = "Ana Díaz", next: String? = nil) throws -> String {
        let viewer: [String: Any] = [
            "login": "ana", "name": name, "databaseId": 42,
            "repositories": ["nodes": repositories, "pageInfo": ["hasNextPage": next != nil, "endCursor": next ?? NSNull()] as [String: Any]] as [String: Any],
        ]
        return String(decoding: try JSONSerialization.data(withJSONObject: ["data": ["viewer": viewer]]), as: UTF8.self)
    }

    private func load(status: Int = 200, _ body: String) async throws -> GitHubSharedSites.Answer {
        let transport = FakeTransport(status: status, body: body)
        return try await GitHubSharedSites(transport: transport.transport).load(token: "secret")
    }

    @Test("a site has its own name, its owner, its size and the address for the download")
    func site() async throws {
        let answer = try await load(Self.page([Self.repository("site")]))
        let site = try #require(answer.sites.first)
        #expect(site.id == "club/site")
        #expect(site.name == "Our Club")
        #expect(site.owner == "club")
        #expect(site.address == "https://github.com/club/site.git")
        #expect(site.size == 2_097_152)
    }

    @Test("only sites that the person can edit are in the list")
    func onlyEditable() async throws {
        let answer = try await load(Self.page([
            Self.repository("unnamed", config: "SITE_NAME=\n"), Self.repository("code", config: nil), Self.repository("read", permission: "READ"),
            Self.repository("triage", permission: "TRIAGE"), Self.repository("other-branch", branch: "trunk"), Self.repository("empty", branch: nil),
            Self.repository("off", isDisabled: true), NSNull(), Self.repository("admin", permission: "ADMIN"),
        ]))
        #expect(answer.sites.map(\.id) == ["club/unnamed", "club/admin"])
        #expect(answer.sites.map(\.name) == ["unnamed", "Our Club"])
    }

    @Test("the history gets the person's name, and GitHub's address in place of the real one")
    func author() async throws {
        let answer = try await load(Self.page([]))
        #expect(answer.person == .init(login: "ana", author: .init(name: "Ana Díaz", email: "42+ana@users.noreply.github.com")))
        #expect(try await load(Self.page([], name: NSNull())).person.author.name == "ana")
    }

    @Test("a long list comes in pages, and a sign-in goes only in the header")
    func pages() async throws {
        let bodies = [try Self.page([Self.repository("one")], next: "c1"), try Self.page([Self.repository("two")])]
        let requests = Mutex<[URLRequest]>([])
        let answer = try await GitHubSharedSites(transport: { request in
            let number = requests.withLock { $0.append(request); return $0.count }
            return (Data(bodies[number - 1].utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }).load(token: "secret")
        #expect(answer.sites.map(\.id) == ["club/one", "club/two"])
        let sent = requests.withLock { $0 }
        #expect(sent.count == 2)
        #expect(sent.allSatisfy { $0.url?.absoluteString == Self.address && $0.value(forHTTPHeaderField: "Authorization") == "Bearer secret" })
        let text = try sent.map { String(decoding: try #require($0.httpBody), as: UTF8.self) }
        #expect(text[0].contains(#""after":null"#))
        #expect(text[1].contains(#""after":"c1""#))
        #expect(!text.contains { $0.contains("secret") })
    }

    @Test("one organization that GitHub leaves out doesn't hide the other sites")
    func partial() async throws {
        let body = try Self.page([NSNull(), Self.repository("site")]).dropLast() + #","errors":[{"message":"Resource protected by organization SAML enforcement"}]}"#
        #expect(try await load(String(body)).sites.map(\.id) == ["club/site"])
    }

    @Test("each failure says what is wrong")
    func failures() async throws {
        await #expect(throws: GitHubSharedSites.Problem.signIn) { try await load(status: 401, #"{"message":"Bad credentials"}"#) }
        await #expect(throws: GitHubSharedSites.Problem.unavailable("GitHub answered HTTP 403: rate limit")) {
            try await load(status: 403, #"{"message":"rate limit"}"#)
        }
        await #expect(throws: GitHubSharedSites.Problem.unavailable("GitHub answered HTTP 200: no such field")) {
            try await load(#"{"errors":[{"message":"no such field"}]}"#)
        }
        let offline = FakeTransport(throwing: URLError(.notConnectedToInternet))
        await #expect(throws: GitHubSharedSites.Problem.network) {
            try await GitHubSharedSites(transport: offline.transport).load(token: "secret")
        }
    }
}
