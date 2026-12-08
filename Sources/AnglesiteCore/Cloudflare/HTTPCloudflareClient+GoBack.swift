import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A Cloudflare API call that didn't succeed, with what Cloudflare said about it (#2213). Going
/// back maps these to owner-facing failures by status and error code, so it keeps both.
public struct CloudflareCallFailure: Error, Equatable, Sendable, CustomStringConvertible {
    public let status: Int
    public let codes: [Int]
    public let message: String

    public var description: String {
        "HTTP \(status)" + (codes.isEmpty ? "" : " \(codes.map(String.init).joined(separator: ","))") + ": \(message)"
    }
}

/// A Worker version's modules, as `GET …/content/v2?version=` returns them.
public struct WorkerVersionContent: Sendable, Equatable {
    /// The main module, from the `cf-entrypoint` header. The parts come back in no fixed order
    /// (measured 2026-12-08), so the first part isn't necessarily it.
    public let entrypoint: String
    public let parts: [MultipartPart]
}

/// The Cloudflare calls going back makes (design doc §3), each measured in the 2026-12-08 spike.
extension HTTPCloudflareClient {
    private func scriptPath(_ accountID: String, _ scriptName: String) -> String {
        "/accounts/\(accountID)/workers/scripts/\(Self.pathComponent(scriptName))"
    }

    /// `GET …/versions/{id}`: the version's `resources` (script etag, runtime settings, bindings)
    /// and metadata, as raw JSON, or `nil` on a 404. A 404 also comes back when the Worker itself
    /// is gone; ``workerScriptExists(accountID:scriptName:apiToken:)`` tells the two apart.
    public func workerVersion(
        accountID: String, scriptName: String, versionID: String, apiToken: String
    ) async throws -> [String: JSONValue]? {
        let path = scriptPath(accountID, scriptName) + "/versions/\(Self.pathComponent(versionID))"
        let (data, http) = try await call("GET", path, apiToken: apiToken)
        if http.statusCode == 404 { return nil }
        guard case .object(let result)? = try Self.envelopeResult(data, http) else {
            throw CloudflareCallFailure(status: http.statusCode, codes: [], message: "the version had no details")
        }
        return result
    }

    /// `GET …/content/v2?version={id}`: the version's modules.
    public func workerVersionContent(
        accountID: String, scriptName: String, versionID: String, apiToken: String
    ) async throws -> WorkerVersionContent? {
        let id = versionID.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? versionID
        let path = scriptPath(accountID, scriptName) + "/content/v2?version=\(id)"
        let (data, http) = try await call("GET", path, apiToken: apiToken)
        if http.statusCode == 404 { return nil }
        guard (200..<300).contains(http.statusCode) else {
            _ = try Self.envelopeResult(data, http)
            throw CloudflareCallFailure(status: http.statusCode, codes: [], message: "the version's code couldn't be read")
        }
        guard let contentType = http.value(forHTTPHeaderField: "Content-Type"),
              let boundary = MultipartFormData.boundary(fromContentType: contentType),
              let parts = MultipartFormData.parse(data, boundary: boundary), !parts.isEmpty,
              let entrypoint = http.value(forHTTPHeaderField: "cf-entrypoint"),
              parts.contains(where: { $0.name == entrypoint })
        else {
            throw CloudflareCallFailure(status: http.statusCode, codes: [], message: "the version's code wasn't multipart with a cf-entrypoint")
        }
        return WorkerVersionContent(entrypoint: entrypoint, parts: parts)
    }

    /// Whether the Worker exists: `GET …/versions?per_page=1` is a 404 only when it doesn't.
    public func workerScriptExists(accountID: String, scriptName: String, apiToken: String) async throws -> Bool {
        let (data, http) = try await call("GET", scriptPath(accountID, scriptName) + "/versions?per_page=1", apiToken: apiToken)
        if http.statusCode == 404 { return false }
        _ = try Self.envelopeResult(data, http)
        return true
    }

    /// Opens an assets upload session for `manifest`: its token, and whether Cloudflare asked for
    /// any file it doesn't hold. When it asks for none, the token is the completion token.
    public func openAssetsUploadSession(
        accountID: String, scriptName: String, manifest: AssetManifest, apiToken: String
    ) async throws -> (jwt: String, needsFiles: Bool) {
        struct Body: Encodable { let manifest: AssetManifest }
        let (data, http) = try await call(
            "POST", scriptPath(accountID, scriptName) + "/assets-upload-session",
            json: try JSONEncoder().encode(Body(manifest: manifest)), apiToken: apiToken)
        guard case .object(let result)? = try Self.envelopeResult(data, http),
              case .string(let jwt)? = result["jwt"]
        else { throw CloudflareCallFailure(status: http.statusCode, codes: [], message: "the upload session had no token") }
        var needsFiles = false
        if case .array(let buckets)? = result["buckets"] {
            needsFiles = buckets.contains { if case .array(let hashes) = $0 { return !hashes.isEmpty } else { return true } }
        }
        return (jwt, needsFiles)
    }

    /// `POST …/versions`: uploads a version without deploying it, returning its ID.
    public func uploadWorkerVersion(
        accountID: String, scriptName: String, metadata: JSONValue, parts: [MultipartPart], apiToken: String
    ) async throws -> String {
        let metadataPart = MultipartPart(
            name: "metadata", contentType: "application/json", data: try JSONEncoder().encode(metadata))
        let boundary = "anglesite-\(UUID().uuidString)"
        let body = MultipartFormData.build([metadataPart] + parts, boundary: boundary)
        let (data, http) = try await call(
            "POST", scriptPath(accountID, scriptName) + "/versions", body: body,
            contentType: "multipart/form-data; boundary=\(boundary)", apiToken: apiToken)
        guard case .object(let result)? = try Self.envelopeResult(data, http),
              case .string(let id)? = result["id"]
        else { throw CloudflareCallFailure(status: http.statusCode, codes: [], message: "the new version had no ID") }
        return id
    }

    /// `POST …/deployments`: puts `versionID` live at 100%, with `message` as its annotation.
    public func deployWorkerVersion(
        accountID: String, scriptName: String, versionID: String, message: String, apiToken: String
    ) async throws -> WorkerDeploymentSummary {
        let body: JSONValue = .object([
            "strategy": .string("percentage"),
            "versions": .array([.object(["version_id": .string(versionID), "percentage": .int(100)])]),
            "annotations": .object(["workers/message": .string(message)]),
        ])
        let (data, http) = try await call(
            "POST", scriptPath(accountID, scriptName) + "/deployments",
            json: try JSONEncoder().encode(body), apiToken: apiToken)
        guard case .object(let result)? = try Self.envelopeResult(data, http),
              case .string(let id)? = result["id"],
              case .string(let created)? = result["created_on"],
              let date = Self.parseCloudflareDate(created)
        else { throw CloudflareCallFailure(status: http.statusCode, codes: [], message: "the deployment had no ID or date") }
        return WorkerDeploymentSummary(deploymentID: id, versionID: versionID, createdOn: date)
    }

    // MARK: Plumbing

    private func call(
        _ method: String, _ path: String, json: Data? = nil, body: Data? = nil, contentType: String? = nil,
        apiToken: String
    ) async throws -> (Data, HTTPURLResponse) {
        guard let url = core.url(path) else { throw CloudflareError.malformedResponse }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let json {
            request.httpBody = json
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        } else if let body {
            request.httpBody = body
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        return try await core.perform(request, apiToken: apiToken)
    }

    /// The `result` of a v4 envelope, or a ``CloudflareCallFailure`` carrying Cloudflare's codes.
    static func envelopeResult(_ data: Data, _ http: HTTPURLResponse) throws -> JSONValue? {
        let object = (try? JSONSerialization.jsonObject(with: data)).flatMap(JSONValue.from)
        guard case .object(let envelope)? = object else {
            throw CloudflareCallFailure(status: http.statusCode, codes: [], message: "the response wasn't JSON")
        }
        let success: Bool = { if case .bool(let ok)? = envelope["success"] { return ok } else { return false } }()
        guard (200..<300).contains(http.statusCode), success else {
            var codes: [Int] = []
            var messages: [String] = []
            if case .array(let errors)? = envelope["errors"] {
                for case .object(let error) in errors {
                    if case .int(let code)? = error["code"] { codes.append(code) }
                    if case .string(let message)? = error["message"] { messages.append(message) }
                }
            }
            throw CloudflareCallFailure(
                status: http.statusCode, codes: codes,
                message: messages.isEmpty ? "request failed" : messages.joined(separator: "; "))
        }
        return envelope["result"]
    }
}
