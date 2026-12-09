import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A DKIM key from Zoho Mail's domain API.
public struct ZohoDKIMKey: Sendable, Equatable {
    public let id: String
    public let selector: String
    /// The whole TXT value, `v=DKIM1; k=rsa; p=…`.
    public let publicKey: String
    public let isVerified: Bool
    public let isDefault: Bool
}

public enum ZohoMailError: Error, Equatable, Sendable {
    case network
    /// The token was refused: sign in again.
    case unauthorized
    /// Zoho doesn't have this domain in the owner's organization.
    case domainNotFound
    case unexpectedResponse(status: Int)
}

/// The parts of the [Zoho Mail domain API](https://www.zoho.com/mail/help/api/domain-api.html)
/// that Email Setup needs (#2380): the organization id, the domain's DKIM keys, and adding,
/// verifying and making default a key. Each call uses the regional Mail server and the
/// `Zoho-oauthtoken` header.
public struct ZohoMailDomainClient: Sendable {
    private let region: ZohoRegion
    private let accessToken: String
    private let transport: CloudflareTransport

    public init(region: ZohoRegion, accessToken: String, transport: CloudflareTransport? = nil) {
        self.region = region
        self.accessToken = accessToken
        self.transport = transport ?? HTTPCloudflareClient.defaultTransport
    }

    /// The owner's organization id (`zoid`), from
    /// [Get all user accounts](https://www.zoho.com/mail/help/api/get-all-users-accounts.html).
    public func organizationID() async throws -> String {
        let data = try await send("GET", "/api/accounts")
        guard let accounts = data as? [[String: Any]],
              let zoid = accounts.lazy.compactMap({ Self.string($0["zoid"]) }).first
        else { throw ZohoMailError.unexpectedResponse(status: 200) }
        return zoid
    }

    /// The domain's DKIM keys, from [Get domain details](https://www.zoho.com/mail/help/api/get-single-domain.html).
    public func dkimKeys(organizationID: String, domain: String) async throws -> [ZohoDKIMKey] {
        let data = try await send("GET", Self.domainPath(organizationID, domain))
        let list = (data as? [String: Any])?["dkimDetailList"] as? [[String: Any]] ?? []
        return list.compactMap(Self.key)
    }

    /// Adds a key with `selector`, from [Add DKIM details](https://www.zoho.com/mail/help/api/put-add-dkim-details.html).
    public func addDKIM(organizationID: String, domain: String, selector: String, keySize: Int = 2048) async throws -> ZohoDKIMKey {
        let data = try await send("PUT", Self.domainPath(organizationID, domain), body: [
            "mode": "addDkimDetail", "selector": selector, "keySize": keySize, "isDefault": true,
        ])
        guard let object = data as? [String: Any], let key = Self.key(object) else {
            throw ZohoMailError.unexpectedResponse(status: 200)
        }
        return key
    }

    /// Asks Zoho to check the DNS record, from [Verify DKIM](https://www.zoho.com/mail/help/api/put-verify-dkim-publickey.html).
    /// `true` when Zoho sees it.
    public func verifyDKIM(organizationID: String, domain: String, keyID: String) async throws -> Bool {
        let data = try await send("PUT", Self.domainPath(organizationID, domain), body: ["mode": "verifyDkimKey", "dkimId": keyID])
        return Self.bool((data as? [String: Any])?["dkimstatus"]) ?? Self.bool((data as? [String: Any])?["status"]) ?? false
    }

    /// From [Make DKIM default](https://www.zoho.com/mail/help/api/put-make-dkim-default.html).
    public func makeDefault(organizationID: String, domain: String, keyID: String) async throws {
        _ = try await send("PUT", Self.domainPath(organizationID, domain), body: ["mode": "makeDkimDefault", "dkimId": keyID])
    }

    // MARK: - Private

    /// Sends the request and returns Zoho's `data` member.
    private func send(_ method: String, _ path: String, body: [String: Any]? = nil) async throws -> Any? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = region.mailHost
        components.percentEncodedPath = path
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.setValue("Zoho-oauthtoken \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        }
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ZohoMailError.network
        }
        switch response.statusCode {
        case 200..<300: break
        case 401: throw ZohoMailError.unauthorized
        case 404: throw ZohoMailError.domainNotFound
        default: throw ZohoMailError.unexpectedResponse(status: response.statusCode)
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ZohoMailError.unexpectedResponse(status: response.statusCode)
        }
        // Zoho also reports errors inside a 200 answer, in `status.code`.
        if let code = (object["status"] as? [String: Any]).flatMap({ Self.int($0["code"]) }), code >= 400 {
            throw code == 401 ? ZohoMailError.unauthorized
                : code == 404 ? ZohoMailError.domainNotFound : ZohoMailError.unexpectedResponse(status: code)
        }
        return object["data"]
    }

    static func domainPath(_ organizationID: String, _ domain: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._")
        let zoid = organizationID.addingPercentEncoding(withAllowedCharacters: allowed) ?? organizationID
        let name = domain.addingPercentEncoding(withAllowedCharacters: allowed) ?? domain
        return "/api/organization/\(zoid)/domains/\(name)"
    }

    static func key(_ object: [String: Any]) -> ZohoDKIMKey? {
        guard let id = string(object["dkimId"]), let selector = object["selector"] as? String,
              let publicKey = object["publicKey"] as? String, !publicKey.isEmpty
        else { return nil }
        return ZohoDKIMKey(
            id: id, selector: selector, publicKey: publicKey,
            isVerified: bool(object["isVerified"]) ?? false, isDefault: bool(object["isDefault"]) ?? false)
    }

    /// Zoho ids come back as numbers or strings.
    static func string(_ value: Any?) -> String? {
        switch value {
        case let string as String: return string.isEmpty ? nil : string
        case let int as Int: return String(int)
        case let int64 as Int64: return String(int64)
        case let double as Double: return String(Int64(double))
        default: return nil
        }
    }

    static func int(_ value: Any?) -> Int? {
        if let int = value as? Int { return int }
        return (value as? String).flatMap(Int.init)
    }

    static func bool(_ value: Any?) -> Bool? {
        if let bool = value as? Bool { return bool }
        if let string = value as? String { return string == "true" }
        return nil
    }
}

/// Gets the domain's DKIM key from Zoho, and after the DNS record is added, asks Zoho to check
/// it and make it the signing key (#2380). Refreshes the access token through the proxy when it
/// is near expiry and stores the result.
public struct ZohoDKIMProvisioner: Sendable {
    /// The selector Anglesite uses when it creates a key.
    public static let selector = "anglesite"

    public enum Failure: Error, Equatable, Sendable {
        /// No stored sign-in, or Zoho refused it: sign in again.
        case signInNeeded
        /// Zoho refused a sign-in the owner had just made: the account can't manage this
        /// organization's domains (not a Zoho Mail admin, or the wrong account).
        case notAllowed
        /// The owner said no at Zoho.
        case denied
        /// The sign-in code expired before the owner approved it.
        case codeExpired
        /// The owner's Zoho account is in a region Anglesite doesn't know yet.
        case unsupportedRegion
        case domainNotFound
        case network
        case unexpected

        init(_ error: any Error) {
            switch error {
            case ZohoMailError.unauthorized: self = .signInNeeded
            case ZohoSignInError.denied: self = .denied
            case ZohoSignInError.expired: self = .codeExpired
            case ZohoSignInError.unsupportedRegion: self = .unsupportedRegion
            case ZohoMailError.domainNotFound: self = .domainNotFound
            case ZohoMailError.network, ZohoSignInError.network: self = .network
            default: self = .unexpected
            }
        }
    }

    private let store: any SecretStore
    private let signIn: ZohoDeviceSignIn
    private let transport: CloudflareTransport?
    private let now: @Sendable () -> Date

    public init(
        store: any SecretStore, signIn: ZohoDeviceSignIn,
        transport: CloudflareTransport? = nil, now: (@Sendable () -> Date)? = nil
    ) {
        self.store = store
        self.signIn = signIn
        self.transport = transport
        self.now = now ?? { Date() }
    }

    /// The key Email Setup adds as `<selector>._domainkey`: the default key Zoho already has,
    /// else any key, else a new 2048-bit key with selector ``selector``.
    public func signatureKey(domain: String) async -> Result<ZohoDKIMKey, Failure> {
        await run { client, zoid in
            let keys = try await client.dkimKeys(organizationID: zoid, domain: domain)
            if let key = keys.first(where: \.isDefault) ?? keys.first { return key }
            return try await client.addDKIM(organizationID: zoid, domain: domain, selector: Self.selector)
        }
    }

    /// After the record is in DNS: asks Zoho to check it, and makes it the signing key when Zoho
    /// sees it. `true` when Zoho sees the record.
    public func finish(domain: String, selector: String) async -> Result<Bool, Failure> {
        await run { client, zoid in
            let keys = try await client.dkimKeys(organizationID: zoid, domain: domain)
            guard let key = keys.first(where: { $0.selector.caseInsensitiveCompare(selector) == .orderedSame }) else {
                return false
            }
            if !key.isVerified {
                guard try await client.verifyDKIM(organizationID: zoid, domain: domain, keyID: key.id) else { return false }
            }
            if !key.isDefault { try await client.makeDefault(organizationID: zoid, domain: domain, keyID: key.id) }
            return true
        }
    }

    // MARK: - Private

    private func run<T: Sendable>(
        _ body: @Sendable (ZohoMailDomainClient, String) async throws -> T
    ) async -> Result<T, Failure> {
        do {
            guard var credential = try store.readZohoCredential() else { return .failure(.signInNeeded) }
            if credential.expiresAt.timeIntervalSince(now()) < 300 {
                credential = try await signIn.refresh(credential)
                try store.writeZohoCredential(credential)
            }
            let client = ZohoMailDomainClient(
                region: credential.region, accessToken: credential.accessToken, transport: transport)
            let zoid = try await client.organizationID()
            return .success(try await body(client, zoid))
        } catch ZohoMailError.unauthorized, ZohoSignInError.expired, ZohoSignInError.denied {
            // A refused token or a revoked refresh token: the stored sign-in is no good.
            try? store.clearZohoCredential()
            return .failure(.signInNeeded)
        } catch {
            return .failure(.init(error))
        }
    }
}

/// Everything Email Setup needs from Zoho (#2380): sign in once with the device flow, then get
/// the DKIM key and, after apply, finish it. `nil` from ``live(store:)`` while the proxy isn't deployed.
public struct ZohoEmailSetup: Sendable {
    public let signIn: ZohoDeviceSignIn
    public let provisioner: ZohoDKIMProvisioner
    private let store: any SecretStore

    public init(signIn: ZohoDeviceSignIn, store: any SecretStore, transport: CloudflareTransport? = nil) {
        self.signIn = signIn
        self.store = store
        self.provisioner = ZohoDKIMProvisioner(store: store, signIn: signIn, transport: transport)
    }

    /// The deployed setup, or `nil` until ``ZohoConnection/proxyURL`` is set.
    public static func live(store: any SecretStore = PlatformSecretStore.make()) -> ZohoEmailSetup? {
        ZohoConnection.proxyURL.map { ZohoEmailSetup(signIn: ZohoDeviceSignIn(proxy: $0), store: store) }
    }

    /// Whether a Zoho sign-in is stored. A stored one can still be refused; the key call then
    /// answers ``ZohoDKIMProvisioner/Failure/signInNeeded``.
    public var isSignedIn: Bool { (try? store.readZohoCredential()) != nil }

    /// Waits for the owner to approve `authorization` at Zoho, and stores the sign-in.
    public func completeSignIn(_ authorization: ZohoDeviceAuthorization) async -> Result<Void, ZohoDKIMProvisioner.Failure> {
        do {
            try store.writeZohoCredential(try await signIn.waitForToken(authorization))
            return .success(())
        } catch is CancellationError {
            return .failure(.unexpected)
        } catch {
            return .failure(.init(error))
        }
    }

    /// Asks Zoho for a code for the owner to approve.
    public func requestCode() async -> Result<ZohoDeviceAuthorization, ZohoDKIMProvisioner.Failure> {
        do { return .success(try await signIn.requestCode()) } catch { return .failure(.init(error)) }
    }
}
