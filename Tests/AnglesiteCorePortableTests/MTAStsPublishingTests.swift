import Testing
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AnglesiteCore

/// #2313: the MTA-STS record plan, the subdomain zone walk for attaching `mta-sts.<domain>`, and
/// the connect-and-check command. All fakes, no network.
@Suite struct MTAStsPublishingTests {
    // MARK: - Record plan

    private let sts = MTAStsPolicyAsset.DNSRecord(name: "_mta-sts.example.com", content: "v=STSv1; id=new1;")
    private let tls = MTAStsPolicyAsset.DNSRecord(name: "_smtp._tls.example.com", content: "v=TLSRPTv1; rua=mailto:tls@example.com")

    private func txt(_ id: String, _ name: String, _ content: String, type: String = "TXT") -> DNSRecord {
        DNSRecord(id: id, type: type, name: name, content: content, ttl: 1, proxied: false)
    }

    @Test func noExistingRecordIsAdded() {
        let plan = MTAStsPolicyAsset.plan(desired: [sts], existing: [])
        #expect(plan == [MTAStsDNSChange(record: sts, remove: [], add: true, needsConfirmation: false)])
    }

    @Test func identicalRecordIsKept() {
        let plan = MTAStsPolicyAsset.plan(desired: [sts], existing: [txt("r1", "_mta-sts.example.com", "\"v=STSv1; id=new1;\"")])
        #expect(plan.first?.isNoChange == true)
    }

    /// An older policy `id` is the same setting at an earlier version: replace without asking.
    @Test func olderPolicyIsReplacedWithoutAsking() {
        let old = txt("r1", "_MTA-STS.example.com", "\"v=STSv1; id=old0;\"")
        let plan = MTAStsPolicyAsset.plan(desired: [sts], existing: [old])
        #expect(plan == [MTAStsDNSChange(record: sts, remove: [old], add: true, needsConfirmation: false)])
    }

    /// The mailbox this site saved before is its own earlier value.
    @Test func previousReportMailboxIsReplacedWithoutAsking() {
        let old = txt("r2", "_smtp._tls.example.com", "v=TLSRPTv1; rua=mailto:old@example.com")
        let plan = MTAStsPolicyAsset.plan(desired: [tls], existing: [old], previousReportMailbox: "mailto:old@example.com")
        #expect(plan.first?.remove == [old])
        #expect(plan.first?.needsConfirmation == false)
    }

    /// #2320 review: a reporting service's TLS-RPT record has the same `v=` tag. Replacing it
    /// would silently stop that service's reports, so it needs the owner's approval.
    @Test func sameTagForeignReportMailboxNeedsConfirmation() {
        let vendor = txt("r2", "_smtp._tls.example.com", "v=TLSRPTv1; rua=mailto:tls@reports.vendor.example")
        #expect(MTAStsPolicyAsset.plan(desired: [tls], existing: [vendor])
            .first?.needsConfirmation == true)
        #expect(MTAStsPolicyAsset.plan(desired: [tls], existing: [vendor], previousReportMailbox: "mailto:old@example.com")
            .first?.needsConfirmation == true)
    }

    /// An MTA-STS record with anything beyond Anglesite's `v=STSv1; id=…;` shape isn't ours.
    @Test func mtaStsRecordWithExtraFieldsNeedsConfirmation() {
        let other = txt("r1", "_mta-sts.example.com", "v=STSv1; id=abc; ext=provider")
        #expect(MTAStsPolicyAsset.plan(desired: [sts], existing: [other]).first?.needsConfirmation == true)
    }

    /// A record Anglesite added carries its `anglesite:email:mta-sts` comment: always ours.
    @Test func anglesiteStampedRecordIsReplacedWithoutAsking() {
        let stamped = DNSRecord(
            id: "r2", type: "TXT", name: "_smtp._tls.example.com", content: "v=TLSRPTv1; rua=mailto:x@example.com",
            ttl: 1, proxied: false, comment: "anglesite:email:mta-sts")
        #expect(MTAStsPolicyAsset.plan(desired: [tls], existing: [stamped]).first?.needsConfirmation == false)
    }

    @Test func onlyAConnectedHostAllowsPublishingRecords() {
        #expect(MTAStsPolicyHostCommand.Outcome.ready(host: "h").allowsPublishingRecords)
        #expect(MTAStsPolicyHostCommand.Outcome.connectedNotServingYet(host: "h").allowsPublishingRecords)
        #expect(!MTAStsPolicyHostCommand.Outcome.siteNotPublished.allowsPublishingRecords)
        #expect(!MTAStsPolicyHostCommand.Outcome.notConnected(host: "h").allowsPublishingRecords)
        #expect(!MTAStsPolicyHostCommand.Outcome.inUseElsewhere(host: "h", ownedBy: "w").allowsPublishingRecords)
        #expect(!MTAStsPolicyHostCommand.Outcome.noToken.allowsPublishingRecords)
        #expect(!MTAStsPolicyHostCommand.Outcome.failed(host: "h").allowsPublishingRecords)
    }

    /// Anything that isn't the same kind of record needs the owner's approval first.
    @Test func unrelatedRecordNeedsConfirmation() {
        let other = txt("r3", "_mta-sts.example.com", "verification=abc")
        let plan = MTAStsPolicyAsset.plan(desired: [sts], existing: [other])
        #expect(plan == [MTAStsDNSChange(record: sts, remove: [other], add: true, needsConfirmation: true)])
    }

    /// Two records at one name make the policy invalid: keep the identical one, remove the rest.
    @Test func duplicateNextToIdenticalIsRemoved() {
        let same = txt("r1", "_mta-sts.example.com", "v=STSv1; id=new1;")
        let old = txt("r2", "_mta-sts.example.com", "v=STSv1; id=old0;")
        let plan = MTAStsPolicyAsset.plan(desired: [sts], existing: [old, same])
        #expect(plan == [MTAStsDNSChange(record: sts, remove: [old], add: false, needsConfirmation: false)])
    }

    @Test func otherNamesAndTypesAreIgnored() {
        let existing = [
            txt("a", "example.com", "v=spf1 -all"),
            txt("b", "_mta-sts.example.com", "mta-sts.example.com.", type: "CNAME"),
            txt("c", "_mta-sts.other.example", "v=STSv1; id=zzz;"),
        ]
        let plan = MTAStsPolicyAsset.plan(desired: [sts, tls], existing: existing)
        #expect(plan.allSatisfy { $0.remove.isEmpty && $0.add && !$0.needsConfirmation })
    }

    @Test func policyHostIsMtaStsLabel() {
        #expect(MTAStsPolicyAsset.policyHost(for: "example.com") == "mta-sts.example.com")
    }

    @Test func policyBodyCheck() {
        let body = "version: STSv1\nmode: testing\nmx: mx.example.com\nmax_age: 604800\n"
        #expect(MTAStsPolicyHostCommand.isPolicy(body, mode: .testing))
        #expect(!MTAStsPolicyHostCommand.isPolicy(body, mode: .enforce))
        #expect(!MTAStsPolicyHostCommand.isPolicy("<html>Not found</html>", mode: .testing))
    }

    // MARK: - Zone walk for a subdomain attach

    /// `mta-sts.example.com` is not a zone; its parent is. The attach must use the parent's zone
    /// id instead of reporting "not connected" forever.
    @Test func attachSubdomainUsesParentZone() async throws {
        let recorder = RequestRecorder()
        let client = HTTPCloudflareClient(transport: cloudflareTransport(zones: ["example.com": "zone1"], recorder: recorder))
        let result = try await client.attachWorkersCustomDomain(
            hostname: "mta-sts.example.com", workerScriptName: "my-site", apiToken: "t")
        #expect(result == .attached)
        let put = await recorder.requests.first { $0.method == "PUT" }
        #expect(put?.body?.contains(#""zone_id":"zone1""#) == true)
        #expect(put?.body?.contains(#""hostname":"mta-sts.example.com""#) == true)
    }

    /// A fully qualified hostname (trailing dot) finds its zone and is attached without the dot.
    @Test func attachTrailingDotHostnameIsNormalized() async throws {
        let recorder = RequestRecorder()
        let client = HTTPCloudflareClient(transport: cloudflareTransport(zones: ["example.com": "zone1"], recorder: recorder))
        let result = try await client.attachWorkersCustomDomain(
            hostname: "mta-sts.example.com.", workerScriptName: "my-site", apiToken: "t")
        #expect(result == .attached)
        let put = await recorder.requests.first { $0.method == "PUT" }
        #expect(put?.body?.contains(#""hostname":"mta-sts.example.com""#) == true)
        #expect(put?.body?.contains(#"mta-sts.example.com.""#) == false)
    }

    /// No zone at any level: not connected, after one zone listing (#2325) and no write.
    @Test func attachWithNoZoneIsNotConnected() async throws {
        let recorder = RequestRecorder()
        let client = HTTPCloudflareClient(transport: cloudflareTransport(zones: [:], recorder: recorder))
        let result = try await client.attachWorkersCustomDomain(
            hostname: "mta-sts.example.com", workerScriptName: "my-site", apiToken: "t")
        #expect(result == .zoneNotFound)
        let requests = await recorder.requests
        #expect(requests.count == 1)
        #expect(requests.first?.url.contains("/zones?status=active") == true)
    }

    // MARK: - Connect-and-check command

    private func makeSite(projectName: String? = "my-site") throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mta-sts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let projectName {
            try "CF_PROJECT_NAME=\(projectName)\n".write(
                to: dir.appendingPathComponent(WebsiteAnalyticsAsset.configRelativePath), atomically: true, encoding: .utf8)
        }
        return dir
    }

    private let settings = MTAStsPolicyAsset.Settings(mode: .testing, domain: "example.com", mxHosts: "mx.example.com")
    private let policy = "version: STSv1\nmode: testing\nmx: mx.example.com\nmax_age: 604800\n"

    private func command(
        attach: Result<CustomDomainAttachResult, CloudflareError> = .success(.attached),
        token: String? = "t",
        status: Int = 200, body: String = "", finalURL: String? = nil
    ) -> (MTAStsPolicyHostCommand, AttachRecorder) {
        let writer = AttachRecorder(result: attach)
        let transport: CloudflareTransport = { request in
            let url = finalURL.flatMap(URL.init(string:)) ?? request.url!
            return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        return (MTAStsPolicyHostCommand(client: writer, tokenProvider: { token }, transport: transport), writer)
    }

    @Test func readyWhenAttachedAndServingPolicy() async throws {
        let dir = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (cmd, writer) = command(body: policy)
        #expect(await cmd.run(settings: settings, siteDirectory: dir) == .ready(host: "mta-sts.example.com"))
        #expect(await writer.calls == ["mta-sts.example.com→my-site"])
    }

    @Test func alreadyAttachedStillChecksPolicy() async throws {
        let dir = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (cmd, _) = command(attach: .success(.alreadyAttached), status: 404)
        #expect(await cmd.run(settings: settings, siteDirectory: dir) == .connectedNotServingYet(host: "mta-sts.example.com"))
    }

    /// RFC 8461 §3.3: senders don't follow redirects. The production transport doesn't either,
    /// so a redirect arrives as its 3xx — even one that stays on the same host (#2320 review).
    @Test(arguments: [301, 302, 307, 308])
    func redirectStatusIsNotReady(status: Int) async throws {
        let dir = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (cmd, _) = command(status: status, body: "")
        #expect(await cmd.run(settings: settings, siteDirectory: dir) == .connectedNotServingYet(host: "mta-sts.example.com"))
    }

    /// Belt and braces: if a redirect were followed anyway, the final URL differs from the one
    /// asked for, and that is not ready either.
    @Test func followedRedirectIsNotReady() async throws {
        let dir = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (cmd, _) = command(body: policy, finalURL: "https://mta-sts.example.com/.well-known/mta-sts.txt/")
        #expect(await cmd.run(settings: settings, siteDirectory: dir) == .connectedNotServingYet(host: "mta-sts.example.com"))
    }

    @Test func wrongModeIsNotReady() async throws {
        let dir = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (cmd, _) = command(body: policy.replacingOccurrences(of: "testing", with: "enforce"))
        #expect(await cmd.run(settings: settings, siteDirectory: dir) == .connectedNotServingYet(host: "mta-sts.example.com"))
    }

    @Test func unpublishedSiteIsReportedBeforeAnyNetworkCall() async throws {
        let dir = try makeSite(projectName: nil)
        defer { try? FileManager.default.removeItem(at: dir) }
        let (cmd, writer) = command()
        #expect(await cmd.run(settings: settings, siteDirectory: dir) == .siteNotPublished)
        #expect(await writer.calls.isEmpty)
    }

    @Test func noTokenIsReported() async throws {
        let dir = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (cmd, _) = command(token: nil)
        #expect(await cmd.run(settings: settings, siteDirectory: dir) == .noToken)
    }

    @Test func zoneNotFoundIsNotConnected() async throws {
        let dir = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (cmd, _) = command(attach: .success(.zoneNotFound))
        #expect(await cmd.run(settings: settings, siteDirectory: dir) == .notConnected(host: "mta-sts.example.com"))
    }

    @Test func hostOwnedByAnotherWorkerIsNeverMoved() async throws {
        let dir = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (cmd, _) = command(attach: .success(.conflict(ownedBy: "other-site")))
        #expect(await cmd.run(settings: settings, siteDirectory: dir)
            == .inUseElsewhere(host: "mta-sts.example.com", ownedBy: "other-site"))
    }

    @Test func attachErrorIsFailed() async throws {
        let dir = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (cmd, _) = command(attach: .failure(.unauthorized))
        #expect(await cmd.run(settings: settings, siteDirectory: dir) == .failed(host: "mta-sts.example.com"))
    }
}

// MARK: - Fakes

private actor RequestRecorder {
    struct Request: Sendable { let method: String; let url: String; let body: String? }
    private(set) var requests: [Request] = []
    func record(_ request: Request) { requests.append(request) }
}

/// A Cloudflare v4 API fake: `zones` maps zone name → id, for the one-page zone listing and for
/// `/zones?name=` lookups; the account and Workers-domain endpoints answer with one account and
/// no existing attachment.
private func cloudflareTransport(zones: [String: String], recorder: RequestRecorder) -> CloudflareTransport {
    { request in
        let url = request.url!.absoluteString
        await recorder.record(.init(
            method: request.httpMethod ?? "GET", url: url,
            body: request.httpBody.map { String(decoding: $0, as: UTF8.self) }))
        let result: String
        if url.contains("/zones?status=active") {
            result = "[" + zones.map { #"{"id":"\#($0.value)","name":"\#($0.key)","status":"active"}"# }
                .joined(separator: ",") + "]"
        } else if url.contains("/zones?name=") {
            let name = URLComponents(string: url)?.queryItems?.first { $0.name == "name" }?.value ?? ""
            result = zones[name].map { #"[{"id":"\#($0)","name":"\#(name)","status":"active"}]"# } ?? "[]"
        } else if url.contains("/accounts?") {
            result = #"[{"id":"acct1"}]"#
        } else if url.contains("/workers/domains?hostname=") {
            result = "[]"
        } else {
            result = "{}"
        }
        let body = #"{"success":true,"errors":[],"messages":[],"result":\#(result)}"#
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

/// Records `attachWorkersCustomDomain` calls and answers with a fixed result; every other write
/// is a no-op this suite never reaches.
private actor AttachRecorder: CloudflareWriting {
    let result: Result<CustomDomainAttachResult, CloudflareError>
    private(set) var calls: [String] = []
    init(result: Result<CustomDomainAttachResult, CloudflareError>) { self.result = result }

    func attachWorkersCustomDomain(hostname: String, workerScriptName: String, apiToken: String) async throws -> CustomDomainAttachResult {
        calls.append("\(hostname)→\(workerScriptName)")
        return try result.get()
    }
    func enableDNSSEC(zoneID: String, apiToken: String) async throws {}
    func setAlwaysUseHTTPS(zoneID: String, enabled: Bool, apiToken: String) async throws {}
    func setHSTS(zoneID: String, maxAge: Int, includeSubdomains: Bool, preload: Bool, apiToken: String) async throws {}
    func addDNSRecord(zoneID: String, record: DNSRecordPayload, apiToken: String) async throws {}
    func deleteDNSRecord(zoneID: String, recordID: String, apiToken: String) async throws {}
    func setBotFightMode(zoneID: String, enabled: Bool, apiToken: String) async throws {}
    func createWAFCustomRule(zoneID: String, rule: WAFRulePayload, apiToken: String) async throws {}
    func setSpeedBrain(zoneID: String, enabled: Bool, apiToken: String) async throws {}
    func setECH(zoneID: String, enabled: Bool, apiToken: String) async throws {}
    func enableZstandardCompression(zoneID: String, apiToken: String) async throws {}
    func setPageShield(zoneID: String, enabled: Bool, apiToken: String) async throws {}
    func enableOnionRouting(zoneID: String, enabled: Bool, apiToken: String) async throws {}
    func setMarkdownForAgents(hostname: String, enabled: Bool, apiToken: String) async throws -> Bool { true }
}
