import Foundation
import Observation
import UniformTypeIdentifiers
import AnglesiteCore

/// The native inspector's model for one selected WYSIWYG block (#1588 Task 6) — the WYSIWYG
/// analog of `TypedEntryEditorModel`'s per-field binding methods (`TypedEntryEditorModel.swift`),
/// but committing per-edit through `Op.setProp` rather than buffering until an explicit Save: the
/// canvas has no Save step, everything applies live (design doc §1).
@MainActor
@Observable
final class WYSIWYGInspectorModel {
    /// `LogCenter` source string for `setEmbeddedLicense`'s rejection paths — mirrors
    /// `WYSIWYGImageAssetIngestor.logSource`'s doc comment style, a separate source from that
    /// type's `"wysiwyg-drop"` since this is the inspector's own rewrite path, not the drop
    /// pipeline.
    private static let logSource = "wysiwyg-license"

    let controller: WYSIWYGCanvasController
    let blockId: BlockId
    private let sourceDirectory: URL?
    private let collection: LicensableCollection?
    private let licensingPolicy: LicensingPolicy
    /// The site's stylesheet as it was when the block was selected, for `isHardToRead(_:)`.
    private let globalCSS: String

    /// What the license section (#1672) should render for the selected block right now. Stored
    /// (not computed) and refreshed explicitly by `refreshLicenseSection()` — both on `init` and
    /// after `setEmbeddedLicense(_:)` rewrites the file — because a license rewrite never touches
    /// `controller.model` (the block's `src` prop is untouched), so nothing would otherwise tell
    /// `@Observable` to re-render the section.
    private(set) var licenseSectionState: WYSIWYGLicenseSectionState?

    /// `sourceDirectory` is the open site's `Source/` directory (nil when no site is open, or in
    /// tests that don't need the license section); `routePath` is the active preview route,
    /// resolved to a `LicensableCollection` the same way `InsertCommands.insertImage` does.
    /// Both default so every existing 2-arg call site keeps compiling unchanged.
    init(controller: WYSIWYGCanvasController, blockId: BlockId, sourceDirectory: URL? = nil, routePath: String = "/") {
        self.controller = controller
        self.blockId = blockId
        self.sourceDirectory = sourceDirectory
        self.collection = LicensableCollection(routePath: routePath)
        self.licensingPolicy = sourceDirectory.flatMap { try? LicensingStore(sourceDirectory: $0).load() } ?? LicensingPolicy()
        self.globalCSS = sourceDirectory.flatMap {
            try? String(contentsOf: $0.appendingPathComponent(DesignApplyService.globalCSSRelativePath), encoding: .utf8)
        } ?? ""
        refreshLicenseSection()
    }

    private var node: BlockNode? { controller.model.blocks[blockId] }

    /// The editable props for this block's kind, from the site's list of blocks.
    var descriptors: [WYSIWYGPropDescriptor] {
        guard let node else { return [] }
        return WYSIWYGBlockPalette.props(of: node.componentName, in: controller.blockPalette)
    }

    // MARK: - The element (Metadata)

    /// One attribute that the page's source gives the element.
    struct ElementAttribute: Equatable, Identifiable {
        let name: String
        /// Empty for an attribute that has no value, such as `hidden`. `nil` when the element doesn't
        /// have this attribute.
        let value: String?

        var id: String { name }
    }

    /// The HTML tag, or `nil` for a block of the site and for words with no element of their own.
    var elementTag: String? {
        guard let node, node.manifestName == nil, let first = node.componentName.first,
              first.isLowercase, !node.componentName.contains("-") else { return nil }
        return node.componentName
    }

    /// What the owner calls the element: "Heading 1", or the block's own name.
    var elementName: String {
        guard let node else { return "" }
        if let name = node.manifestName { return name }
        guard !node.componentName.isEmpty else { return String(localized: "Text") }
        return elementTag.flatMap(HTMLElementName.name(ofTag:)) ?? node.componentName
    }

    /// The attributes that no control above them shows, by name. An HTML element always shows its ID
    /// and its class, so that the owner sees when it has none.
    ///
    /// They are for reading only: the page model gives `class={name}` and `class="name"` as the same
    /// text, and an edit of the first one would write over code.
    var elementAttributes: [ElementAttribute] {
        guard let node else { return [] }
        let isEditedAbove = Set(descriptors.map(\.name))
        let always = elementTag == nil ? [] : ["id", "class"]
        let others = node.props.keys.filter { !always.contains($0) }.sorted()
        return (always + others).filter { !isEditedAbove.contains($0) }.compactMap { name -> ElementAttribute? in
            switch node.props[name] {
            case nil: ElementAttribute(name: name, value: nil)
            case .string(let value): ElementAttribute(name: name, value: value)
            case .number(let value): ElementAttribute(name: name, value: value.formatted(.number.grouping(.never)))
            case .bool(let value): ElementAttribute(name: name, value: String(value))
            case .null: ElementAttribute(name: name, value: "")
            case .object, .array: nil
            }
        }
    }

    func stringValue(for name: String) -> String {
        guard case .string(let value)? = node?.props[name] else { return "" }
        return value
    }

    /// The value of a pop-up button's prop: what the page's source says, or what the component uses
    /// while the source says nothing.
    func choice(for descriptor: WYSIWYGPropDescriptor) -> String {
        let value = stringValue(for: descriptor.name)
        return value.isEmpty ? descriptor.defaultValue ?? "" : value
    }

    /// `true` when `descriptor`'s color is hard to read on the color it names in `readableOn`, in the
    /// light or the dark version of the site.
    func isHardToRead(_ descriptor: WYSIWYGPropDescriptor) -> Bool {
        guard let behind = descriptors.first(where: { $0.name == descriptor.readableOn }),
              let letters = ThemeColorToken(rawValue: choice(for: descriptor)),
              let wall = ThemeColorToken(rawValue: choice(for: behind)) else { return false }
        return !ThemeColorToken.isLargeTextReadable(letters, on: wall, css: globalCSS)
    }

    func setString(_ value: String, for name: String) {
        Task { await commit(name: name, value: .string(value)) }
    }

    func numberValue(for name: String) -> Double {
        guard case .number(let value)? = node?.props[name] else { return 0 }
        return value
    }

    func setNumber(_ value: Double, for name: String) {
        Task { await commit(name: name, value: .number(value)) }
    }

    func boolValue(for name: String) -> Bool {
        guard case .bool(let value)? = node?.props[name] else { return false }
        return value
    }

    func setBool(_ value: Bool, for name: String) {
        Task { await commit(name: name, value: .bool(value)) }
    }

    private func commit(name: String, value: PropValue) async {
        let previous = node?.props[name] ?? .null
        await controller.submit(.setProp(blockId: blockId, propName: name, value: value, previousValue: previous))
    }

    // MARK: - File props (#2366)

    /// Why the last **Choose…** for a prop didn't take, in owner terms, keyed by prop name.
    /// Cleared when a later choice for that prop succeeds.
    private(set) var fileChoiceProblems: [String: String] = [:]

    /// What the prop's current value is: nothing yet, a file on the site, a missing file, or one
    /// the published page refuses.
    func fileStatus(for name: String) -> WYSIWYGMediaFileStatus {
        WYSIWYGMediaFileStatus.check(value: stringValue(for: name), siteDirectory: sourceDirectory)
    }

    /// Copies the file at `url` into the site and points the prop at the copy, as one undo step
    /// ("Undo Choose File"). The copy is off the main actor: a video is converted, and can be large.
    ///
    /// The file this replaces, if it was a sound or video file, and the new copy are both tracked
    /// by the canvas: whichever no page uses any more is moved out of the published site, and back
    /// again on Undo/Redo (`WYSIWYGCanvasController.reconcileMedia()`).
    @discardableResult
    func chooseFile(at url: URL, for descriptor: WYSIWYGPropDescriptor) async -> Bool {
        guard let kind = descriptor.fileKind else { return false }
        guard let sourceDirectory else {
            fileChoiceProblems[descriptor.name] = String(localized: "Open a site to add files to it.")
            return false
        }
        let path: String
        do {
            path = try await Task.detached(priority: .userInitiated) {
                let didAccess = url.startAccessingSecurityScopedResource()
                defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
                return try await WYSIWYGMediaAssetImporter.importFile(at: url, kind: kind, siteDirectory: sourceDirectory)
            }.value
        } catch {
            if !(error is WYSIWYGMediaAssetImporter.ImportError) {
                log("couldn't add \(url.lastPathComponent) to the site: \(error.localizedDescription)") // owner-error-text: not shown (Debug pane)
            }
            fileChoiceProblems[descriptor.name] = Self.problemText(for: error, kind: kind)
            return false
        }
        let previous = node?.props[descriptor.name] ?? .null
        var tracked = [path]
        if case .string(let replaced) = previous, replaced.hasPrefix("/audio/") || replaced.hasPrefix("/video/") {
            tracked.append(replaced)
        }
        controller.trackMedia(tracked)
        let result = await controller.submit(
            .setProp(blockId: blockId, propName: descriptor.name, value: .string(path), previousValue: previous),
            undoActionName: String(localized: "Choose File"))
        await controller.reconcileMedia()
        guard case .applied = result else {
            fileChoiceProblems[descriptor.name] = String(localized: "The file couldn't be added. Try again.")
            return false
        }
        fileChoiceProblems[descriptor.name] = nil
        await controller.commitMedia([path])
        return true
    }

    private static func problemText(for error: Error, kind: WYSIWYGMediaFileKind) -> String {
        switch error as? WYSIWYGMediaAssetImporter.ImportError {
        case .unsupportedFile:
            switch kind {
            case .audio: String(localized: "Choose a sound file, such as an MP3 or M4A file.")
            case .video: String(localized: "Choose a video file, such as an MP4 or MOV file.")
            case .captions: String(localized: "Choose a captions file that ends in .vtt.")
            case .image: String(localized: "Choose a picture, such as a JPEG or PNG file.")
            }
        case .imageRefused:
            String(localized: "This picture can't be used on your site. Try a different one.")
        case .notAFile:
            String(localized: "That item isn't a file. Choose a file.")
        case .tooLarge:
            String(localized: "This file is too big to publish. Choose a file smaller than 25 MB.")
        case .videoNotConverted:
            String(localized: "This video can't be used on your site. Try a different one.")
        case nil:
            String(localized: "The file couldn't be added. Try again.")
        }
    }

    /// Rewrites the selected block's image file in place with `license` embedded (#1672 resolved
    /// default 4) — atomically, at the resolved `public/` path. Only the file's own metadata
    /// changes; the block's `src` prop, and therefore what the page renders, is untouched, and
    /// `AppSettings.shared.lastUsedFileLicenseSelection` is deliberately not updated (resolved
    /// default 7 — that value is the attach-time picker's memory, not this one-off correction's).
    /// A no-op if the section isn't currently `.editable` or the write fails (defensive; the view
    /// only calls this when it's already showing the editable state). Every rejection path logs
    /// to `LogCenter` (this repo's "logs are sacred" convention, `AGENTS.md` / `CLAUDE.md`) so a
    /// failed rewrite is diagnosable from the debug pane rather than a silent no-op — mirrors
    /// `WYSIWYGImageAssetIngestor.ingest`'s fire-and-forget `Task { await logCenter.append(...) }`
    /// pattern, needed here too since this stays a synchronous method (its call site in
    /// `WYSIWYGInspectorView` isn't async).
    func setEmbeddedLicense(_ license: LicenseRef) {
        guard case .editable(_, let fileURL, let type) = licenseSectionState else { return }
        guard let data = try? Data(contentsOf: fileURL) else {
            log("couldn't read \(fileURL.lastPathComponent) to embed a license into it")
            return
        }
        guard let result = try? LicenseMetadataEmbedder.embed(license, into: data, type: type),
              case .embedded(let newData) = result
        else {
            log("embedding a license into \(fileURL.lastPathComponent) failed")
            return
        }
        do {
            try newData.write(to: fileURL, options: .atomic)
        } catch {
            log("writing the license-embedded copy of \(fileURL.lastPathComponent) back failed: \(error)")
            return
        }
        if case .string(let src)? = node?.props["src"] {
            Task { [controller] in await controller.commitMedia([src]) }
        }
        refreshLicenseSection()
    }

    private func log(_ text: String) {
        Task {
            await LogCenter.shared.append(source: Self.logSource, stream: .stderr, text: text)
        }
    }

    private func refreshLicenseSection() {
        licenseSectionState = Self.resolveLicenseSectionState(
            node: node, sourceDirectory: sourceDirectory, collection: collection, licensingPolicy: licensingPolicy)
    }

    private static func resolveLicenseSectionState(
        node: BlockNode?, sourceDirectory: URL?, collection: LicensableCollection?, licensingPolicy: LicensingPolicy
    ) -> WYSIWYGLicenseSectionState? {
        guard let node, node.componentName == "img" else { return nil }
        guard case .string(let src)? = node.props["src"] else { return nil }
        guard !licensingPolicy.suppressesFileEmbedding(for: collection) else { return nil }

        guard let sourceDirectory, let fileURL = WYSIWYGAssetLocator.resolve(src: src, siteDirectory: sourceDirectory) else {
            return .disabled(reason: String(localized: "This image isn't stored in the site, so its license can't be read or changed here."))
        }
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return .disabled(reason: String(localized: "This image's file is missing from the site."))
        }
        guard let type = UTType(filenameExtension: fileURL.pathExtension), LicenseMetadataEmbedder.supportedTypes.contains(type) else {
            return .unsupportedFormat
        }
        let data = (try? Data(contentsOf: fileURL)) ?? Data()
        return .editable(current: LicenseMetadataEmbedder.readLicense(from: data, type: type), fileURL: fileURL, type: type)
    }
}

/// What the WYSIWYG inspector's license section should render for the selected block (#1672).
/// `nil` from `WYSIWYGInspectorModel.licenseSectionState` means "don't show the section at all"
/// — only an `img` block whose page/collection doesn't suppress file-level licensing gets a
/// non-nil state here; every other block kind, and every non-asserting-collection page, are nil.
enum WYSIWYGLicenseSectionState: Equatable {
    /// `src` isn't a resolvable, existing file under `public/` — a remote URL, a `data:` URL, or
    /// a file that's gone missing. Shown disabled with `reason` as the explanatory label; never
    /// an alert.
    case disabled(reason: String)
    /// The file exists but its format has no metadata slot (`LicenseMetadataEmbedder.supportedTypes`
    /// doesn't include it, e.g. WebP) — shown disabled, stating the format carries no license slot.
    case unsupportedFormat
    /// A real, supported file: `current` is what's embedded today (`nil` = no license embedded),
    /// and choosing a catalog entry rewrites `fileURL` in place via `setEmbeddedLicense(_:)`.
    case editable(current: LicenseRef?, fileURL: URL, type: UTType)
}
