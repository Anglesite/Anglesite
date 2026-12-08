import Foundation

/// The live deployment of a Worker, as `GET …/workers/scripts/{name}/deployments` reports it: the
/// version serving 100% of traffic, and when it went live (#2213, design doc §1).
public struct WorkerDeploymentSummary: Sendable, Equatable {
    public let deploymentID: String
    public let versionID: String
    public let createdOn: Date

    public init(deploymentID: String, versionID: String, createdOn: Date) {
        self.deploymentID = deploymentID
        self.versionID = versionID
        self.createdOn = createdOn
    }
}

struct CFDeploymentList: Decodable, Sendable {
    struct Deployment: Decodable, Sendable {
        struct Version: Decodable, Sendable {
            let version_id: String
            let percentage: Double
        }
        let id: String
        let created_on: String
        let versions: [Version]
    }
    let deployments: [Deployment]
}

struct CFAssetsUploadSession: Decodable, Sendable {
    let jwt: String?
    let buckets: [[String]]?
}

private struct AssetsUploadSessionBody: Encodable, Sendable {
    let manifest: AssetManifest
}

extension HTTPCloudflareClient {
    /// The newest deployment of `scriptName` and the version it serves at 100%, or `nil` when the
    /// Worker has no such deployment (a gradual rollout, or none yet). "Newest" is by `created_on`:
    /// the list's order isn't documented, and a just-made deployment can be missing from a stale
    /// read, so the caller compares the time with when its own deploy finished.
    public func latestDeployment(accountID: String, scriptName: String, apiToken: String) async throws -> WorkerDeploymentSummary? {
        let path = "/accounts/\(accountID)/workers/scripts/\(Self.pathComponent(scriptName))/deployments"
        let list = try await core.get(path, apiToken: apiToken, as: CFDeploymentList.self)
        return Self.latest(of: list)
    }

    /// Opens an assets upload session for `manifest` and leaves it unused, returning whether
    /// Cloudflare asked for any file. Right after a publish, Cloudflare holds every file the
    /// publish uploaded, so a session for the manifest recorded for it must ask for none; one that
    /// does means the recorded manifest isn't what wrangler sent (design doc §1, "Drift").
    public func assetsUploadSessionNeedsFiles(
        accountID: String, scriptName: String, manifest: AssetManifest, apiToken: String
    ) async throws -> Bool {
        let path = "/accounts/\(accountID)/workers/scripts/\(Self.pathComponent(scriptName))/assets-upload-session"
        let session = try await core.post(
            path, body: AssetsUploadSessionBody(manifest: manifest), apiToken: apiToken, as: CFAssetsUploadSession.self)
        return !(session.buckets ?? []).allSatisfy(\.isEmpty)
    }

    static func latest(of list: CFDeploymentList) -> WorkerDeploymentSummary? {
        let dated = list.deployments.compactMap { deployment -> (CFDeploymentList.Deployment, Date)? in
            guard let date = parseCloudflareDate(deployment.created_on) else { return nil }
            return (deployment, date)
        }
        guard let (newest, date) = dated.max(by: { $0.1 < $1.1 }),
              let version = newest.versions.first(where: { $0.percentage >= 100 })
        else { return nil }
        return WorkerDeploymentSummary(deploymentID: newest.id, versionID: version.version_id, createdOn: date)
    }

    /// Cloudflare's timestamps, with or without fractional seconds.
    static func parseCloudflareDate(_ string: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: string) { return date }
        return ISO8601DateFormatter().date(from: string)
    }

    private static func pathComponent(_ name: String) -> String {
        name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? name
    }
}
