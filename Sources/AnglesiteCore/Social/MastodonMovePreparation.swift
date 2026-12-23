import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Writes what a move needs into the site's own files (#2671): the old account in the Moved From
/// list, the Fediverse switched on, and the old profile if the owner wants it.
///
/// Every step can run again, so a preparation that stopped halfway is repeated from the start.
struct MastodonMovePreparation: Sendable {
    enum Problem: Error, Equatable, Sendable {
        /// A picture from the old profile couldn't be read.
        case pictureUnavailable(String)
        /// The site's files couldn't be read or written.
        case notSaved(String)
    }

    /// Stages and commits files in one commit. Publishing builds only what is committed.
    typealias Commit = @Sendable (_ projectRoot: URL, _ relativePaths: [String], _ message: String) async -> String?

    /// The files with changes that no commit has, or `nil` when that can't be read. An entry that ends
    /// with a slash is a whole new folder.
    typealias Uncommitted = @Sendable (_ projectRoot: URL) async -> [String]?

    /// Mastodon refuses a picture over 8 MB, so a copy of one can't be larger.
    static let maximumPictureBytes = 8 * 1024 * 1024
    static let workerIDs = [WorkerComposition.activitypubWorkerID, "webfinger"]
    private static let configPath = ".site-config"
    private static let domainConfigPath = "anglesite.json"

    let sourceDirectory: URL
    let configDirectory: URL
    let transport: MastodonAccountClient.Transport
    let commit: Commit
    let uncommitted: Uncommitted

    /// - Parameter profile: The old profile, or `nil` to leave the site's own as it is.
    func run(oldActor: String, profile: MastodonProfile?) async throws {
        var changed: Set<String> = [Self.configPath]
        // The network first: if a picture fails, nothing is half written.
        let picture = try await image(at: profile?.picture, name: "fediverse-picture")
        let banner = try await image(at: profile?.banner, name: "fediverse-banner")

        let configURL = sourceDirectory.appendingPathComponent(Self.configPath)
        do {
            for image in [picture, banner].compactMap({ $0 }) {
                let relative = "\(WebsiteIconAsset.publicDirectoryRelativePath)/\(image.name)"
                let file = sourceDirectory.appendingPathComponent(relative)
                try FileManager.default.createDirectory(
                    at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try image.data.write(to: file, options: .atomic)
                changed.insert(relative)
            }
            let existing = try WebsiteAnalyticsAsset.loadConfig(siteDirectory: sourceDirectory)
            var updated = MovedFromAccounts.adding(oldActor, to: existing)
            if let picture { updated = SiteConfigFile.upsert([("AP_ICON", "/\(picture.name)")], into: updated) }
            if updated != existing { try updated.write(to: configURL, atomically: true, encoding: .utf8) }
        } catch {
            throw Problem.notSaved("\(error)")
        }
        guard MovedFromAccounts.load(siteDirectory: sourceDirectory).contains(oldActor) else {
            throw Problem.notSaved("the old account can't be listed: \(oldActor)")
        }

        if let profile, profile.bio != nil || banner != nil || !profile.links.isEmpty {
            let saved = DomainConfigStore(sourceDirectory: sourceDirectory).updateIfReadable { config in
                var fediverse = config.fediverse ?? .init()
                // Only what the old profile has. An empty bio there doesn't remove the site's own.
                if let bio = profile.bio { fediverse.bio = bio }
                if let banner { fediverse.banner = "/\(banner.name)" }
                if !profile.links.isEmpty { fediverse.links = profile.links }
                config.fediverse = fediverse
            }
            guard saved == .saved else { throw Problem.notSaved("anglesite.json: \(saved)") }
            changed.insert(Self.domainConfigPath)
        }
        if try await switchOnFediverse() { changed.insert(Self.domainConfigPath) }

        let paths = changed.sorted().filter {
            FileManager.default.fileExists(atPath: sourceDirectory.appendingPathComponent($0).path)
        }
        guard await commit(sourceDirectory, paths, "anglesite: prepare the move from Mastodon") == nil else { return }
        // No commit is fine when nothing changed. Otherwise the publish would leave the files out,
        // while the actor, whose text comes from the working files, names pictures that aren't there.
        guard let left = await uncommitted(sourceDirectory) else {
            throw Problem.notSaved("the site's history can't be read")
        }
        let missing = paths.filter { path in
            left.contains { $0 == path || ($0.hasSuffix("/") && path.hasPrefix($0)) }
        }
        guard missing.isEmpty else {
            throw Problem.notSaved("not in the site's history: \(missing.joined(separator: ", "))")
        }
    }

    /// Reads ``Uncommitted`` from the site's repository.
    static let uncommittedPaths: Uncommitted = { projectRoot in
        guard let result = try? await BackupCommand.defaultRunner(projectRoot, ["status", "--porcelain"]),
              result.exitCode == 0
        else { return nil }
        // Two letters and a space, then the path.
        return result.stdout.split(separator: "\n").map { String($0.dropFirst(3)) }
    }

    /// Switches on the Fediverse and the lookup that finds the site's handle. Returns whether
    /// anything changed.
    private func switchOnFediverse() async throws -> Bool {
        let store = SiteConfigStore(configDirectory: configDirectory)
        do {
            var settings = try await store.load()
            let active = DeployCoordinator.resolveActiveWorkerIDs(
                settings: settings, sourceDirectory: sourceDirectory).ids ?? []
            let missing = Self.workerIDs.filter { !active.contains($0) }
            guard !missing.isEmpty else { return false }
            for id in missing {
                settings.activeWorkerIDs = DeployCoordinator.toggledActiveWorkerIDs(
                    workerID: id, isOn: true, settings: settings, sourceDirectory: sourceDirectory)
            }
            try await store.save(settings)
            _ = await DeployCoordinator.syncWorkerActivationToAnglesiteJSON(
                configStore: store, sourceDirectory: sourceDirectory, settings: settings)
            return true
        } catch {
            throw Problem.notSaved("\(error)")
        }
    }

    // MARK: - Pictures

    private struct Image {
        let name: String
        let data: Data
    }

    /// Copies a picture into the site, so that it stays after the old server is gone.
    private func image(at url: URL?, name: String) async throws -> Image? {
        guard let url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = MastodonAccountClient.timeout
        let data: Data, http: HTTPURLResponse
        do {
            (data, http) = try await transport(request)
        } catch {
            try Task.checkCancellation()
            throw Problem.pictureUnavailable("\(url.absoluteString): \(error)")
        }
        guard (200..<300).contains(http.statusCode), data.count <= Self.maximumPictureBytes,
              let kind = Self.fileExtension(of: data)
        else { throw Problem.pictureUnavailable("\(url.absoluteString): HTTP \(http.statusCode), \(data.count) bytes") }
        return Image(name: "\(name).\(kind)", data: data)
    }

    /// The kind of picture, from its first bytes. The file goes on the owner's site, so neither the
    /// server's word nor the address decides; anything else, SVG included, is refused.
    static func fileExtension(of data: Data) -> String? {
        let head = [UInt8](data.prefix(12))
        func starts(_ bytes: [UInt8], at offset: Int = 0) -> Bool {
            head.count >= offset + bytes.count && Array(head[offset..<(offset + bytes.count)]) == bytes
        }
        if starts([0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if starts([0xFF, 0xD8, 0xFF]) { return "jpg" }
        if starts(Array("GIF8".utf8)) { return "gif" }
        if starts(Array("RIFF".utf8)), starts(Array("WEBP".utf8), at: 8) { return "webp" }
        return nil
    }

    private static let session = CappedHTTPTransport.session(requestTimeout: 20, resourceTimeout: 120)

    /// Production transport for the pictures, with a larger limit than the one for text.
    static let pictureTransport: MastodonAccountClient.Transport = { request in
        try await CappedHTTPTransport.fetch(
            request, session: session, cap: maximumPictureBytes,
            tooLarge: { Problem.pictureUnavailable("the picture is too large (\($0) bytes)") })
    }
}
