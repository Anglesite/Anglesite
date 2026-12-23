import Testing
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import AnglesiteTestSupport
@testable import AnglesiteCore

/// `WorkersAI` answers the chat with the Cloudflare sign-in. The account lookup goes through a
/// fake Cloudflare transport and the chat request through a stub `URLProtocol`.
@Suite(.serialized) struct WorkersAITests {
    private final class ChatStub: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var status = 200
        nonisolated(unsafe) static var body = ""
        nonisolated(unsafe) static var requests: [URLRequest] = []

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            Self.requests.append(request)
            let head = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: head, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(Self.body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func next() -> Int { lock.withLock { count += 1; return count } }
        var value: Int { lock.withLock { count } }
    }

    private let context = AssistantContext(siteID: "s1", siteDirectory: URL(fileURLWithPath: "/tmp/s1"))

    private func assistant(
        accountStatus: Int = 200, lookups: Counter = Counter(), token: @escaping @Sendable () async -> String? = { "tok" }
    ) -> ExternalLLMBackend {
        ChatStub.requests = []
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ChatStub.self]
        let client = HTTPCloudflareClient(transport: { request in
            _ = lookups.next()
            return (Data(#"{"success":true,"errors":[],"result":[{"id":"acct1"}]}"#.utf8),
                    HTTPURLResponse(url: request.url!, statusCode: accountStatus, httpVersion: nil, headerFields: nil)!)
        })
        return WorkersAI.makeAssistant(
            client: client, tokenProvider: token, urlSession: URLSession(configuration: configuration))
    }

    @Test func asksTheAccountsOwnEndpointWithTheSignIn() async throws {
        let request = try await assistant().makeURLRequest(messages: [.init(role: "user", content: "hello")])
        #expect(request.url?.absoluteString
            == "https://api.cloudflare.com/client/v4/accounts/acct1/ai/v1/chat/completions")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
        let data = try #require(request.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(body["model"] as? String == "@cf/zai-org/glm-4.7-flash")
        #expect(body["max_completion_tokens"] as? Int == 4_096)
    }

    @Test func usesARefreshedSignInAndLooksUpTheAccountOncePerSignIn() async throws {
        let turns = Counter()
        let lookups = Counter()
        // The first two turns have one token, the third a refreshed one.
        let assistant = assistant(lookups: lookups, token: { turns.next() < 3 ? "first" : "second" })
        var sent: [String?] = []
        for _ in 0..<3 {
            sent.append(try await assistant.makeURLRequest(messages: []).value(forHTTPHeaderField: "Authorization"))
        }
        #expect(sent == ["Bearer first", "Bearer first", "Bearer second"])
        #expect(lookups.value == 2)
    }

    @Test func streamsAnAnswer() async throws {
        ChatStub.status = 200
        ChatStub.body = """
            data: {"choices":[{"delta":{"content":"Hel"}}]}

            data: {"choices":[{"delta":{"content":"lo"}}]}

            data: [DONE]


            """
        let assistant = assistant()
        #expect(assistant.capabilities.providerName == "Cloudflare Workers AI")
        var text = ""
        for await event in try await assistant.converse(prompt: "hi", context: context) {
            if case .textDelta(let delta) = event { text += delta }
        }
        #expect(text == "Hello")
    }

    @Test func saysWhenTheOwnerIsNotSignedIn() async throws {
        await #expect(throws: WorkersAI.Failure.notSignedIn) {
            _ = try await assistant(token: { nil }).converse(prompt: "hi", context: context)
        }
        await #expect(throws: WorkersAI.Failure.notAllowed(detail: nil)) {
            _ = try await assistant(accountStatus: 403).converse(prompt: "hi", context: context)
        }
        #expect(ChatStub.requests.isEmpty)
    }

    @Test func saysWhenTheFreeAmountIsUsedUp() async throws {
        let body = #"{"success":false,"errors":[{"code":3036,"message":"You have used up your daily free allocation of 10,000 neurons."}]}"#
        ChatStub.status = 429
        ChatStub.body = body
        await #expect(throws: WorkersAI.Failure.dailyLimit(detail: "HTTP 429: \(body)")) {
            _ = try await assistant().converse(prompt: "hi", context: context)
        }
    }

    @Test func readsCloudflaresOtherRefusals() {
        func code(_ code: Int) -> String { #"{"errors":[{"code":\#(code),"message":"m"}]}"# }
        #expect(WorkersAI.failure(status: 429, body: code(3040)) == .busy(detail: "HTTP 429: \(code(3040))"))
        #expect(WorkersAI.failure(status: 429, body: "daily free allocation") == .dailyLimit(detail: "HTTP 429: daily free allocation"))
        #expect(WorkersAI.failure(status: 403, body: nil) == .notAllowed(detail: "HTTP 403"))
        #expect(WorkersAI.failure(status: 403, body: code(5035)) == .refused(detail: "HTTP 403: \(code(5035))"))
        #expect(WorkersAI.failure(status: 502, body: nil) == .busy(detail: "HTTP 502"))
        #expect(WorkersAI.failure(status: 404, body: nil) == .refused(detail: "HTTP 404"))
    }

    @Test func isUsedOnlyWhenChosen() {
        let scratch = TemporaryUserDefaults()
        defer { scratch.cleanup() }
        let settings = AppSettings(defaults: scratch.defaults)
        #expect(AssistantBackendResolver.resolveActiveWorkersAIAssistant(appSettings: settings) == nil)
        settings.activeAssistantBackend = "externalLLM"
        #expect(AssistantBackendResolver.resolveActiveWorkersAIAssistant(appSettings: settings) == nil)
        settings.activeAssistantBackend = WorkersAI.backendID
        #expect(AssistantBackendResolver.resolveActiveWorkersAIAssistant(appSettings: settings) != nil)
        #expect(AssistantBackendResolver.resolveActiveExternalLLMAssistant(appSettings: settings) == nil)
    }
}
