import AnglesiteSiteModel
import Foundation

/// Joins a site that other people edit: makes the full copy on this computer, checks it, and makes it
/// a site that the app can open.
///
/// The download goes to a temporary folder. The site is only in the person's folder when it is complete,
/// so a stop in the middle leaves nothing that looks like a site.
public struct SharedSiteJoiner: Sendable {
    /// What the join does now.
    public enum Step: Sendable, Equatable {
        /// The download, with the number of bytes that are here.
        case downloading(received: Int64)
        case checking
    }

    /// Why a site can't be joined, apart from the download.
    public enum Problem: Error, Sendable, Equatable {
        /// The shared copy doesn't have the files of an Anglesite site.
        case notASite
        /// Files that not every computer of the team can have. The paths are in `Source/`.
        case files([String])
    }

    let engine: any SharedCopyEngine
    let pause: Duration

    public init() { self.init(engine: SharedCopyEngines.live) }

    /// - Parameter pause: The time between two looks at how much is here.
    init(engine: any SharedCopyEngine, pause: Duration = .milliseconds(500)) {
        self.engine = engine
        self.pause = pause
    }

    /// Makes the copy.
    ///
    /// - Parameters:
    ///   - address: The address of the shared copy.
    ///   - name: The name of the site, which the app shows.
    ///   - author: Who publishes from this computer.
    ///   - folder: Where the site goes. It must not be in iCloud Drive, because iCloud and the team's
    ///     copy would both change the files.
    ///   - onStep: Gets each step.
    /// - Returns: The new site.
    /// - Throws: ``Problem``, ``SharedCopyFailure``, an error of Foundation, or `CancellationError`. No
    ///   site is made then.
    public func join(
        _ address: String, name: String, author: SharedCopyAuthor, into folder: URL, onStep: @escaping @Sendable (Step) async -> Void
    ) async throws -> AnglesitePackage {
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        // On the same disk as the folder, so the move at the end takes no time and no second copy.
        let temporary = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true)
        defer { try? files.removeItem(at: temporary) }
        let (package, _) = try AnglesitePackage.createSkeleton(
            at: temporary.appendingPathComponent("site.\(AnglesitePackage.packageExtension)", isDirectory: true), displayName: name)

        await onStep(.downloading(received: 0))
        let copy = try await withThrowingTaskGroup(of: SharedCopy?.self) { group in
            group.addTask { try await SharedCopy.download(from: address, at: package.sourceURL, engine: engine) }
            group.addTask {
                while !Task.isCancelled {
                    try? await Task.sleep(for: pause)
                    if !Task.isCancelled { await onStep(.downloading(received: Self.received(in: package.sourceURL))) }
                }
                return nil
            }
            defer { group.cancelAll() }
            while let copy = try await group.next() { if let copy { return copy } }
            throw CancellationError()
        }
        try Task.checkCancellation()

        await onStep(.checking)
        // Before the files are made: Windows can't make each of them, and stops with an unclear reason.
        let version = try await check(copy)
        try await copy.writeFiles()
        try Task.checkCancellation()
        try SharedSiteState(version: version.id, author: author).save(to: package.configURL)
        let destination = Self.freeURL(for: name, in: folder)
        try files.moveItem(at: package.url, to: destination)
        return AnglesitePackage(url: destination)
    }

    /// What ``SharedSiteUpdater`` checks for each later version: only files that each computer can have,
    /// and that are files.
    private func check(_ copy: SharedCopy) async throws -> SharedCopyVersion {
        guard let version = try await copy.saved() else { throw Problem.notASite }
        let all = try await copy.changes(from: nil, to: version)
        let paths = Set(all.map(\.path))
        guard paths.contains(".site-config"), paths.contains("package.json") else { throw Problem.notASite }
        let refused = Set(all.filter { $0.form == .other || !SharedSiteUpdater.isSafe($0.path) }.map(\.path))
            .union(SharedSiteFileNames.findings(in: all.map(\.path)).map(\.path))
        guard refused.isEmpty else { throw Problem.files(refused.sorted()) }
        return version
    }

    /// How many bytes of the history are here. Git writes it as one large file, which grows.
    static func received(in sourceDirectory: URL) -> Int64 {
        let packs = sourceDirectory.appendingPathComponent(".git/objects/pack").path
        let names = (try? FileManager.default.contentsOfDirectory(atPath: packs)) ?? []
        return names.reduce(0) { sum, name in
            let size = (try? FileManager.default.attributesOfItem(atPath: packs + "/" + name))?[.size] as? NSNumber
            return sum + (size?.int64Value ?? 0)
        }
    }

    /// A name that no other site in the folder has.
    static func freeURL(for name: String, in folder: URL) -> URL {
        let base = SiteSlug.derive(from: name)
        var number = 1
        while true {
            let url = folder.appendingPathComponent(
                "\(base)\(number == 1 ? "" : "-\(number)").\(AnglesitePackage.packageExtension)", isDirectory: true)
            if (try? FileManager.default.attributesOfItem(atPath: url.path)) == nil { return url }
            number += 1
        }
    }
}
