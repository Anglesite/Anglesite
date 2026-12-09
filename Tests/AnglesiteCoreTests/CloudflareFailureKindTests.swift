import Testing
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AnglesiteCore

@Suite("CloudflareFailureKind (#2454 review)")
struct CloudflareFailureKindTests {
    @Test("a request that never left the Mac is a connection failure, read or write")
    func neverSent() {
        let offline = URLError(.notConnectedToInternet)
        guard case .connection = CloudflareFailureKind.classify(offline, isWrite: false) else {
            Issue.record("read offline should be .connection"); return
        }
        guard case .connection = CloudflareFailureKind.classify(offline, isWrite: true) else {
            Issue.record("write offline should be .connection"); return
        }
    }

    @Test("a write that lost its answer is unconfirmed; a read that did is a connection failure")
    func lostAfterSending() {
        let lost = URLError(.networkConnectionLost)
        guard case .writeUnconfirmed = CloudflareFailureKind.classify(lost, isWrite: true) else {
            Issue.record("write lost should be .writeUnconfirmed"); return
        }
        guard case .connection = CloudflareFailureKind.classify(lost, isWrite: false) else {
            Issue.record("read lost should be .connection"); return
        }
    }

    @Test("on a write, a 5xx or an unreadable reply is unconfirmed; a 429 or a refusal is not")
    func writeStatuses() {
        #expect(CloudflareFailureKind.classify(CloudflareError.http(status: 503), isWrite: true) == .writeUnconfirmed(detail: "HTTP 503"))
        guard case .writeUnconfirmed = CloudflareFailureKind.classify(CloudflareError.malformedResponse, isWrite: true) else {
            Issue.record("unreadable write reply should be .writeUnconfirmed"); return
        }
        #expect(CloudflareFailureKind.classify(CloudflareError.http(status: 429), isWrite: true) == .cloudflare(.http(status: 429)))
        #expect(CloudflareFailureKind.classify(CloudflareError.unauthorized, isWrite: true) == .cloudflare(.unauthorized))
        #expect(CloudflareFailureKind.classify(CloudflareError.http(status: 503), isWrite: false) == .cloudflare(.http(status: 503)))
    }

    @Test("a failed lookup before the write counts as a read; a failure after acceptance is unconfirmed")
    func wrappers() {
        let before = CloudflareRequestNotSent(underlying: CloudflareError.http(status: 500))
        #expect(CloudflareFailureKind.classify(before, isWrite: true) == .cloudflare(.http(status: 500)))
        let after = CloudflareWriteUnconfirmed(underlying: CloudflareError.api(message: "missing registration state"))
        guard case .writeUnconfirmed = CloudflareFailureKind.classify(after, isWrite: true) else {
            Issue.record("failure after acceptance should be .writeUnconfirmed"); return
        }
    }
}
