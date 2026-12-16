import Foundation
// URLSession/URLRequest/HTTPURLResponse live in FoundationNetworking on non-Darwin
// platforms (swift-corelibs-foundation); this import is a no-op on macOS.
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The first answer of GitHub's device flow: the code the owner approves on github.com, and how
/// to poll for the result (#2310).
public struct GitHubDeviceAuthorization: Sendable, Equatable {
    /// Sent back on every poll. Never shown to the owner.
    public let deviceCode: String
    /// The short code (`WDJB-MJHT`) the owner enters on ``verificationURI``.
    public let userCode: String
    /// The page where the owner enters ``userCode``: `https://github.com/login/device`.
    public let verificationURI: URL
    /// How long the codes stay valid, from when GitHub answered.
    public let expiresIn: TimeInterval
    /// The shortest wait GitHub allows between polls.
    public let interval: TimeInterval

    public init(deviceCode: String, userCode: String, verificationURI: URL, expiresIn: TimeInterval, interval: TimeInterval) {
        self.deviceCode = deviceCode
        self.userCode = userCode
        self.verificationURI = verificationURI
        self.expiresIn = expiresIn
        self.interval = interval
    }
}

/// A GitHub App user access token as the token endpoint returns it, before it is dated and stored
/// as a ``GitHubOAuthCredential``.
public struct GitHubOAuthToken: Sendable, Equatable {
    public let accessToken: String
    /// Present only when the App's tokens expire.
    public let refreshToken: String?
    /// Seconds the access token lives; `nil` when it doesn't expire.
    public let expiresIn: TimeInterval?

    public init(accessToken: String, refreshToken: String?, expiresIn: TimeInterval?) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresIn = expiresIn
    }

    /// The credential to store, with the expiry counted from `issuedAt`.
    public func credential(issuedAt: Date) -> GitHubOAuthCredential {
        GitHubOAuthCredential(
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresAt: expiresIn.map { issuedAt.addingTimeInterval($0) })
    }
}

/// One installation of the Anglesite GitHub App that the signed-in owner can reach.
public struct GitHubAppInstallation: Sendable, Equatable {
    /// The user or organization the App is installed on.
    public let accountLogin: String
    /// `true` when the installation covers every repository of ``accountLogin``, so a repository
    /// Anglesite creates later is covered too.
    public let coversAllRepositories: Bool

    public init(accountLogin: String, coversAllRepositories: Bool) {
        self.accountLogin = accountLogin
        self.coversAllRepositories = coversAllRepositories
    }
}

/// Why the device flow (or a refresh) didn't produce a token. Every case maps to one owner-facing
/// sentence in the app; none of them names OAuth or the device flow.
public enum GitHubDeviceFlowError: Error, Equatable, Sendable {
    /// The request never reached GitHub (offline, DNS, TLS, timeout).
    case network
    /// The owner chose Cancel on GitHub's page.
    case denied
    /// The codes ran out before the owner approved them.
    case expired
    /// The App's registration has the device flow turned off.
    case disabled
    /// GitHub refused the request itself: an unknown client ID, a bad device code, or a refresh
    /// token that is expired or already used. Carries GitHub's error code for the debug log.
    case rejected(code: String)
    /// A status or body the client doesn't recognize.
    case unexpectedResponse(status: Int)
}

/// GitHub's OAuth device flow for a GitHub App, plus the two calls around it: the token refresh
/// and the installation check (#2310). The device flow needs no client secret and no redirect,
/// so the app ships neither. Docs: [device flow](https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/generating-a-user-access-token-for-a-github-app#using-the-device-flow-to-generate-a-user-access-token),
/// [refresh](https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/refreshing-user-access-tokens),
/// [installations](https://docs.github.com/en/rest/apps/installations#list-app-installations-accessible-to-the-user-access-token).
///
/// HTTP and waiting are injected, so the polling rules (``waitForToken(clientID:authorization:)``)
/// are testable with no network and no real time.
public struct GitHubDeviceFlowClient: Sendable {
    /// Waits between polls. Throws `CancellationError` when the task is cancelled.
    public typealias Sleep = @Sendable (TimeInterval) async throws -> Void

    private let transport: GitHubAPITokenVerifier.Transport
    private let sleep: Sleep
    private let now: @Sendable () -> Date
    private let webBase: URL
    private let apiBase: URL

    public init(
        transport: GitHubAPITokenVerifier.Transport? = nil,
        sleep: Sleep? = nil,
        now: (@Sendable () -> Date)? = nil,
        webBase: URL = URL(string: "https://github.com")!,
        apiBase: URL = URL(string: "https://api.github.com")!
    ) {
        // Optional and resolved here, not defaulted in the signature: an async function-reference
        // default is re-emitted per client module (#1990, `scripts/check-async-closure-default-args.sh`).
        self.transport = transport ?? GitHubAPITokenVerifier.defaultTransport
        self.sleep = sleep ?? { try await Task.sleep(for: .seconds($0)) }
        self.now = now ?? { Date() }
        self.webBase = webBase
        self.apiBase = apiBase
    }

    // MARK: - Device flow

    /// `POST /login/device/code`: asks GitHub for a device code and the code the owner enters.
    public func requestCode(clientID: String) async throws -> GitHubDeviceAuthorization {
        let (data, status) = try await postForm("login/device/code", ["client_id": clientID])
        let body = try? Self.decoder.decode(DeviceCodeResponse.self, from: data)
        if let error = body?.error { throw Self.classify(error) }
        guard (200..<300).contains(status),
              let body,
              let deviceCode = body.deviceCode, !deviceCode.isEmpty,
              let userCode = body.userCode, !userCode.isEmpty,
              let uriString = body.verificationUri, let uri = URL(string: uriString)
        else { throw GitHubDeviceFlowError.unexpectedResponse(status: status) }
        return GitHubDeviceAuthorization(
            deviceCode: deviceCode,
            userCode: userCode,
            verificationURI: uri,
            expiresIn: body.expiresIn ?? 900,
            interval: max(body.interval ?? 5, 1))
    }

    /// Polls `POST /login/oauth/access_token` until the owner approves or refuses the code, or it
    /// expires. Waits at least the authorization's interval before each poll and adds GitHub's
    /// `slow_down` back-off. Throws `CancellationError` as soon as the task is cancelled.
    public func waitForToken(clientID: String, authorization: GitHubDeviceAuthorization) async throws -> GitHubOAuthToken {
        let deadline = now().addingTimeInterval(authorization.expiresIn)
        var interval = authorization.interval
        while true {
            try await sleep(interval)
            try Task.checkCancellation()
            if now() >= deadline { throw GitHubDeviceFlowError.expired }

            let (data, status) = try await postForm("login/oauth/access_token", [
                "client_id": clientID,
                "device_code": authorization.deviceCode,
                "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
            ])
            let body = try? Self.decoder.decode(TokenResponse.self, from: data)
            switch body?.error {
            case "authorization_pending":
                continue
            case "slow_down":
                // GitHub sends the new minimum; without it the documented step is +5 seconds.
                interval = max(body?.interval ?? interval + 5, interval + 5)
                continue
            case .some(let code):
                throw Self.classify(code)
            case .none:
                return try Self.token(from: body, status: status)
            }
        }
    }

    // MARK: - Refresh

    /// `POST /login/oauth/access_token` with `grant_type=refresh_token`. A device-flow token
    /// refreshes without the client secret. Using a refresh token retires it and the old access
    /// token, so the caller must store the answer before anything else reads the old one.
    public func refresh(clientID: String, refreshToken: String) async throws -> GitHubOAuthToken {
        let (data, status) = try await postForm("login/oauth/access_token", [
            "client_id": clientID,
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
        ])
        let body = try? Self.decoder.decode(TokenResponse.self, from: data)
        if let error = body?.error { throw Self.classify(error) }
        return try Self.token(from: body, status: status)
    }

    // MARK: - Installations

    /// `GET /user/installations`: the Anglesite App's installations the token's owner can reach.
    /// A user access token only sees its own App's installations, so an empty answer means the
    /// owner hasn't installed it yet.
    public func installations(token: String) async throws -> [GitHubAppInstallation] {
        var components = URLComponents(url: apiBase.appendingPathComponent("user/installations"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "per_page", value: "100")]
        var request = URLRequest(url: components.url!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        let (data, status) = try await send(request)
        if status == 401 { throw GitHubDeviceFlowError.rejected(code: "bad_credentials") }
        guard (200..<300).contains(status),
              let body = try? Self.decoder.decode(InstallationsResponse.self, from: data)
        else { throw GitHubDeviceFlowError.unexpectedResponse(status: status) }
        return body.installations.compactMap { installation in
            guard let login = installation.account?.login else { return nil }
            return GitHubAppInstallation(
                accountLogin: login,
                coversAllRepositories: installation.repositorySelection == "all")
        }
    }

    // MARK: - Plumbing

    private func postForm(_ path: String, _ fields: [String: String]) async throws -> (Data, Int) {
        var request = URLRequest(url: webBase.appendingPathComponent(path))
        request.httpMethod = "POST"
        // Without this GitHub answers form-encoded; JSON keeps one decoder for every answer.
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formBody(fields).data(using: .utf8)
        return try await send(request)
    }

    private func send(_ request: URLRequest) async throws -> (Data, Int) {
        do {
            let (data, http) = try await transport(request)
            return (data, http.statusCode)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw GitHubDeviceFlowError.network
        }
    }

    /// `application/x-www-form-urlencoded`, keys sorted so the body is deterministic in tests.
    static func formBody(_ fields: [String: String]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return fields.sorted { $0.key < $1.key }
            .map { key, value in
                "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
            }
            .joined(separator: "&")
    }

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    static func classify(_ code: String) -> GitHubDeviceFlowError {
        switch code {
        case "access_denied": return .denied
        // The docs' error table says `expired_token`; their prose says `token_expired`.
        case "expired_token", "token_expired": return .expired
        case "device_flow_disabled": return .disabled
        default: return .rejected(code: code)
        }
    }

    private static func token(from body: TokenResponse?, status: Int) throws -> GitHubOAuthToken {
        guard (200..<300).contains(status), let body, let access = body.accessToken, !access.isEmpty else {
            throw GitHubDeviceFlowError.unexpectedResponse(status: status)
        }
        let refresh = body.refreshToken.flatMap { $0.isEmpty ? nil : $0 }
        return GitHubOAuthToken(accessToken: access, refreshToken: refresh, expiresIn: body.expiresIn)
    }

    // Decoded with `.convertFromSnakeCase`; every field is optional so a malformed answer becomes
    // `.unexpectedResponse`, not a decoding error.
    private struct DeviceCodeResponse: Decodable {
        let deviceCode: String?
        let userCode: String?
        let verificationUri: String?
        let expiresIn: TimeInterval?
        let interval: TimeInterval?
        let error: String?
    }

    private struct TokenResponse: Decodable {
        let accessToken: String?
        let refreshToken: String?
        let expiresIn: TimeInterval?
        let interval: TimeInterval?
        let error: String?
    }

    private struct InstallationsResponse: Decodable {
        struct Installation: Decodable {
            struct Account: Decodable { let login: String? }
            let account: Account?
            let repositorySelection: String?
        }
        let installations: [Installation]
    }
}
