import AnglesiteTestSupport
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Synchronization
import Testing
@testable import AnglesiteAppCore
@testable import AnglesiteCore

/// The question before the first publish of a copied website (#1615).
@Suite("The question whether a copied website is the owner's")
@MainActor
struct WebsiteProofModelTests {
    private final class Old: Sendable {
        let page = Mutex("<title>Pots</title>")
        let status = Mutex(200)
    }

    private let website = CopiedWebsite(address: URL(string: "https://old.example/")!, code: "anglesite-abcdefghjk")

    private func withSite(_ body: (URL) async throws -> Void) async throws {
        let config = FileManager.default.temporaryDirectory.appendingPathComponent("proof-model-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: config) }
        try SiteConfigStore.write(SiteSettings(copiedWebsite: website), to: config)
        try await body(config)
    }

    private func makeModel(_ old: Old, ownsDomain: Bool = false) -> WebsiteProofModel {
        WebsiteProofModel(
            proof: WebsiteProof(
                ownsDomain: { _ in ownsDomain },
                transport: { request, _ in
                    let page = old.page.withLock { Data($0.utf8) }, status = old.status.withLock { $0 }
                    return (page, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "text/html"])!)
                }, logCenter: LogCenter()))
    }

    @Test("a domain in the owner's Cloudflare account answers the question by itself")
    func domain() async throws {
        try await withSite { config in
            let model = makeModel(Old(), ownsDomain: true)
            var goesOn = 0
            model.ask(about: website, configDirectory: config) { goesOn += 1 }
            #expect(model.isPresented && model.state == .checking)
            await model.work?.value
            #expect(!model.isPresented && goesOn == 1)
            #expect(WebsiteProof.missing(configDirectory: config) == nil)
        }
    }

    @Test("the code on the old website lets the publish go on, and nothing else does")
    func code() async throws {
        try await withSite { config in
            let old = Old()
            let model = makeModel(old)
            var goesOn = 0
            model.ask(about: website, configDirectory: config) { goesOn += 1 }
            await model.work?.value
            // The first look isn't a mistake of the owner.
            #expect(model.isPresented && model.state == .waiting)

            model.check()
            await model.work?.value
            #expect(model.state == .codeMissing)

            old.status.withLock { $0 = 500 }
            model.check()
            await model.work?.value
            guard case .failed = model.state else { Issue.record("got \(model.state)"); return }
            #expect(goesOn == 0 && WebsiteProof.missing(configDirectory: config) == website)

            old.status.withLock { $0 = 200 }
            old.page.withLock { $0 = "<title>Pots \(website.code)</title>" }
            model.check()
            await model.work?.value
            #expect(!model.isPresented && goesOn == 1)
            #expect(WebsiteProof.missing(configDirectory: config) == nil)
        }
    }

    @Test("Cancel publishes nothing, also when the proof comes at the same time")
    func cancel() async throws {
        try await withSite { config in
            let model = makeModel(Old(), ownsDomain: true)
            var goesOn = 0
            model.ask(about: website, configDirectory: config) { goesOn += 1 }
            let work = model.work
            model.cancel()
            await work?.value
            #expect(!model.isPresented && goesOn == 0)
        }
    }
}
