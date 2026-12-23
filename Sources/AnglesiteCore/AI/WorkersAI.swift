import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Cloudflare Workers AI as the assistant's model: the first choice after the on-device one
/// (docs/specs/2026-12-22-cloudflare-first-providers-decision.md). It speaks the OpenAI chat
/// protocol, so `ExternalLLMBackend` runs the conversation, and it uses the Cloudflare sign-in,
/// so there is no key to paste.
///
/// Needs the "Workers AI Read" permission (`AnglesiteTokenTemplate`).
public enum WorkersAI {
    /// The `AppSettings.activeAssistantBackend` value that selects it.
    public static let backendID = "workersAI"

    /// A model that the free plan can use. Cloudflare keeps some models for Workers Paid
    /// (https://developers.cloudflare.com/changelog/post/2026-07-28-models-require-workers-paid/).
    public static let model = "@cf/zai-org/glm-4.7-flash"

    /// Enough for a long answer and the thinking before it.
    static let maxCompletionTokens = 4_096

    /// Why a turn couldn't start. `detail` is Cloudflare's reply, for Show Details.
    public enum Failure: Error, Sendable, Equatable {
        /// Not signed in to Cloudflare.
        case notSignedIn
        /// The sign-in is from before Anglesite asked for Workers AI, or it was withdrawn.
        case notAllowed(detail: String?)
        /// The free daily amount is used up (error 3036). It starts again at midnight UTC.
        case dailyLimit(detail: String?)
        /// Cloudflare is too busy, or had an error of its own.
        case busy(detail: String?)
        case refused(detail: String?)
    }

    /// The assistant. Each turn looks up the sign-in again, because it is refreshed about once an
    /// hour, and the account that goes with it.
    public static func makeAssistant(
        client: HTTPCloudflareClient = HTTPCloudflareClient(),
        tokenProvider: (@Sendable () async -> String?)? = nil,
        urlSession: URLSession = .shared
    ) -> ExternalLLMBackend {
        let tokenProvider = tokenProvider ?? DomainOperations.defaultTokenProvider
        let accounts = AccountCache(client: client)
        return ExternalLLMBackend(
            providerName: "Cloudflare Workers AI",
            model: model,
            maxCompletionTokens: maxCompletionTokens,
            urlSession: urlSession,
            refusal: { failure(status: $0, body: $1) },
            endpoint: {
                guard let token = await tokenProvider() else { throw Failure.notSignedIn }
                let accountID: String
                do {
                    accountID = try await accounts.accountID(token: token)
                } catch CloudflareError.unauthorized {
                    throw Failure.notAllowed(detail: nil)
                }
                guard let url = URL(string: "\(HTTPCloudflareClient.base)/accounts/\(accountID)/ai/v1") else {
                    throw CloudflareError.malformedResponse
                }
                return .init(baseURL: url, apiKey: token)
            })
    }

    /// Reads Cloudflare's refusal. Codes:
    /// https://developers.cloudflare.com/workers-ai/platform/errors/
    static func failure(status: Int, body: String?) -> Failure {
        struct Reply: Decodable {
            struct Problem: Decodable { let code: Int? }
            let errors: [Problem]?
        }
        let codes = body.flatMap { try? JSONDecoder().decode(Reply.self, from: Data($0.utf8)) }?
            .errors?.compactMap(\.code) ?? []
        let detail = "HTTP \(status)" + (body.map { ": \($0)" } ?? "")
        switch status {
        // 5035: the model needs Workers Paid. Signing in again doesn't help there.
        case 401, 403: return codes.contains(5035) ? .refused(detail: detail) : .notAllowed(detail: detail)
        case 429:
            let isDailyLimit = codes.contains(3036) || body?.contains("daily free allocation") == true
            return isDailyLimit ? .dailyLimit(detail: detail) : .busy(detail: detail)
        case 500...: return .busy(detail: detail)
        default: return .refused(detail: detail)
        }
    }

    /// The account of the last sign-in, so a chat doesn't ask for it before every message.
    private actor AccountCache {
        private let client: HTTPCloudflareClient
        private var known: (token: String, accountID: String)?

        init(client: HTTPCloudflareClient) { self.client = client }

        func accountID(token: String) async throws -> String {
            if let known, known.token == token { return known.accountID }
            let accountID = try await client.core.resolveAccountID(apiToken: token)
            known = (token, accountID)
            return accountID
        }
    }
}
