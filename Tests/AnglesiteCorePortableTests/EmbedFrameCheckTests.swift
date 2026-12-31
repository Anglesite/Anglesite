import Foundation
import Testing
@testable import AnglesiteCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// #2944: whether a service lets the owner's site show one of its pages in a frame.
struct EmbedFrameCheckTests {
    private static func check(status: Int = 200, headers: [String: String] = [:], siteHost: String? = "shop.example") async throws -> EmbedFrameCheck.Answer {
        let address = try EmbedAddress.parse("https://calendar.example.com/page").get()
        let check = EmbedFrameCheck(transport: { request in
            #expect(request.url == address.url)
            #expect(request.value(forHTTPHeaderField: "User-Agent") == nil)
            return (Data(), HTTPURLResponse(url: address.url, statusCode: status, httpVersion: nil, headerFields: headers)!)
        })
        return await check(address, siteHost: siteHost)
    }

    @Test("a page that refuses frames", arguments: [
        ["X-Frame-Options": "SAMEORIGIN"], ["X-Frame-Options": "deny"], ["X-Frame-Options": "SAMEORIGIN, SAMEORIGIN"],
        ["Content-Security-Policy": "frame-ancestors 'none'"], ["Content-Security-Policy": "default-src *; Frame-Ancestors 'self'"],
        ["Content-Security-Policy": "frame-ancestors 'self' https://partner.example"],
        ["Content-Security-Policy": "frame-ancestors *.shop.example"],
        // Each of two policies must allow it.
        ["Content-Security-Policy": "frame-ancestors *, frame-ancestors 'none'"],
    ])
    func refuses(headers: [String: String]) async throws {
        #expect(try await Self.check(headers: headers) == .refused)
    }

    @Test("a page that doesn't", arguments: [
        [:], ["Content-Security-Policy": "default-src 'self'"], ["X-Frame-Options": "ALLOWALL"],
        ["Content-Security-Policy": "frame-ancestors *"], ["Content-Security-Policy": "frame-ancestors https:"],
        ["Content-Security-Policy": "frame-ancestors https://shop.example:443"], ["Content-Security-Policy": "frame-ancestors *.example"],
        // Browsers leave X-Frame-Options alone when the policy says who may show the page.
        ["Content-Security-Policy": "frame-ancestors *", "X-Frame-Options": "DENY"],
    ])
    func allows(headers: [String: String]) async throws {
        #expect(try await Self.check(headers: headers) == .notRefused)
    }

    @Test("nobody knows whether a site with no address yet is in a list of sites")
    func noSiteAddress() async throws {
        #expect(try await Self.check(headers: ["Content-Security-Policy": "frame-ancestors https://partner.example"], siteHost: nil) == .notRefused)
        #expect(try await Self.check(headers: ["Content-Security-Policy": "frame-ancestors 'none'"], siteHost: nil) == .refused)
    }

    @Test("an error page or no answer says nothing about the page that a visitor gets")
    func noAnswer() async throws {
        for status in [403, 404, 429, 500] {
            #expect(try await Self.check(status: status, headers: ["X-Frame-Options": "DENY"]) == .notRefused)
        }
        let address = try EmbedAddress.parse("https://calendar.example.com/page").get()
        let offline = EmbedFrameCheck(transport: { _ in throw URLError(.notConnectedToInternet) })
        #expect(await offline(address) == .notRefused)
    }
}
