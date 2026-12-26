import AnglesiteTestSupport
import Foundation
import Synchronization
import Testing
@testable import AnglesiteCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The files and requests of "Keep links to other sites working" (#2807), each against a fake.
@Suite("Link archive files and requests (#2807)")
struct LinkArchiveRequestsTests {
    /// One canned answer.
    private enum Reply: Sendable {
        case status(Int, body: String = "", headers: [String: String] = [:])
        case failure(URLError.Code)
    }

    /// Answers in order and records the requests; the last answer repeats.
    private final class Server: Sendable {
        private let replies: [Reply]
        private let log = Mutex<[URLRequest]>([])
        var requests: [URLRequest] { log.withLock { $0 } }
        init(_ replies: Reply...) { self.replies = replies }

        var transport: CloudflareTransport {
            { request in
                let index = self.log.withLock { log in
                    log.append(request)
                    return min(log.count, self.replies.count) - 1
                }
                switch self.replies[index] {
                case .failure(let code): throw URLError(code)
                case .status(let status, let body, let headers):
                    return (Data(body.utf8), HTTPURLResponse(
                        url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
                }
            }
        }
    }

    // MARK: - saved-links.json

    @Test("writes the file that scripts/saved-links.ts reads, and removes it with the last link")
    func savedLinksFile() throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("saved-links-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: source) }
        let store = SavedLinksStore(sourceDirectory: source)
        #expect(try store.save([]) == false)

        let links = [
            SavedLinksStore.SavedLink(
                url: "https://b.example.net/", savedURL: "https://web.archive.org/web/20240316000000/https://b.example.net/",
                savedOn: "2024-03-16"),
            SavedLinksStore.SavedLink(
                url: "https://a.example.net/", savedURL: "https://web.archive.org/web/20230102000000/https://a.example.net/",
                savedOn: "2023-01-02"),
        ]
        #expect(try store.save(links))
        let file = source.appendingPathComponent("saved-links.json")
        #expect(try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .newlines) == """
            {
              "links" : [
                {
                  "savedOn" : "2023-01-02",
                  "savedURL" : "https://web.archive.org/web/20230102000000/https://a.example.net/",
                  "url" : "https://a.example.net/"
                },
                {
                  "savedOn" : "2024-03-16",
                  "savedURL" : "https://web.archive.org/web/20240316000000/https://b.example.net/",
                  "url" : "https://b.example.net/"
                }
              ],
              "version" : 1
            }
            """)
        #expect(try store.save(links.reversed()) == false)
        #expect(try store.save([]))
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    // MARK: - scripts/outbound-links.ts

    private static let list = #"{"version":1,"links":[{"url":"https://a.example.net/","published":"2024-03-14"},{"url":"https://b.example.net/","published":null}]}"#

    @Test("reads the list from the script's output, and keeps it out of the log")
    func readsLinks() async {
        let logCenter = LogCenter()
        let fake = FakeLocalContainerControl(
            startResult: .failure(.virtualizationUnavailable),
            execResult: ContainerExecResult(exitCode: 0, stdout: "npm notice\n\(Self.list)\n", stderr: ""),
            execStdoutLines: [Self.list])
        let links = await OutboundLinks.read(
            control: fake, siteID: "s", workingDirectory: "/workspace/site", logCenter: logCenter, source: "archive:s")
        #expect(links?.links == [
            .init(url: "https://a.example.net/", published: "2024-03-14"), .init(url: "https://b.example.net/", published: nil),
        ])
        #expect(await fake.execCalls.map(\.argv) == [["npx", "tsx", "scripts/outbound-links.ts", "--json"]])
        #expect(await fake.execCalls.map(\.cwd) == ["/workspace/site"])
        #expect(await logCenter.snapshot().isEmpty)
    }

    @Test("logs why there is no list", arguments: [
        (Int32(1), "", "exited with code 1"),
        (Int32(0), "nothing", "something other than a list of links"),
        (Int32(0), #"{"version":2,"links":[]}"#, "something other than a list of links"),
    ])
    func noLinks(exitCode: Int32, stdout: String, reason: String) async {
        let logCenter = LogCenter()
        let fake = FakeLocalContainerControl(
            startResult: .failure(.virtualizationUnavailable),
            execResult: ContainerExecResult(exitCode: exitCode, stdout: stdout, stderr: ""))
        #expect(await OutboundLinks.read(
            control: fake, siteID: "s", workingDirectory: "/w", logCenter: logCenter, source: "archive:s") == nil)
        #expect(await logCenter.snapshot().contains { $0.text.contains(reason) })
    }

    // MARK: - The Wayback Machine

    @Test("asks for the copy nearest to a day, and gives its secure address")
    func findsCopy() async throws {
        let server = Server(.status(200, body: """
            {"url":"x","archived_snapshots":{"closest":{"status":"200","available":true,
             "url":"http://web.archive.org/web/20240316081500/https://a.example.net/?b=1&c=2","timestamp":"20240316081500"}}}
            """))
        let copy = try await WaybackMachine(transport: server.transport)
            .copy(of: "https://a.example.net/?b=1&c=2", nearest: "2024-03-14")
        #expect(copy == WebArchiveCopy(
            url: "https://web.archive.org/web/20240316081500/https://a.example.net/?b=1&c=2", day: "2024-03-16"))
        #expect(server.requests.map(\.url?.absoluteString) == [
            "https://archive.org/wayback/available?url=https%3A%2F%2Fa.example.net%2F%3Fb%3D1%26c%3D2&timestamp=20240314",
        ])
        #expect(server.requests[0].value(forHTTPHeaderField: "User-Agent") == WaybackMachine.userAgent)
    }

    @Test("takes no copy of an error page, and none from an answer without one", arguments: [
        #"{"archived_snapshots":{}}"#,
        #"{"archived_snapshots":{"closest":{"status":"404","available":true,"timestamp":"20240316081500"}}}"#,
        #"{"archived_snapshots":{"closest":{"status":"200","available":false,"timestamp":"20240316081500"}}}"#,
        #"{"archived_snapshots":{"closest":{"status":"200","available":true,"timestamp":"../../../evil"}}}"#,
    ])
    func noCopy(body: String) async throws {
        let archive = WaybackMachine(transport: Server(.status(200, body: body)).transport)
        #expect(try await archive.copy(of: "https://a.example.net/", nearest: "2024-03-14") == nil)
    }

    @Test("an answer that says nothing is an error, not 'no copy'")
    func copyError() async {
        for reply in [Reply.status(503), .status(200, body: "<html>"), .failure(.timedOut)] {
            let archive = WaybackMachine(transport: Server(reply).transport)
            await #expect(throws: WebArchiveError.self) {
                try await archive.copy(of: "https://a.example.net/", nearest: "2024-03-14")
            }
        }
    }

    @Test("saves with a plain request without an account")
    func saves() async throws {
        let server = Server(.status(302))
        #expect(try await WaybackMachine(transport: server.transport).save("https://a.example.net/?b=1"))
        #expect(server.requests.map(\.url?.absoluteString) == ["https://web.archive.org/save/https://a.example.net/?b=1"])
        #expect(server.requests[0].httpMethod == "GET")
        #expect(server.requests[0].value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test("tells a page that can't be saved from an archive that takes no requests")
    func saveProblems() async throws {
        for reply in [
            Reply.status(403, headers: ["X-Archive-Wayback-Runtime-Error": "RobotAccessControlException"]),
            .status(523), .status(404), .failure(.timedOut),
        ] {
            #expect(try await WaybackMachine(transport: Server(reply).transport).save("https://a.example.net/") == false)
        }
        for reply in [Reply.status(429), .status(401), .status(503), .failure(.cannotConnectToHost)] {
            await #expect(throws: WebArchiveError.self) {
                try await WaybackMachine(transport: Server(reply).transport).save("https://a.example.net/")
            }
        }
    }

    @Test("is up when it answers, also with a refusal")
    func isUp() async {
        #expect(await WaybackMachine(transport: Server(.status(200)).transport).isUp())
        #expect(await WaybackMachine(transport: Server(.status(404)).transport).isUp())
        #expect(await !WaybackMachine(transport: Server(.status(503)).transport).isUp())
        #expect(await !WaybackMachine(transport: Server(.failure(.notConnectedToInternet)).transport).isUp())
    }

    // MARK: - Checking a link

    @Test("one visit decides nothing that a second, normal one doesn't confirm")
    func checks() async {
        let cases: [(Server, LinkCheckResult, [String])] = [
            (Server(.status(200)), .alive, ["HEAD"]),
            (Server(.status(404), .status(200)), .alive, ["HEAD", "GET"]),
            (Server(.status(405), .status(206)), .alive, ["HEAD", "GET"]),
            (Server(.status(404), .status(404)), .gone, ["HEAD", "GET"]),
            (Server(.status(410), .status(410)), .gone, ["HEAD", "GET"]),
            (Server(.status(404), .status(403)), .unclear, ["HEAD", "GET"]),
            (Server(.status(403)), .unclear, ["HEAD"]),
            (Server(.status(500)), .unclear, ["HEAD"]),
            (Server(.failure(.timedOut)), .unclear, ["HEAD"]),
        ]
        for (server, expected, methods) in cases {
            let results = await HTTPLinkCheck(transport: server.transport).check(["https://a.example.net/"])
            #expect(results == ["https://a.example.net/": expected])
            #expect(server.requests.compactMap(\.httpMethod) == methods)
        }
    }

    /// A public resolver with one answer for every name.
    private struct PublicDNS: PublicDNSLooking {
        let answer: [String]?
        func addresses(of host: String) async -> [String]? { answer }
        func nameservers(of domain: String) async -> [String]? { nil }
    }

    @Test("a name that this Mac can't find is gone only when it doesn't exist for anybody", arguments: [
        ([], .gone), (["192.0.2.1"], .unclear), (nil, .unclear),
    ] as [([String]?, LinkCheckResult)])
    func missingName(answer: [String]?, expected: LinkCheckResult) async {
        let check = HTTPLinkCheck(
            transport: Server(.failure(.cannotFindHost)).transport, publicDNS: PublicDNS(answer: answer))
        #expect(await check.check(["https://a.example.net/"]) == ["https://a.example.net/": expected])
    }

    @Test("checks each address once, also when there are more than run at one time")
    func checksAll() async {
        let server = Server(.status(200))
        let urls = (0..<11).map { "https://\($0).example.net/" }
        let results = await HTTPLinkCheck(transport: server.transport).check(urls + urls)
        #expect(results.count == 11)
        #expect(server.requests.count == 11)
    }
}
