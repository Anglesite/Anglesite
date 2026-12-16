// The owner-facing classification of `MicropubError` (#2292): each case maps to the kind the
// iPhone composer and the Mac's restricted-post path word their copy from, and the technical
// detail keeps the status and the server's answer for Show Details.
import Foundation
import Testing
@testable import AnglesiteCore

@Suite("MicropubError owner-facing kind")
struct MicropubFailureKindTests {
    @Test("every MicropubError case maps to its owner-facing kind")
    func kinds() {
        #expect(MicropubError.unauthorized.failureKind == .signInRequired)
        #expect(MicropubError.requestFailed(status: 422, body: "").failureKind == .declined)
        #expect(MicropubError.decodingFailed("x").failureKind == .unconfirmed)
        #expect(MicropubError.mediaEndpointNotConfigured.failureKind == .noMediaEndpoint)
        #expect(MicropubError.dpopUnavailable.failureKind == .signingUnavailable)
        #expect(MicropubError.serverError(status: 503, body: "").failureKind == .serverTrouble)
        #expect(MicropubError.unreachable("offline").failureKind == .unreachable)
    }

    @Test("the detail keeps the status and the start of the site's answer")
    func detailKeepsStatusAndBody() {
        let detail = MicropubError.requestFailed(status: 422, body: "  bad mf2  ").technicalDetail
        #expect(detail.contains("HTTP 422"))
        #expect(detail.hasSuffix("bad mf2"))
        #expect(!MicropubError.serverError(status: 502, body: "").technicalDetail.contains("\n"))
    }

    @Test("a long answer, such as an HTML error page, is clipped")
    func longBodyIsClipped() {
        let page = String(repeating: "<p>error</p>", count: 200)
        let detail = MicropubError.serverError(status: 500, body: page).technicalDetail
        #expect(detail.count < 600)
        #expect(detail.hasSuffix("…"))
    }
}
