import Testing
import Foundation
@testable import AnglesiteCore
import AnglesiteTestSupport

/// The settings and the sign-in that a pull needs. What a pull does with the messages is in
/// `FormMessagesTests`, which also runs on Linux and Windows.
@Suite(.serialized)
struct InboxSubmissionSyncTests {
    private static func response(_ status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: URL(string: "https://api.cloudflare.com/")!, statusCode: status,
                         httpVersion: nil, headerFields: nil)!
    }

    @Test("pullIfConfigured no-ops when the site has no inbox capture settings")
    func noOpsWithoutConfiguration() async {
        let fm = FileManager.default
        let configDir = fm.temporaryDirectory.appendingPathComponent("inbox-sync-config-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: configDir) }

        let outcome = await InboxSubmissionSync.pullIfConfigured(
            configDirectory: configDir,
            secretStore: InMemorySecretStore(token: "unused"))
        #expect(outcome == .notConfigured)
    }

    @Test("pullIfConfigured no-ops when only the account id is set")
    func noOpsWithPartialConfigurationMissingNamespace() async throws {
        let fm = FileManager.default
        let configDir = fm.temporaryDirectory.appendingPathComponent("inbox-sync-config-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: configDir) }
        try await SiteConfigStore(configDirectory: configDir).save(
            SiteSettings(provisionedWorkerResources: .init(inboxAccountID: "acct1")))

        let outcome = await InboxSubmissionSync.pullIfConfigured(
            configDirectory: configDir,
            secretStore: InMemorySecretStore(token: "unused"))
        #expect(outcome == .notConfigured)
    }

    @Test("pullIfConfigured no-ops (with no network call) when both ids are set but no token is stored")
    func noOpsWithBothIDsSetButNoToken() async throws {
        // `CloudflareAPICredentials.resolve()` (#1211) checks this env var before falling back to
        // `secretStore` — claim it cleared via the shared coordinator so a concurrent "set" test
        // elsewhere in this target (#1282's cross-suite leak, #1211 review) can't turn this into a
        // false pass. Released afterward regardless of outcome.
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimClear()
        defer { cfToken.release() }
        let fm = FileManager.default
        let configDir = fm.temporaryDirectory.appendingPathComponent("inbox-sync-config-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: configDir) }
        try await SiteConfigStore(configDirectory: configDir).save(
            SiteSettings(provisionedWorkerResources: .init(inboxKVNamespaceID: "ns1", inboxAccountID: "acct1")))

        let outcome = await InboxSubmissionSync.pullIfConfigured(
            configDirectory: configDir,
            secretStore: InMemorySecretStore(token: nil),
            transport: { _ in
                Issue.record("transport must not be called when no Cloudflare token is available")
                struct UnexpectedNetworkCall: Error {}
                throw UnexpectedNetworkCall()
            })
        #expect(outcome == .signedOut)
    }

    @Test("pullIfConfigured resolves the token via secretStore and pulls, stores, deletes")
    func resolvesTokenAndStores() async throws {
        // Claim the env var cleared (#1289 review) so this positive path actually exercises
        // `secretStore` rather than possibly getting a passing token from an ambient/leaked
        // CLOUDFLARE_API_TOKEN (#1282) without ever going near `InMemorySecretStore` — the Authorization
        // header assertion below is what pins that this really came from the injected store.
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimClear()
        defer { cfToken.release() }
        let fm = FileManager.default
        let configDir = fm.temporaryDirectory.appendingPathComponent("inbox-sync-config-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: configDir) }
        try await SiteConfigStore(configDirectory: configDir).save(
            SiteSettings(provisionedWorkerResources: .init(inboxKVNamespaceID: "ns1", inboxAccountID: "acct1")))

        let keysBody = Data("""
        {"success": true, "result": [{"name": "inbox:abc"}]}
        """.utf8)
        let submissionBody = Data("""
        {"id": "abc", "subject": "Hello", "from": "a@example.com", "message": "Hi", "receivedAt": "2026-07-10T00:00:00Z"}
        """.utf8)
        let deleted = DeletedIDs()
        let seenAuthorization = SeenHeader()

        let outcome = await InboxSubmissionSync.pullIfConfigured(
            configDirectory: configDir,
            secretStore: InMemorySecretStore(token: "token"),
            transport: { request in
                await seenAuthorization.record(request.value(forHTTPHeaderField: "Authorization"))
                if request.httpMethod == "DELETE" {
                    await deleted.append(String(request.url!.lastPathComponent.dropFirst("inbox:".count)))
                    return (Data(), Self.response(200))
                }
                if request.url!.path.hasSuffix("/keys") { return (keysBody, Self.response(200)) }
                if request.url!.path.hasSuffix("/values/inbox:abc") { return (submissionBody, Self.response(200)) }
                return (Data(), Self.response(404))
            })
        #expect(outcome == .received(1))
        #expect(FormMessageStore(configDirectory: configDir).messages().map(\.id) == ["abc"])
        let deletedIDs = await deleted.values
        #expect(deletedIDs == ["abc"])
        #expect(await seenAuthorization.value == "Bearer token")
    }

    @Test("a message that the owner deleted doesn't come back when the site opens again")
    @MainActor
    func deletedMessageStaysDeleted() async throws {
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimClear()
        defer { cfToken.release() }
        let configDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("inbox-sync-config-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: configDir) }
        try await SiteConfigStore(configDirectory: configDir).save(
            SiteSettings(provisionedWorkerResources: .init(inboxKVNamespaceID: "ns1", inboxAccountID: "acct1")))

        // Cloudflare refuses each delete, so it lists the message every time.
        let pull: FormMessagesModel.Pull = { configDirectory in
            await InboxSubmissionSync.pullIfConfigured(
                configDirectory: configDirectory, secretStore: InMemorySecretStore(token: "token"),
                transport: { request in
                    if request.httpMethod == "DELETE" { return (Data(), Self.response(500)) }
                    let body = request.url!.path.hasSuffix("/keys")
                        ? #"{"success": true, "result": [{"name": "inbox:abc"}]}"#
                        : #"{"id": "abc", "subject": "Hello", "from": "a@example.com", "message": "Hi", "receivedAt": "2026-07-10T00:00:00Z"}"#
                    return (Data(body.utf8), Self.response(200))
                })
        }
        let model = FormMessagesModel(pull: pull)
        model.configure(configDirectory: configDir)
        await model.check()
        await model.delete(try #require(model.messages.first))

        #expect(await pull(configDir) == .received(0), "as `PreviewModel` does when the site opens")
        #expect(FormMessageStore(configDirectory: configDir).messages().isEmpty)
    }
}

private actor DeletedIDs {
    private(set) var values: [String] = []
    func append(_ id: String) { values.append(id) }
}

private actor SeenHeader {
    private(set) var value: String?
    func record(_ value: String?) { self.value = value }
}
