import AnglesiteCore
import Foundation
import Observation

/// The fields of one block of the page, for the pane with its settings in each app. There is no Save: each
/// change goes to the page at once, as one step of Undo (design doc of #1588, §1).
@MainActor
@Observable
public final class WYSIWYGBlockFields {
    private static let logSource = "wysiwyg-fields"

    public let controller: WYSIWYGCanvasController
    public let blockId: BlockId
    private let sourceDirectory: URL?
    /// The site's stylesheet as it was when the block was selected, for `isHardToRead(_:)`.
    private let globalCSS: String

    /// - Parameters:
    ///   - controller: The editor of the page.
    ///   - blockId: The block.
    ///   - sourceDirectory: The folder with the site's source, if a site is open.
    public init(controller: WYSIWYGCanvasController, blockId: BlockId, sourceDirectory: URL?) {
        (self.controller, self.blockId, self.sourceDirectory) = (controller, blockId, sourceDirectory)
        globalCSS = sourceDirectory.flatMap {
            try? String(contentsOf: $0.appendingPathComponent(DesignApplyService.globalCSSRelativePath), encoding: .utf8)
        } ?? ""
    }

    /// The block, or `nil` when it isn't on the page any more.
    public var node: BlockNode? { controller.model.blocks[blockId] }

    /// The fields that the owner can change for this kind of block, from the site's list of blocks.
    public var descriptors: [WYSIWYGPropDescriptor] {
        guard let node else { return [] }
        let hasCaptions = !stringValue(for: "captions").isEmpty
        return WYSIWYGBlockPalette.props(of: node.componentName, in: controller.blockPalette)
            .filter { $0.kind != .language || hasCaptions }
    }

    /// The HTML tag, or `nil` for a block of the site and for words with no element of their own.
    public var elementTag: String? {
        guard let node, node.manifestName == nil, let first = node.componentName.first,
              first.isLowercase, !node.componentName.contains("-") else { return nil }
        return node.componentName
    }

    // MARK: - Values

    public func stringValue(for name: String) -> String {
        guard case .string(let value)? = node?.props[name] else { return "" }
        return value
    }

    /// The value of a pop-up button's prop: what the page's source says, or what the component uses
    /// while the source says nothing.
    public func choice(for descriptor: WYSIWYGPropDescriptor) -> String {
        let value = stringValue(for: descriptor.name)
        return value.isEmpty ? descriptor.defaultValue ?? "" : value
    }

    /// `true` when `descriptor`'s color is hard to read on the color it names in `readableOn`, in the
    /// light or the dark version of the site.
    public func isHardToRead(_ descriptor: WYSIWYGPropDescriptor) -> Bool {
        guard let behind = descriptors.first(where: { $0.name == descriptor.readableOn }),
              let letters = ThemeColorToken(rawValue: choice(for: descriptor)),
              let wall = ThemeColorToken(rawValue: choice(for: behind)) else { return false }
        return !ThemeColorToken.isLargeTextReadable(letters, on: wall, css: globalCSS)
    }

    public func setString(_ value: String, for name: String) {
        send(.string(value), for: name)
    }

    /// The descriptions that the page doesn't have yet, by prop.
    private var sentDescriptions: [String: ImageDescription] = [:]

    public func imageDescription(for name: String) -> ImageDescription {
        sentDescriptions[name] ?? ImageDescription(alt: node?.props[name])
    }

    public func setImageDescription(_ description: ImageDescription, for name: String) {
        // Not only what the page has: the owner can take back a change that is still on its way.
        guard description != imageDescription(for: name) else { return }
        sentDescriptions[name] = description
        let change = send(description.alt, for: name)
        Task {
            await change.value
            if sentDescriptions[name] == description { sentDescriptions[name] = nil }
        }
    }

    public func numberValue(for name: String) -> Double {
        guard case .number(let value)? = node?.props[name] else { return 0 }
        return value
    }

    /// The value of a stepper: what the page's source says, or what the component uses while the source
    /// says nothing.
    public func number(for descriptor: WYSIWYGPropDescriptor) -> Double {
        switch node?.props[descriptor.name] {
        case .number(let value)?: return value
        case .string(let text)?: if let value = Double(text) { return value }
        default: break
        }
        return descriptor.defaultValue.flatMap(Double.init) ?? 0
    }

    public func setNumber(_ value: Double, for name: String) {
        // The attribute of an HTML element is text.
        let isAttribute = node?.kind == .element
        let text = value.formatted(.number.grouping(.never).locale(Locale(identifier: "en_US_POSIX")))
        send(isAttribute ? .string(text) : .number(value), for: name)
    }

    /// Whether a switch of a block is on. The page's source has the attribute then, with a value or without:
    /// to a component, `"false"` is a text like each other, so it is on too.
    public func boolValue(for name: String) -> Bool {
        switch node?.props[name] {
        case nil, .string("")?, .bool(false)?: false
        default: true
        }
    }

    /// Turns a switch of a block on, or takes its attribute away.
    public func setBool(_ value: Bool, for name: String) {
        send(value ? .string("true") : .null, for: name)
    }

    @ObservationIgnored private var lastCommit: Task<Void, Never>?

    /// Changes one after the other: the page refuses a change made from the version before the last one,
    /// so a second change sent too early would be lost.
    public func commit(name: String, value: PropValue) async { await send(value, for: name).value }

    /// Waits until the page has all changes.
    public func settled() async { await lastCommit?.value }

    @discardableResult
    private func send(_ value: PropValue, for name: String) -> Task<Void, Never> {
        let earlier = lastCommit
        let task = Task {
            await earlier?.value
            let previous = node?.props[name] ?? .null
            await controller.submit(.setProp(blockId: blockId, propName: name, value: value, previousValue: previous))
        }
        lastCommit = task
        return task
    }

    // MARK: - Files (#2366)

    /// Why a file that the owner chose isn't in the block.
    public enum FileProblem: Error, Equatable, Sendable {
        /// No site is open to put the file in.
        case noSite
        /// The site can't use the file.
        case refused(WYSIWYGMediaAssetImporter.ImportError)
        /// The file wasn't copied, or the page didn't take it.
        case failed
    }

    /// What the prop's current value is: nothing yet, a file on the site, a missing file, or one
    /// the published page refuses.
    public func fileStatus(for name: String) -> WYSIWYGMediaFileStatus {
        WYSIWYGMediaFileStatus.check(value: stringValue(for: name), siteDirectory: sourceDirectory)
    }

    /// Copies the file at `url` into the site and points the prop at the copy, as one undo step. The
    /// copy is off the main actor: a video is converted, and can be large.
    ///
    /// The file this replaces, if it was a sound or video file, and the new copy are both tracked
    /// by the canvas: whichever no page uses any more is moved out of the published site, and back
    /// again on Undo/Redo (`WYSIWYGCanvasController.reconcileMedia()`).
    public func chooseFile(at url: URL, for descriptor: WYSIWYGPropDescriptor, undoActionName: String) async throws(FileProblem) {
        guard let kind = descriptor.fileKind else { throw .failed }
        guard let sourceDirectory else { throw .noSite }
        let path: String
        do {
            path = try await Task.detached(priority: .userInitiated) {
                #if canImport(Darwin)
                let didAccess = url.startAccessingSecurityScopedResource()
                defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
                #endif
                return try await WYSIWYGMediaAssetImporter.importFile(at: url, kind: kind, siteDirectory: sourceDirectory)
            }.value
        } catch let refusal as WYSIWYGMediaAssetImporter.ImportError {
            throw .refused(refusal)
        } catch {
            let reason = "couldn't add \(url.lastPathComponent) to the site: \(error.localizedDescription)" // owner-error-text: not shown (Debug pane)
            await LogCenter.shared.append(source: Self.logSource, level: .warn, text: reason)
            throw .failed
        }
        let previous = node?.props[descriptor.name] ?? .null
        var tracked = [path]
        if case .string(let replaced) = previous, replaced.hasPrefix("/audio/") || replaced.hasPrefix("/video/") {
            tracked.append(replaced)
        }
        controller.trackMedia(tracked)
        let result = await controller.submit(
            .setProp(blockId: blockId, propName: descriptor.name, value: .string(path), previousValue: previous),
            undoActionName: undoActionName)
        await controller.reconcileMedia()
        guard case .applied = result else { throw .failed }
        await controller.commitMedia([path])
    }
}
