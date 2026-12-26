import AnglesiteTestSupport
import Foundation
import Testing
@testable import AnglesiteCore

/// A published site with the kept posts of `@amy` on `social.amy.example`.
private struct AddressFixture {
    static let host = "social.amy.example"
    let directory: URL
    var source: URL { directory.appendingPathComponent("Source", isDirectory: true) }
    var config: URL { directory.appendingPathComponent("Config", isDirectory: true) }
    var pages: URL { source.appendingPathComponent("public/old-posts/\(Self.host)", isDirectory: true) }

    init(site: String = "https://amy.example") throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("old-address-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: pages.appendingPathComponent("posts"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        try Data("SITE_URL=\(site)\nCF_PROJECT_NAME=amy\n".utf8).write(to: source.appendingPathComponent(".site-config"))
        let account = OldPostsRecord(username: "amy", host: Self.host, posts: 1, postPaths: ["/users/amy/statuses/"])
        try JSONEncoder().encode(account).write(to: pages.appendingPathComponent("account.json"))
        try Data("<p>post</p> <a href=\"/\">Home</a>".utf8).write(to: pages.appendingPathComponent("posts/101.html"))
        try OldAddressStore(configDirectory: config).add(Self.host)
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
    var address: OldAddress? { OldAddressStore(configDirectory: config).load().first }

    /// Publishes with `host` as Cloudflare's answer.
    func publish(
        _ executor: Executor, host: OldAddressPublisher.Host = .init(hasDomain: true, worker: nil, records: []),
        names: [String] = [], now: Date = Date(), hostAfterwards: OldAddressPublisher.Host? = nil
    ) async {
        let context = DeployTargetContext(
            siteID: "s", siteDirectory: source, configDirectory: config, currentRoutes: [], credential: "token",
            baseEnvironment: [:], executor: executor, onDomainAttach: nil, onMarkdownForAgents: nil, onProgress: nil)
        await OldAddressPublisher(lookUp: { asked, token in
            #expect(asked == Self.host && token == "token")
            return executor.commands.isEmpty ? host : hostAfterwards ?? host
        }, now: { now }).publish(context: context, environment: ["CLOUDFLARE_API_TOKEN": "token"], workerNames: { _ in names })
    }

    final class Executor: DeployExecutor, @unchecked Sendable {
        private let lock = NSLock()
        private let result: DeployStepResult
        private var _commands: [[String]] = []
        var commands: [[String]] { lock.withLock { _commands } }
        private let during: @Sendable () -> Void

        init(exitCode: Int32 = 0, during: @escaping @Sendable () -> Void = {}) {
            self.during = during
            result = .init(exitCode: exitCode, output: "cf says hello\nanglesite-old-posts:abc\n")
        }

        func run(step: DeployStep, siteDirectory: URL, environment: [String: String], source: String) async -> DeployStepResult {
            .init(exitCode: 1, output: "")
        }

        func publishOldPosts(argv: [String], environment: [String: String], source: String) async -> DeployStepResult? {
            lock.withLock { _commands.append(argv) }
            during()
            return result
        }
    }

    /// The files that a command writes.
    static func files(in argv: [String]) -> [String: String] {
        let pairs = Array(argv.dropFirst(7))
        return Dictionary(uniqueKeysWithValues: stride(from: 0, to: pairs.count, by: 2).map {
            (pairs[$0], String(decoding: Data(base64Encoded: pairs[$0 + 1])!, as: UTF8.self))
        })
    }
}

@Suite("Old addresses of kept posts (#2693)")
struct OldAddressTests {
    @Test("the first publish makes a Worker with only files, and gives it the old host")
    func publishes() async throws {
        let fixture = try AddressFixture()
        defer { fixture.remove() }
        let executor = AddressFixture.Executor()
        await fixture.publish(executor, host: .init(hasDomain: true, worker: nil, records: ["A 203.0.113.5"]), names: ["amy"])

        let argv = try #require(executor.commands.first)
        #expect(Array(argv[4...6]) == ["public/old-posts/social.amy.example", "", "https://amy.example/"])
        let files = AddressFixture.files(in: argv)
        let config = try #require(files["cloudflare.config.ts"])
        #expect(config.contains(#"name: "amy-old-posts""#) && config.contains(#"domains: ["social.amy.example"]"#))
        #expect(!config.contains("entrypoint"))
        let redirects = try #require(files["files/_redirects"]).split(separator: "\n")
        #expect(redirects.contains("/@amy / 200") && redirects.contains("/@amy/:id /posts/:id 200"))
        #expect(redirects.contains("/users/amy/statuses/:id /@amy/:id 301") && redirects.contains("/users/amy /@amy 301"))
        #expect(!redirects.contains { $0.contains("410") })
        #expect(files["files/_headers"]?.contains(#"Link: <https://social.amy.example/@amy/:id>; rel="canonical""#) == true)
        // This site has no Fediverse account.
        #expect(files["files/.well-known/webfinger"] == nil)

        let address = try #require(fixture.address)
        #expect(address.isOnline && address.problem == nil)
        #expect(address.replacedRecords == ["A 203.0.113.5"])

        // The next one knows what is there, and keeps the first records.
        await fixture.publish(executor, host: .init(hasDomain: true, worker: "amy-old-posts", records: ["AAAA 100::"]), names: ["amy", "amy-old-posts"])
        #expect(executor.commands.last?[5] == "abc")
        #expect(fixture.address?.replacedRecords == ["A 203.0.113.5"])
    }

    @Test("the old handle leads to the site's own account")
    func webfinger() throws {
        let account = OldPostsRecord(username: "amy", host: "social.amy.example", posts: 1, postPaths: ["/ap/users/7/statuses/"])
        let home = try #require(URL(string: "https://amy.example/")), actor = try #require(URL(string: "https://amy.example/users/site"))
        let files = try OldAddressFiles.texts(
            host: account.host, account: account, home: home, newAccount: (handle: "me@amy.example", actor: actor))
        #expect(files[".well-known/webfinger"] == #"{"links":[{"href":"https://amy.example/users/site","rel":"self","type":"application/activity+json"}],"subject":"acct:me@amy.example"}"#)
        #expect(files["_redirects"]?.contains("/ap/users/7/statuses/:id /@amy/:id 301\n") == true)
    }

    @Test("a host that another project shows, or that isn't on Cloudflare, stays as it is", arguments: [
        (OldAddressPublisher.Host(hasDomain: true, worker: "shop", records: []), OldAddress.Problem.usedByAnotherProject),
        (.init(hasDomain: true, worker: nil, records: ["CNAME shop.pages.dev"]), .usedByAnotherProject),
        (.init(hasDomain: false, worker: nil, records: []), .notOnCloudflare),
    ])
    func leavesOthersAlone(host: OldAddressPublisher.Host, problem: OldAddress.Problem) async throws {
        let fixture = try AddressFixture()
        defer { fixture.remove() }
        let executor = AddressFixture.Executor()
        await fixture.publish(executor, host: host)
        #expect(executor.commands.isEmpty)
        #expect(fixture.address?.problem == problem)
        #expect(fixture.address?.isOnline == false)
    }

    @Test("a name that is taken isn't replaced, and the site's own Worker is found again")
    func names() async throws {
        for (worker, name) in [(nil, "amy-old-posts-2"), ("amy-old-posts", "amy-old-posts")] as [(String?, String)] {
            let fixture = try AddressFixture()
            defer { fixture.remove() }
            let executor = AddressFixture.Executor()
            await fixture.publish(executor, host: .init(hasDomain: true, worker: worker, records: []), names: ["amy-old-posts"])
            #expect(fixture.address?.worker == name)
        }
    }

    @Test("a failure is recorded, and the next publish uses the same Worker")
    func failure() async throws {
        let fixture = try AddressFixture()
        defer { fixture.remove() }
        await fixture.publish(AddressFixture.Executor(exitCode: 1))
        #expect(fixture.address?.problem == .notPublished)
        #expect(fixture.address?.isOnline == false)
        await fixture.publish(AddressFixture.Executor(), names: ["amy-old-posts"])
        #expect(fixture.address?.worker == "amy-old-posts")
        #expect(fixture.address?.isOnline == true)
    }

    @Test("a publish that takes the host and then fails keeps the records from before")
    func failsPartway() async throws {
        let fixture = try AddressFixture()
        defer { fixture.remove() }
        let taken = OldAddressPublisher.Host(hasDomain: true, worker: "amy-old-posts", records: ["AAAA 100::"])
        let config = fixture.config
        let executor = AddressFixture.Executor(exitCode: 1) {
            // Already saved, in case the app quits here.
            let address = OldAddressStore(configDirectory: config).load().first
            #expect(address?.worker == "amy-old-posts" && address?.replacedRecords == ["A 203.0.113.5"])
        }
        await fixture.publish(executor, host: .init(hasDomain: true, worker: nil, records: ["A 203.0.113.5"]), hostAfterwards: taken)
        #expect(fixture.address?.isOnline == true)
        #expect(fixture.address?.problem == .notPublished)

        await fixture.publish(AddressFixture.Executor(), host: taken, names: ["amy-old-posts"])
        #expect(fixture.address?.problem == nil)
        #expect(fixture.address?.replacedRecords == ["A 203.0.113.5"])
    }

    @Test("a choice taken back during the publish counts until the host is taken, and never hides that it was")
    func cancelledMeanwhile() async throws {
        let fixture = try AddressFixture()
        defer { fixture.remove() }
        let store = OldAddressStore(configDirectory: fixture.config)
        let late = AddressFixture.Executor { try? store.cancel(AddressFixture.host) }
        await fixture.publish(late, host: .init(hasDomain: true, worker: nil, records: ["A 203.0.113.5"]))
        #expect(fixture.address?.isOnline == true)
        #expect(fixture.address?.replacedRecords == ["A 203.0.113.5"])

        try store.remove(AddressFixture.host)
        try store.add(AddressFixture.host)
        let early = AddressFixture.Executor()
        let context = DeployTargetContext(
            siteID: "s", siteDirectory: fixture.source, configDirectory: fixture.config, currentRoutes: [], credential: "token",
            baseEnvironment: [:], executor: early, onDomainAttach: nil, onMarkdownForAgents: nil, onProgress: nil)
        await OldAddressPublisher(lookUp: { _, _ in
            try store.cancel(AddressFixture.host)
            return .init(hasDomain: true, worker: nil, records: [])
        }).publish(context: context, environment: [:], workerNames: { _ in [] })
        #expect(early.commands.isEmpty && fixture.address == nil)
    }

    @Test("a move that isn't over keeps the old server where it is")
    func waitsForTheMove() async throws {
        let fixture = try AddressFixture()
        defer { fixture.remove() }
        let moved = Date(timeIntervalSince1970: 1_790_000_000)
        var move = MastodonMoveRecord(
            stage: .finished, oldHandle: "@amy@amy.example", oldActor: "https://social.amy.example/users/amy", username: "amy")
        move.movedAt = moved
        try MastodonMoveRecord.store(in: fixture.config).save(move)
        let executor = AddressFixture.Executor()
        await fixture.publish(executor, now: moved.addingTimeInterval(60 * 60))
        #expect(executor.commands.isEmpty)
        #expect(fixture.address?.problem == .moveNeedsOldServer)
        await fixture.publish(executor, now: moved.addingTimeInterval(6 * 24 * 60 * 60))
        #expect(fixture.address?.isOnline == true)
    }

    @Test("the site's own address is never taken")
    func ownAddress() async throws {
        let fixture = try AddressFixture(site: "https://social.amy.example")
        defer { fixture.remove() }
        let executor = AddressFixture.Executor()
        await fixture.publish(executor)
        #expect(executor.commands.isEmpty && fixture.address?.problem == .isSiteAddress)
    }

    @Test("a host that the owner took back in Cloudflare is left alone", arguments: [nil, "shop"])
    func takenBack(worker: String?) async throws {
        let fixture = try AddressFixture()
        defer { fixture.remove() }
        let executor = AddressFixture.Executor()
        await fixture.publish(executor)
        #expect(fixture.address?.isOnline == true)
        await fixture.publish(executor, host: .init(hasDomain: true, worker: worker, records: ["A 203.0.113.5"]))
        #expect(executor.commands.count == 1)
        #expect(fixture.address == nil)
    }

    @Test("posts that leave the site leave the old host too")
    func removed() async throws {
        let fixture = try AddressFixture()
        defer { fixture.remove() }
        let executor = AddressFixture.Executor()
        try FileManager.default.removeItem(at: fixture.pages)
        await fixture.publish(executor)
        #expect(executor.commands.isEmpty)

        var address = try #require(fixture.address)
        address.isOnline = true
        address.worker = "amy-old-posts"
        try OldAddressStore(configDirectory: fixture.config).update(address)
        await fixture.publish(executor, host: .init(hasDomain: true, worker: "amy-old-posts", records: []))
        let argv = try #require(executor.commands.first)
        #expect(argv[4] == "")
        #expect(AddressFixture.files(in: argv).keys.sorted() == ["cloudflare.config.ts", "files/404.html", "files/_headers"])
    }

    @MainActor
    @Test("the owner asks for it, and can take it back until a publish has done it")
    func model() throws {
        let fixture = try AddressFixture()
        defer { fixture.remove() }
        let model = OldPostsModel()
        model.configure(sourceDirectory: fixture.source, configDirectory: fixture.config)
        let account = try #require(model.accounts.first)
        #expect(model.oldAddressState(of: account) == .waiting)
        model.cancelOldAddresses(of: account)
        #expect(model.oldAddressState(of: account) == .off)
        model.keepOldAddresses(of: account)
        var address = try #require(fixture.address)
        address.isOnline = true
        try OldAddressStore(configDirectory: fixture.config).update(address)
        model.cancelOldAddresses(of: account)
        let profile = try #require(URL(string: "https://social.amy.example/@amy"))
        #expect(model.oldAddressState(of: account) == .online(address: profile, replaced: []))

        try Data(#"{"deployTarget":"githubPages"}"#.utf8).write(to: fixture.source.appendingPathComponent("anglesite.json"))
        model.open()
        #expect(model.oldAddressState(of: account) == .unavailable)
    }

    #if os(Linux)
    /// The command itself, with a `cf` that only says what it was asked. It runs in a Linux guest.
    @Test("sends the pages from the site's history, and the same pages only one time")
    func command() throws {
        let fixture = try AddressFixture()
        defer { fixture.remove() }
        let home = fixture.source.appendingPathComponent(".cloudflare/home")
        let bin = home.appendingPathComponent("publish-tool/node_modules/cf/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let cf = bin.appendingPathComponent("cf")
        try Data("#!/bin/sh\necho \"cf $*\"\necho \"delegation:$CF_DELEGATION\"\n".utf8).write(to: cf)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cf.path)
        try CommittedFiles.start(in: fixture.source)
        try Data("not committed".utf8).write(to: fixture.pages.appendingPathComponent("style.css"))

        func run(published: String?) throws -> String {
            let argv = OldAddressPublisher.argv(
                host: AddressFixture.host, worker: "amy-old-posts", home: URL(string: "https://amy.example/")!, hasPosts: true,
                files: ["_redirects": "/a /b 301\n", ".well-known/webfinger": "{}"], published: published)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = argv
            process.currentDirectoryURL = fixture.source
            process.environment = ProcessInfo.processInfo.environment.merging(["ANGLESITE_HOME": home.path]) { $1 }
            let out = Pipe()
            process.standardOutput = out
            try process.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0)
            return String(decoding: data, as: UTF8.self)
        }
        let first = try run(published: nil)
        #expect(first.contains("cf deploy files --no-provision --force\ndelegation:1\n"))
        let made = fixture.source.appendingPathComponent(".cloudflare/old-posts/files")
        #expect(try String(contentsOf: made.appendingPathComponent("posts/101.html"), encoding: .utf8)
            == #"<p>post</p> <a href="https://amy.example/">Home</a>"#)
        #expect(try String(contentsOf: made.appendingPathComponent(".well-known/webfinger"), encoding: .utf8) == "{}")
        #expect(!FileManager.default.fileExists(atPath: made.appendingPathComponent("account.json").path))
        let fingerprint = try #require(OldAddressPublisher.fingerprint(in: first))
        #expect(try run(published: fingerprint) == "anglesite-old-posts:\(fingerprint)\n")
    }
    #endif
}
