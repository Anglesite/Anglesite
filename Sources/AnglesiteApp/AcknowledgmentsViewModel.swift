import Foundation
import AnglesiteCore

/// Identifies one row in the Acknowledgments list. `OSSAttribution.id` (`name@version`) is not
/// unique across sources on its own — the app-binary, container-image, website-template, and
/// emdash-site manifests are independently-generated dependency trees that can (and do) share
/// identical `name@version` pairs, e.g. npm packages common to both the container image and the
/// website template, or to the website template and the EmDash overlay built on it. Pairing the
/// id with its source keeps SwiftUI `List` selection/tagging unique and lookups unambiguous.
public struct SelectedAttribution: Hashable, Sendable {
    public let source: AttributionSource
    public let id: OSSAttribution.ID

    public init(source: AttributionSource, id: OSSAttribution.ID) {
        self.source = source
        self.id = id
    }
}

/// Backs the Acknowledgments window (App menu, next to About). Kept separate from the SwiftUI
/// view so grouping/search/error-handling logic is unit-testable without a rendering harness —
/// same split as `TokenOnboarding`/`DeployModel`.
@MainActor
@Observable
public final class AcknowledgmentsViewModel {
    public private(set) var catalogs: [AttributionSource: [OSSAttribution]] = [:]
    public var searchText: String = ""
    public var selection: SelectedAttribution?
    public private(set) var unavailableSources: Set<AttributionSource> = []
    /// Who made the photos in the New Site window.
    public private(set) var photos: [StarterPhotoCredit] = []

    private let load: @Sendable (AttributionSource) throws -> [OSSAttribution]
    private let loadPhotos: @Sendable () throws -> [StarterPhotoCredit]
    private let log: @Sendable (String) -> Void

    public init(
        load: @escaping @Sendable (AttributionSource) throws -> [OSSAttribution] = { try AttributionCatalog.load($0) },
        loadPhotos: @escaping @Sendable () throws -> [StarterPhotoCredit] = {
            try TemplateRuntime.resolve().url.map { try StarterPhotoCredit.load(templateDirectory: $0) } ?? []
        },
        log: @escaping @Sendable (String) -> Void = { message in
            Task { await LogCenter.shared.append(source: "acknowledgments", stream: .stderr, text: message) }
        }
    ) {
        self.load = load
        self.loadPhotos = loadPhotos
        self.log = log
    }

    /// Loads every source independently — one source failing to decode must not hide the
    /// others (see `AttributionCatalogError`). Each source's read + JSON-decode (potentially
    /// ~MB-scale — see docs/superpowers/specs/2026-07-31-oss-attributions-design.md) is hopped
    /// off the main actor via `Task.detached` so opening the window never blocks it.
    public func loadAll() async {
        for source in AttributionSource.allCases {
            let load = self.load
            do {
                catalogs[source] = try await Task.detached(priority: .userInitiated) {
                    try load(source)
                }.value
            } catch {
                unavailableSources.insert(source)
                log("Failed to load \(source.rawValue) attributions: \(error)")
            }
        }
        let loadPhotos = self.loadPhotos
        do {
            photos = try await Task.detached(priority: .userInitiated) { try loadPhotos() }.value
        } catch {
            log("Failed to load the photo credits: \(error)")
        }
    }

    /// The photos whose title or author has the search text.
    public var filteredPhotos: [StarterPhotoCredit] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return photos }
        return photos.filter {
            $0.title.localizedCaseInsensitiveContains(query) || $0.author.localizedCaseInsensitiveContains(query)
        }
    }

    public func filtered(_ source: AttributionSource) -> [OSSAttribution] {
        let entries = catalogs[source] ?? []
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return entries }
        return entries.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    public func attribution(withID selection: SelectedAttribution) -> OSSAttribution? {
        catalogs[selection.source]?.first { $0.id == selection.id }
    }
}
