import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Zoho data centres (regions) that have both an accounts server and a Mail API server (#2380).
///
/// Sources: [Zoho multi-DC](https://www.zoho.com/accounts/protocol/oauth/multi-dc.html) for the
/// accounts servers and [Zoho Mail API getting started](https://www.zoho.com/mail/help/api/getting-started-with-api.html)
/// for the Mail API servers, both checked 2026-12-08. Raw values are the `location` /
/// `user_location` keys Zoho returns, and the region keys `Workers/zoho-oauth-proxy` accepts.
/// A region Zoho adds later is unknown here, and the owner pastes the key instead.
public enum ZohoRegion: String, CaseIterable, Sendable, Codable {
    case us, eu
    case india = "in"
    case au, jp, ca, sa, cn

    /// The Mail API server for accounts in this region.
    public var mailHost: String {
        switch self {
        case .us: "mail.zoho.com"
        case .eu: "mail.zoho.eu"
        case .india: "mail.zoho.in"
        case .au: "mail.zoho.com.au"
        case .jp: "mail.zoho.jp"
        case .ca: "mail.zohocloud.ca"
        case .sa: "mail.zoho.sa"
        case .cn: "mail.zoho.com.cn"
        }
    }
}

/// Where Anglesite's Zoho token proxy lives (#2380).
///
/// Zoho requires the client secret for the device-flow token call and for every refresh
/// ([polling](https://www.zoho.com/accounts/protocol/oauth/devices/polling-request.html),
/// [refresh](https://www.zoho.com/accounts/protocol/oauth/web-apps/access-token-expiry.html)).
/// A secret in the app could be extracted, so `Workers/zoho-oauth-proxy`, at
/// `zoho.anglesite.dwk.io`, holds the client ID and secret and makes those calls (owner
/// decision on #2380, 2026-12-08). The app never sees either.
public enum ZohoConnection {
    /// The deployed proxy, or `nil` until the Zoho client is registered and the Worker deployed.
    /// While `nil`, Email Setup shows no "Get it from Zoho" button and the owner pastes the key.
    public static let proxyURL: URL? = nil

    /// The scopes Anglesite asks for: read the account (for the organization id) and manage
    /// the organization's domains (DKIM keys). The proxy refuses any other scope.
    public static let scopes = ["ZohoMail.accounts.READ", "ZohoMail.organization.domains.ALL"]
}

/// What the owner types at Zoho to approve the sign-in.
public struct ZohoDeviceAuthorization: Sendable, Equatable {
    public let userCode: String
    public let deviceCode: String
    public let verificationURL: URL
    /// Seconds between polls (Zoho allows at most one poll every 5 seconds).
    public let interval: TimeInterval
    /// Seconds until the code expires.
    public let expiresIn: TimeInterval
}

/// A stored Zoho sign-in: the tokens and the region they belong to.
public struct ZohoCredential: Sendable, Equatable {
    public let accessToken: String
    public let refreshToken: String?
    public let expiresAt: Date
    public let region: ZohoRegion

    public init(accessToken: String, refreshToken: String?, expiresAt: Date, region: ZohoRegion) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.region = region
    }
}

public enum ZohoSignInError: Error, Equatable, Sendable {
    /// The proxy or Zoho couldn't be reached.
    case network
    /// The owner said no at Zoho.
    case denied
    /// The code expired before the owner approved it.
    case expired
    /// The owner's Zoho account is in a region Anglesite doesn't know yet.
    case unsupportedRegion(String)
    /// Zoho refused the request; `code` is Zoho's `error` value.
    case rejected(code: String)
    /// An answer Anglesite can't read.
    case unexpectedResponse(status: Int)
}

/// Zoho's device sign-in, through Anglesite's token proxy (#2380).
///
/// [Device flow](https://www.zoho.com/accounts/protocol/oauth/devices/initiation-request.html):
/// the proxy asks Zoho for a code, the owner approves it on Zoho's page, and the app polls
/// until Zoho answers with tokens. If the owner's account lives in another region, Zoho answers
/// `other_dc` with that region, and polling moves there.
public struct ZohoDeviceSignIn: Sendable {
    public typealias Sleep = @Sendable (TimeInterval) async throws -> Void

    private let proxy: URL
    private let transport: CloudflareTransport
    private let sleep: Sleep
    private let now: @Sendable () -> Date

    public init(
        proxy: URL,
        transport: CloudflareTransport? = nil,
        sleep: Sleep? = nil,
        now: (@Sendable () -> Date)? = nil
    ) {
        // Optional and resolved here (#1990, `scripts/check-async-closure-default-args.sh`).
        self.proxy = proxy
        self.transport = transport ?? HTTPCloudflareClient.defaultTransport
        self.sleep = sleep ?? { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }
        self.now = now ?? { Date() }
    }

    /// Asks Zoho for a code for the owner to approve.
    public func requestCode() async throws -> ZohoDeviceAuthorization {
        let body = try await post("device/code", ["scope": ZohoConnection.scopes.joined(separator: ",")])
        guard let userCode = body["user_code"] as? String, let deviceCode = body["device_code"] as? String,
              let urlString = body["verification_url"] as? String ?? body["verification_uri"] as? String,
              let url = URL(string: urlString)
        else { throw Self.error(from: body) ?? ZohoSignInError.unexpectedResponse(status: 200) }
        return ZohoDeviceAuthorization(
            userCode: userCode, deviceCode: deviceCode, verificationURL: url,
            interval: max(5, Self.number(body["interval"]).map { $0 / 1000 } ?? 5),
            expiresIn: Self.number(body["expires_in"]).map { $0 / 1000 } ?? 300)
    }

    /// Polls until the owner approves (tokens), says no, or the code expires.
    public func waitForToken(_ authorization: ZohoDeviceAuthorization) async throws -> ZohoCredential {
        let deadline = now().addingTimeInterval(authorization.expiresIn)
        var interval = authorization.interval
        var region = ZohoRegion.us
        while now() < deadline {
            try await sleep(interval)
            try Task.checkCancellation()
            let body = try await post("device/token", ["device_code": authorization.deviceCode, "region": region.rawValue])
            if let credential = Self.credential(from: body, region: region, issuedAt: now()) { return credential }
            switch body["error"] as? String {
            case "authorization_pending":
                continue
            case "slow_down":
                interval += 5
            case "other_dc":
                let location = (body["user_location"] as? String ?? "").lowercased()
                guard let next = ZohoRegion(rawValue: location) else {
                    throw ZohoSignInError.unsupportedRegion(location)
                }
                region = next
            case "access_denied":
                throw ZohoSignInError.denied
            case "expired", "expired_token":
                throw ZohoSignInError.expired
            case let code?:
                throw ZohoSignInError.rejected(code: code)
            case nil:
                throw ZohoSignInError.unexpectedResponse(status: 200)
            }
        }
        throw ZohoSignInError.expired
    }

    /// A fresh access token for `credential`. Zoho keeps the refresh token, so the stored one
    /// stays valid.
    public func refresh(_ credential: ZohoCredential) async throws -> ZohoCredential {
        guard let refreshToken = credential.refreshToken else { throw ZohoSignInError.expired }
        let body = try await post("refresh", ["refresh_token": refreshToken, "region": credential.region.rawValue])
        guard let fresh = Self.credential(from: body, region: credential.region, issuedAt: now()) else {
            if let code = body["error"] as? String, code == "invalid_code" || code == "invalid_token" {
                throw ZohoSignInError.expired
            }
            throw Self.error(from: body) ?? ZohoSignInError.unexpectedResponse(status: 200)
        }
        return ZohoCredential(
            accessToken: fresh.accessToken, refreshToken: fresh.refreshToken ?? refreshToken,
            expiresAt: fresh.expiresAt, region: fresh.region)
    }

    // MARK: - Private

    private func post(_ path: String, _ fields: [String: String]) async throws -> [String: Any] {
        var request = URLRequest(url: proxy.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Data(Self.formBody(fields).utf8)
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ZohoSignInError.network
        }
        // Zoho answers pending/denied polls with an `error` body; the status alone says little.
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw response.statusCode >= 500
                ? ZohoSignInError.network : ZohoSignInError.unexpectedResponse(status: response.statusCode)
        }
        return object
    }

    static func formBody(_ fields: [String: String]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return fields.sorted { $0.key < $1.key }.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
        }.joined(separator: "&")
    }

    /// A positive number from Zoho's JSON. Zoho's device-code `interval` and `expires_in` are in
    /// milliseconds; a token's `expires_in` is in seconds.
    static func number(_ value: Any?) -> Double? {
        let number: Double?
        if let int = value as? Int { number = Double(int) } else if let double = value as? Double { number = double }
        else if let string = value as? String { number = Double(string) } else { number = nil }
        guard let number, number > 0 else { return nil }
        return number
    }

    static func credential(from body: [String: Any], region: ZohoRegion, issuedAt: Date) -> ZohoCredential? {
        guard let access = body["access_token"] as? String, !access.isEmpty else { return nil }
        let lifetime = number(body["expires_in"]) ?? 3600
        return ZohoCredential(
            accessToken: access, refreshToken: body["refresh_token"] as? String,
            expiresAt: issuedAt.addingTimeInterval(lifetime), region: region)
    }

    static func error(from body: [String: Any]) -> ZohoSignInError? {
        (body["error"] as? String).map { ZohoSignInError.rejected(code: $0) }
    }
}

// MARK: - Storage

public extension SecretAccounts {
    /// Zoho sign-in slots (#2380), stored and cleared as one unit.
    static let zohoAccessToken = "zoho-oauth-access-token"
    static let zohoRefreshToken = "zoho-oauth-refresh-token"
    static let zohoExpiresAt = "zoho-oauth-expires-at"
    static let zohoRegion = "zoho-oauth-region"
}

public extension SecretStore {
    func readZohoCredential() throws -> ZohoCredential? {
        guard let access = try read(account: SecretAccounts.zohoAccessToken), !access.isEmpty,
              let regionKey = try read(account: SecretAccounts.zohoRegion), let region = ZohoRegion(rawValue: regionKey),
              let expiresAt = try read(account: SecretAccounts.zohoExpiresAt).flatMap(Double.init)
        else { return nil }
        let refresh = try read(account: SecretAccounts.zohoRefreshToken)
        return ZohoCredential(
            accessToken: access, refreshToken: refresh?.isEmpty == false ? refresh : nil,
            expiresAt: Date(timeIntervalSince1970: expiresAt), region: region)
    }

    func writeZohoCredential(_ credential: ZohoCredential) throws {
        try write(credential.accessToken, account: SecretAccounts.zohoAccessToken)
        try write(credential.refreshToken ?? "", account: SecretAccounts.zohoRefreshToken)
        try write(String(credential.expiresAt.timeIntervalSince1970), account: SecretAccounts.zohoExpiresAt)
        try write(credential.region.rawValue, account: SecretAccounts.zohoRegion)
    }

    func clearZohoCredential() throws {
        for account in [SecretAccounts.zohoAccessToken, SecretAccounts.zohoRefreshToken,
                        SecretAccounts.zohoExpiresAt, SecretAccounts.zohoRegion] {
            try delete(account: account)
        }
    }
}
