import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import AnglesiteCore

/// #2325: finding the zone that holds a hostname with one zone listing, and the per-level
/// lookups it falls back to when the account has more zones than one page holds.
@Suite struct CloudflareZoneLookupTests {

    // MARK: - Matching

    @Test func subdomainMatchesItsParentZone() {
        let id = HTTPCloudflareClient.closestZoneID(
            containing: "mta-sts.example.com", in: [("z1", "example.com"), ("z2", "other.org")])
        #expect(id == "z1")
    }

    @Test func apexMatchesItself() {
        #expect(HTTPCloudflareClient.closestZoneID(containing: "example.com", in: [("z1", "example.com")]) == "z1")
    }

    /// When both `example.com` and `sub.example.com` are zones, the record for
    /// `www.sub.example.com` belongs in the closer one.
    @Test func longestMatchWins() {
        let zones = [("z1", "example.com"), ("z2", "sub.example.com")]
        #expect(HTTPCloudflareClient.closestZoneID(containing: "www.sub.example.com", in: zones) == "z2")
        #expect(HTTPCloudflareClient.closestZoneID(containing: "www.example.com", in: zones) == "z1")
    }

    @Test func matchIsOnALabelBoundary() {
        #expect(HTTPCloudflareClient.closestZoneID(containing: "notexample.com", in: [("z1", "example.com")]) == nil)
    }

    @Test func matchIgnoresCase() {
        #expect(HTTPCloudflareClient.closestZoneID(containing: "MTA-STS.Example.COM", in: [("z1", "example.com")]) == "z1")
        #expect(HTTPCloudflareClient.closestZoneID(containing: "mta-sts.example.com", in: [("z1", "Example.com")]) == "z1")
    }

    @Test func noZoneMatches() {
        #expect(HTTPCloudflareClient.closestZoneID(containing: "mta-sts.example.com", in: [("z1", "example.org")]) == nil)
        #expect(HTTPCloudflareClient.closestZoneID(containing: "mta-sts.example.com", in: []) == nil)
    }

    /// A fully qualified name (trailing dot) or stray whitespace matches like the plain name.
    @Test func trailingDotAndWhitespaceStillMatch() {
        let zones = [("z1", "example.com")]
        #expect(HTTPCloudflareClient.closestZoneID(containing: "mta-sts.example.com.", in: zones) == "z1")
        #expect(HTTPCloudflareClient.closestZoneID(containing: " mta-sts.example.com \n", in: zones) == "z1")
        #expect(HTTPCloudflareClient.normalizedHostname(" MTA-STS.Example.com. ") == "mta-sts.example.com")
    }

    @Test func bareTLDNeverMatches() {
        #expect(HTTPCloudflareClient.closestZoneID(containing: "example.com", in: [("z1", "com")]) == nil)
    }

    // MARK: - Requests

    /// A typical account: one listing request, no per-level lookups.
    @Test func oneRequestWhenZonesFitOnePage() async throws {
        let log = RequestLog()
        let client = HTTPCloudflareClient(transport: zonesTransport(
            listing: [("z1", "example.com")], totalPages: 1, byName: [:], log: log))
        let id = try await client.resolveZoneID(containing: "mta-sts.example.com", apiToken: "t")
        #expect(id == "z1")
        let urls = await log.urls
        #expect(urls.count == 1)
        #expect(urls.first?.contains("/zones?status=active&per_page=50") == true)
    }

    /// More zones than one page holds: fall back to one name lookup per level, closest first.
    @Test func fallsBackToNameLookupsWhenListingIsPaged() async throws {
        let log = RequestLog()
        let client = HTTPCloudflareClient(transport: zonesTransport(
            listing: [("z9", "unrelated.org")], totalPages: 3, byName: ["example.com": "z1"], log: log))
        let id = try await client.resolveZoneID(containing: "mta-sts.example.com", apiToken: "t")
        #expect(id == "z1")
        let names = await log.urls.dropFirst().compactMap {
            URLComponents(string: $0)?.queryItems?.first { $0.name == "name" }?.value
        }
        #expect(names == ["mta-sts.example.com", "example.com"])
    }

    /// Paged, and page 1 holds the hostname itself: nothing can be closer, so no name lookups.
    @Test func pagedExactMatchOnFirstPageNeedsNoLookups() async throws {
        let log = RequestLog()
        let client = HTTPCloudflareClient(transport: zonesTransport(
            listing: [("z1", "example.com")], totalPages: 3, byName: [:], log: log))
        let id = try await client.resolveZoneID(containing: "example.com", apiToken: "t")
        #expect(id == "z1")
        #expect(await log.urls.count == 1)
    }

    /// Paged, and page 1 holds a parent: only the closer levels are asked about, and the page-1
    /// zone is the answer when none of them is a zone.
    @Test func pagedParentOnFirstPageAsksOnlyCloserLevels() async throws {
        let log = RequestLog()
        let client = HTTPCloudflareClient(transport: zonesTransport(
            listing: [("z1", "example.com")], totalPages: 3, byName: [:], log: log))
        let id = try await client.resolveZoneID(containing: "mta-sts.example.com", apiToken: "t")
        #expect(id == "z1")
        let names = await log.urls.dropFirst().compactMap {
            URLComponents(string: $0)?.queryItems?.first { $0.name == "name" }?.value
        }
        #expect(names == ["mta-sts.example.com"])
    }

    /// Paged, page 1 holds a parent, and a closer zone is on a later page: the closer one wins.
    @Test func pagedCloserZoneOnLaterPageWins() async throws {
        let log = RequestLog()
        let client = HTTPCloudflareClient(transport: zonesTransport(
            listing: [("z1", "example.com")], totalPages: 3, byName: ["sub.example.com": "z2"], log: log))
        let id = try await client.resolveZoneID(containing: "www.sub.example.com", apiToken: "t")
        #expect(id == "z2")
        let names = await log.urls.dropFirst().compactMap {
            URLComponents(string: $0)?.queryItems?.first { $0.name == "name" }?.value
        }
        #expect(names == ["www.sub.example.com", "sub.example.com"])
    }

    /// A success with no `result` is a bad answer from Cloudflare, not "no zones" (which the owner
    /// would read as "your domain isn't on Cloudflare").
    @Test func missingResultThrows() async {
        let log = RequestLog()
        let client = HTTPCloudflareClient(transport: zonesTransport(
            listing: [], totalPages: 1, byName: [:], log: log, omitResult: true))
        await #expect(throws: CloudflareError.self) {
            _ = try await client.resolveZoneID(containing: "mta-sts.example.com", apiToken: "t")
        }
    }

    /// The fallback never asks about a bare TLD.
    @Test func fallbackStopsBeforeTLD() async throws {
        let log = RequestLog()
        let client = HTTPCloudflareClient(transport: zonesTransport(
            listing: [], totalPages: 2, byName: [:], log: log))
        let id = try await client.resolveZoneID(containing: "mta-sts.example.com", apiToken: "t")
        #expect(id == nil)
        let names = await log.urls.dropFirst().compactMap {
            URLComponents(string: $0)?.queryItems?.first { $0.name == "name" }?.value
        }
        #expect(names == ["mta-sts.example.com", "example.com"])
    }
}

private actor RequestLog {
    private(set) var urls: [String] = []
    func record(_ url: String) { urls.append(url) }
}

/// `GET /zones?status=active` answers `listing` with `total_pages`; `GET /zones?name=` answers
/// from `byName` (zone name → id).
private func zonesTransport(
    listing: [(String, String)], totalPages: Int, byName: [String: String], log: RequestLog,
    omitResult: Bool = false
) -> CloudflareTransport {
    { request in
        let url = request.url!.absoluteString
        await log.record(url)
        let body: String
        if url.contains("/zones?status=active"), omitResult {
            body = #"{"success":true,"errors":[]}"#
        } else if url.contains("/zones?status=active") {
            let zones = listing.map { #"{"id":"\#($0.0)","name":"\#($0.1)","status":"active"}"# }.joined(separator: ",")
            body = #"{"success":true,"errors":[],"result":[\#(zones)],"result_info":{"page":1,"total_pages":\#(totalPages)}}"#
        } else {
            let name = URLComponents(string: url)?.queryItems?.first { $0.name == "name" }?.value ?? ""
            let zones = byName[name].map { #"{"id":"\#($0)","name":"\#(name)","status":"active"}"# } ?? ""
            body = #"{"success":true,"errors":[],"result":[\#(zones)]}"#
        }
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}
