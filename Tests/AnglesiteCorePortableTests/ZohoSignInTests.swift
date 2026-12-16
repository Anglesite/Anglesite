import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import AnglesiteCore

/// #2380: Zoho device sign-in through the token proxy, the Mail domain API, and the DKIM
/// provisioner that joins them. All network calls go to a scripted transport.
@Suite struct ZohoSignInTests {
    static let proxy = URL(string: "https://zoho.example.test")!

    /// Answers each request with the next scripted reply and records what it saw.
    final class Script: @unchecked Sendable {
        private let lock = NSLock()
        private var replies: [(Int, String)]
        private(set) var requests: [URLRequest] = []

        init(_ replies: [(Int, String)]) { self.replies = replies }

        var transport: CloudflareTransport {
            { request in
                let (status, body) = self.next(request)
                let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
                return (Data(body.utf8), response)
            }
        }

        private func next(_ request: URLRequest) -> (Int, String) {
            lock.lock(); defer { lock.unlock() }
            requests.append(request)
            return replies.isEmpty ? (500, "{}") : replies.removeFirst()
        }

        func body(_ index: Int) -> String {
            lock.lock(); defer { lock.unlock() }
            return requests[index].httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
        }

        func url(_ index: Int) -> String {
            lock.lock(); defer { lock.unlock() }
            return requests[index].url!.absoluteString
        }
    }

    final class Store: SecretStore, @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String: String] = [:]
        func read(account: String) throws -> String? { lock.lock(); defer { lock.unlock() }; return storage[account] }
        func write(_ value: String, account: String) throws {
            lock.lock(); defer { lock.unlock() }
            if value.isEmpty { storage.removeValue(forKey: account) } else { storage[account] = value }
        }
        func delete(account: String) throws { lock.lock(); defer { lock.unlock() }; storage.removeValue(forKey: account) }
    }

    static let start = Date(timeIntervalSince1970: 1_800_000_000)

    /// A clock that moves forward by each sleep, so polling ends without real waiting.
    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var time = ZohoSignInTests.start
        private(set) var sleeps: [TimeInterval] = []
        var now: Date { lock.lock(); defer { lock.unlock() }; return time }
        func sleep(_ seconds: TimeInterval) {
            lock.lock(); defer { lock.unlock() }
            sleeps.append(seconds)
            time = time.addingTimeInterval(seconds)
        }
    }

    static func signIn(_ script: Script, clock: Clock = Clock()) -> ZohoDeviceSignIn {
        ZohoDeviceSignIn(
            proxy: proxy, transport: script.transport,
            sleep: { clock.sleep($0) }, now: { clock.now })
    }

    static let authorization = ZohoDeviceAuthorization(
        userCode: "ABCD-1234", deviceCode: "dev-1", verificationURL: URL(string: "https://accounts.zoho.com/oauth/v3/device")!,
        interval: 5, expiresIn: 60)

    // MARK: Device code

    @Test func requestCodeAsksTheProxyForOnlyTheMailScopes() async throws {
        let script = Script([(200, #"{"user_code":"ABCD-1234","device_code":"dev-1","verification_url":"https://accounts.zoho.com/oauth/v3/device","interval":5000,"expires_in":300000}"#)])
        let code = try await Self.signIn(script).requestCode()
        #expect(code.userCode == "ABCD-1234")
        #expect(code.interval == 5)
        #expect(code.expiresIn == 300)
        #expect(script.url(0) == "https://zoho.example.test/device/code")
        #expect(script.body(0) == "scope=ZohoMail.accounts.READ%2CZohoMail.organization.domains.ALL")
        #expect(script.requests[0].httpMethod == "POST")
    }

    @Test func aPollIntervalUnderFiveSecondsIsRaised() async throws {
        let script = Script([(200, #"{"user_code":"A","device_code":"d","verification_url":"https://accounts.zoho.com/x","interval":1000}"#)])
        #expect(try await Self.signIn(script).requestCode().interval == 5)
    }

    @Test func aRefusedCodeRequestNamesZohosError() async {
        let script = Script([(400, #"{"error":"invalid_client"}"#)])
        await #expect(throws: ZohoSignInError.rejected(code: "invalid_client")) {
            try await Self.signIn(script).requestCode()
        }
    }

    @Test func anUnreachableProxyIsANetworkError() async {
        let signIn = ZohoDeviceSignIn(proxy: Self.proxy, transport: { _ in throw URLError(.notConnectedToInternet) })
        await #expect(throws: ZohoSignInError.network) { try await signIn.requestCode() }
    }

    // MARK: Polling

    @Test func pollingWaitsUntilTheOwnerApproves() async throws {
        let script = Script([
            (400, #"{"error":"authorization_pending"}"#),
            (200, #"{"access_token":"at","refresh_token":"rt","expires_in":3600}"#),
        ])
        let clock = Clock()
        let credential = try await Self.signIn(script, clock: clock).waitForToken(Self.authorization)
        #expect(credential == ZohoCredential(
            accessToken: "at", refreshToken: "rt", expiresAt: Self.start.addingTimeInterval(10 + 3600), region: .us))
        #expect(clock.sleeps == [5, 5])
        #expect(script.body(0) == "device_code=dev-1&region=us")
    }

    @Test func slowDownAddsFiveSeconds() async throws {
        let script = Script([
            (400, #"{"error":"slow_down"}"#),
            (200, #"{"access_token":"at","expires_in":3600}"#),
        ])
        let clock = Clock()
        _ = try await Self.signIn(script, clock: clock).waitForToken(Self.authorization)
        #expect(clock.sleeps == [5, 10])
    }

    @Test func anotherRegionMovesPollingThere() async throws {
        let script = Script([
            (400, #"{"error":"other_dc","user_location":"EU"}"#),
            (200, #"{"access_token":"at","expires_in":3600}"#),
        ])
        let credential = try await Self.signIn(script).waitForToken(Self.authorization)
        #expect(credential.region == .eu)
        #expect(script.body(1) == "device_code=dev-1&region=eu")
    }

    @Test func anUnknownRegionIsNamed() async {
        let script = Script([(400, #"{"error":"other_dc","user_location":"mars"}"#)])
        await #expect(throws: ZohoSignInError.unsupportedRegion("mars")) {
            try await Self.signIn(script).waitForToken(Self.authorization)
        }
    }

    @Test func aRefusalStopsPolling() async {
        let script = Script([(400, #"{"error":"access_denied"}"#)])
        await #expect(throws: ZohoSignInError.denied) {
            try await Self.signIn(script).waitForToken(Self.authorization)
        }
    }

    @Test func pollingStopsWhenTheCodeExpires() async {
        let script = Script(Array(repeating: (400, #"{"error":"authorization_pending"}"#), count: 20))
        let clock = Clock()
        await #expect(throws: ZohoSignInError.expired) {
            try await Self.signIn(script, clock: clock).waitForToken(Self.authorization)
        }
        #expect(clock.sleeps.count == 12)
    }

    // MARK: Refresh

    @Test func refreshKeepsTheRefreshTokenAndRegion() async throws {
        let script = Script([(200, #"{"access_token":"new","expires_in":3600}"#)])
        let old = ZohoCredential(accessToken: "old", refreshToken: "rt", expiresAt: Self.start, region: .india)
        let fresh = try await Self.signIn(script).refresh(old)
        #expect(fresh == ZohoCredential(accessToken: "new", refreshToken: "rt", expiresAt: Self.start.addingTimeInterval(3600), region: .india))
        #expect(script.url(0) == "https://zoho.example.test/refresh")
        #expect(script.body(0) == "refresh_token=rt&region=in")
    }

    @Test func aRevokedRefreshTokenMeansSignInAgain() async {
        let script = Script([(400, #"{"error":"invalid_code"}"#)])
        let old = ZohoCredential(accessToken: "old", refreshToken: "rt", expiresAt: Self.start, region: .us)
        await #expect(throws: ZohoSignInError.expired) { try await Self.signIn(script).refresh(old) }
    }

    // MARK: Storage

    @Test func aCredentialRoundTripsThroughTheStore() throws {
        let store = Store()
        let credential = ZohoCredential(accessToken: "at", refreshToken: nil, expiresAt: Self.start, region: .jp)
        try store.writeZohoCredential(credential)
        #expect(try store.readZohoCredential() == credential)
        try store.clearZohoCredential()
        #expect(try store.readZohoCredential() == nil)
    }

    // MARK: Mail domain API

    static let accounts = #"{"status":{"code":200},"data":[{"accountId":"1","zoid":12345}]}"#

    static func domain(_ keys: String) -> String {
        #"{"status":{"code":200},"data":{"domainName":"example.com","dkimDetailList":[\#(keys)]}}"#
    }

    static let defaultKey = #"{"dkimId":"77","selector":"zmail","publicKey":"v=DKIM1; k=rsa; p=ABC","isVerified":false,"isDefault":true}"#

    @Test func theDomainClientUsesTheRegionalServerAndZohoHeader() async throws {
        let script = Script([(200, Self.accounts), (200, Self.domain(Self.defaultKey))])
        let client = ZohoMailDomainClient(region: .eu, accessToken: "at", transport: script.transport)
        let zoid = try await client.organizationID()
        let keys = try await client.dkimKeys(organizationID: zoid, domain: "example.com")
        #expect(zoid == "12345")
        #expect(keys == [ZohoDKIMKey(id: "77", selector: "zmail", publicKey: "v=DKIM1; k=rsa; p=ABC", isVerified: false, isDefault: true)])
        #expect(script.url(0) == "https://mail.zoho.eu/api/accounts")
        #expect(script.url(1) == "https://mail.zoho.eu/api/organization/12345/domains/example.com")
        #expect(script.requests[0].value(forHTTPHeaderField: "Authorization") == "Zoho-oauthtoken at")
    }

    @Test func aDomainPathCannotEscapeItsSegment() {
        #expect(ZohoMailDomainClient.domainPath("1/2", "a.com/../x") == "/api/organization/1%2F2/domains/a.com%2F..%2Fx")
    }

    @Test func anErrorInsideA200AnswerIsThrown() async {
        let script = Script([(200, #"{"status":{"code":404,"description":"not found"}}"#)])
        let client = ZohoMailDomainClient(region: .us, accessToken: "at", transport: script.transport)
        await #expect(throws: ZohoMailError.domainNotFound) {
            try await client.dkimKeys(organizationID: "1", domain: "example.com")
        }
    }

    // MARK: Provisioner

    static func provisioner(_ script: Script, store: Store, clock: Clock = Clock()) -> ZohoDKIMProvisioner {
        ZohoDKIMProvisioner(
            store: store, signIn: signIn(script, clock: clock), transport: script.transport, now: { clock.now })
    }

    static func signedIn(expiresIn: TimeInterval = 3600) throws -> Store {
        let store = Store()
        try store.writeZohoCredential(.init(
            accessToken: "at", refreshToken: "rt", expiresAt: start.addingTimeInterval(expiresIn), region: .us))
        return store
    }

    @Test func withoutASignInTheOwnerMustSignIn() async {
        let result = await Self.provisioner(Script([]), store: Store()).signatureKey(domain: "example.com")
        #expect(result == .failure(.signInNeeded))
    }

    @Test func theDefaultKeyIsUsed() async throws {
        let other = #"{"dkimId":"1","selector":"old","publicKey":"v=DKIM1; p=OLD","isDefault":false}"#
        let script = Script([(200, Self.accounts), (200, Self.domain(other + "," + Self.defaultKey))])
        let result = await Self.provisioner(script, store: try Self.signedIn()).signatureKey(domain: "example.com")
        #expect(try result.get().selector == "zmail")
    }

    @Test func withNoKeyAnAnglesiteKeyIsAdded() async throws {
        let added = #"{"status":{"code":200},"data":{"dkimId":"9","selector":"anglesite","publicKey":"v=DKIM1; k=rsa; p=NEW","isDefault":true}}"#
        let script = Script([(200, Self.accounts), (200, Self.domain("")), (200, added)])
        let result = await Self.provisioner(script, store: try Self.signedIn()).signatureKey(domain: "example.com")
        #expect(try result.get().selector == "anglesite")
        #expect(script.requests[2].httpMethod == "PUT")
        #expect(script.body(2) == #"{"isDefault":true,"keySize":2048,"mode":"addDkimDetail","selector":"anglesite"}"#)
    }

    @Test func aTokenNearExpiryIsRefreshedAndStored() async throws {
        let store = try Self.signedIn(expiresIn: 60)
        let script = Script([
            (200, #"{"access_token":"fresh","expires_in":3600}"#),
            (200, Self.accounts), (200, Self.domain(Self.defaultKey)),
        ])
        _ = await Self.provisioner(script, store: store).signatureKey(domain: "example.com")
        #expect(script.url(0) == "https://zoho.example.test/refresh")
        #expect(script.requests[1].value(forHTTPHeaderField: "Authorization") == "Zoho-oauthtoken fresh")
        #expect(try store.readZohoCredential()?.accessToken == "fresh")
        #expect(try store.readZohoCredential()?.refreshToken == "rt")
    }

    @Test func aRefusedTokenClearsTheSignIn() async throws {
        let store = try Self.signedIn()
        let script = Script([(401, #"{"status":{"code":401}}"#)])
        let result = await Self.provisioner(script, store: store).signatureKey(domain: "example.com")
        #expect(result == .failure(.signInNeeded))
        #expect(try store.readZohoCredential() == nil)
    }

    @Test func finishVerifiesThenMakesTheKeyDefault() async throws {
        let notDefault = #"{"dkimId":"9","selector":"anglesite","publicKey":"v=DKIM1; p=NEW","isVerified":false,"isDefault":false}"#
        let script = Script([
            (200, Self.accounts), (200, Self.domain(notDefault)),
            (200, #"{"status":{"code":200},"data":{"dkimstatus":true}}"#),
            (200, #"{"status":{"code":200}}"#),
        ])
        let result = await Self.provisioner(script, store: try Self.signedIn()).finish(domain: "example.com", selector: "anglesite")
        #expect(result == .success(true))
        #expect(script.body(2) == #"{"dkimId":"9","mode":"verifyDkimKey"}"#)
        #expect(script.body(3) == #"{"dkimId":"9","mode":"makeDkimDefault"}"#)
    }

    @Test func finishStopsWhenZohoCantSeeTheRecordYet() async throws {
        let notVerified = #"{"dkimId":"9","selector":"anglesite","publicKey":"v=DKIM1; p=NEW","isVerified":false,"isDefault":false}"#
        let script = Script([
            (200, Self.accounts), (200, Self.domain(notVerified)),
            (200, #"{"status":{"code":200},"data":{"dkimstatus":false}}"#),
        ])
        let result = await Self.provisioner(script, store: try Self.signedIn()).finish(domain: "example.com", selector: "anglesite")
        #expect(result == .success(false))
        #expect(script.requests.count == 3)
    }

    // MARK: Email Setup facade

    @Test func completeSignInStoresTheCredential() async throws {
        let store = Store()
        let script = Script([(200, #"{"access_token":"at","refresh_token":"rt","expires_in":3600}"#)])
        let setup = ZohoEmailSetup(signIn: Self.signIn(script), store: store, transport: script.transport)
        #expect(!setup.isSignedIn)
        let result = await setup.completeSignIn(Self.authorization)
        #expect((try? result.get()) != nil)
        #expect(setup.isSignedIn)
    }

    @Test func aDeniedSignInIsReportedAsDenied() async {
        let script = Script([(400, #"{"error":"access_denied"}"#)])
        let setup = ZohoEmailSetup(signIn: Self.signIn(script), store: Store(), transport: script.transport)
        let result = await setup.completeSignIn(Self.authorization)
        #expect(result.failure == .denied)
    }

    /// #2413 review: the proxy accepts exactly the regions the app knows a Mail server for.
    @Test func theProxyAndAppKnowTheSameRegions() throws {
        let worker = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Workers/zoho-oauth-proxy/src/worker.ts")
        let source = try String(contentsOf: worker, encoding: .utf8)
        let start = try #require(source.range(of: "ACCOUNTS_HOSTS: Record<string, string> = {"))
        let end = try #require(source.range(of: "};", range: start.upperBound..<source.endIndex))
        let keys = source[start.upperBound..<end.lowerBound].split(separator: "\n").compactMap { line -> String? in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let colon = trimmed.firstIndex(of: ":"), !trimmed.hasPrefix("//") else { return nil }
            return String(trimmed[..<colon])
        }
        #expect(Set(keys) == Set(ZohoRegion.allCases.map(\.rawValue)))
    }

    @Test func noProxyMeansNoZohoSetup() {
        #expect(ZohoConnection.proxyURL == nil || ZohoEmailSetup.live(store: Store()) != nil)
    }
}

private extension Result {
    var failure: Failure? { if case .failure(let error) = self { error } else { nil } }
}
