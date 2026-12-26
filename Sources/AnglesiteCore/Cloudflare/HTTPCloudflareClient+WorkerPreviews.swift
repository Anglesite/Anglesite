import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One Worker Preview, as `GET …/workers/workers/{worker}/previews` lists it. ``DraftSharing`` uses
/// one for each draft (#2781).
struct WorkerPreview: Sendable, Equatable {
    let id: String
    let name: String
    let urls: [String]
    let createdOn: Date
}

private struct CFWorkerPreview: Decodable, Sendable {
    let id: String
    let name: String
    let urls: [String]?
    let created_on: String
    let deployed_on: String?
}

/// The Worker Preview calls that ``DraftSharing`` makes. `cf` 1.2.0 has no command that lists
/// previews. None of these calls reads or changes the Worker's live version.
extension HTTPCloudflareClient {
    private func previewsPath(_ accountID: String, _ workerName: String) -> String {
        "/accounts/\(accountID)/workers/workers/\(Self.pathComponent(workerName))/previews"
    }

    /// The previews of `workerName`, newest first.
    ///
    /// One that nothing was uploaded to yet isn't listed: it has no page to show.
    func workerPreviews(accountID: String, workerName: String, apiToken: String) async throws -> [WorkerPreview] {
        let path = previewsPath(accountID, workerName) + "?per_page=100&order_by=created_on&order=desc"
        return try await core.paginated(path, apiToken: apiToken, as: CFWorkerPreview.self).compactMap { preview in
            guard preview.deployed_on != nil, let created = Self.parseCloudflareDate(preview.created_on) else { return nil }
            return WorkerPreview(id: preview.id, name: preview.name, urls: preview.urls ?? [], createdOn: created)
        }
    }

    /// Deletes one preview of `workerName`. One that's already gone counts as deleted.
    func deleteWorkerPreview(accountID: String, workerName: String, id: String, apiToken: String) async throws {
        guard let url = core.url(previewsPath(accountID, workerName) + "/\(Self.pathComponent(id))") else {
            throw CloudflareError.malformedResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        let (data, http) = try await core.perform(request, apiToken: apiToken)
        if http.statusCode == 404 { return }
        _ = try Self.envelopeResult(data, http)
    }
}
