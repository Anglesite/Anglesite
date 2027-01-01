import Foundation
import Observation
import UniformTypeIdentifiers
import AnglesiteCore

/// What the owner pasted in an Embed block (#2944) and the page doesn't have yet.
enum PendingEmbed: Equatable {
    /// The app asks the service whether other sites can show the page. Holds the pasted text.
    case checking(String)
    /// The owner is asked whether the site may show the service.
    case question(EmbedAddress)

    /// What the address field shows meanwhile.
    var text: String {
        switch self {
        case .checking(let text): text
        case .question(let address): address.url.absoluteString
        }
    }
}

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
    /// The Microdata section.
    let microdata: MicrodataModel
    /// What the Style tab shows for the block.
    let style: ElementStyleModel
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
    /// `registerStyleChange` makes a change in the Style tab one ⌘Z step. `embedCheck` is for tests.
    init(
        controller: WYSIWYGCanvasController, blockId: BlockId, sourceDirectory: URL? = nil, routePath: String = "/",
        registerStyleChange: @escaping @MainActor ([AssistantEditSnapshot.FileChange]) -> Void = { _ in },
        embedCheck: EmbedFrameCheck = EmbedFrameCheck()
    ) {
        style = ElementStyleModel(
            controller: controller, blockId: blockId, sourceDirectory: sourceDirectory, register: registerStyleChange)
        self.controller = controller
        self.blockId = blockId
        self.microdata = MicrodataModel(controller: controller, blockId: blockId)
        self.embedCheck = embedCheck
        self.sourceDirectory = sourceDirectory
        self.collection = LicensableCollection(routePath: routePath)
        self.licensingPolicy = sourceDirectory.flatMap { try? LicensingStore(sourceDirectory: $0).load() } ?? LicensingPolicy()
        self.globalCSS = sourceDirectory.flatMap {
            try? String(contentsOf: $0.appendingPathComponent(DesignApplyService.globalCSSRelativePath), encoding: .utf8)
        } ?? ""
        refreshLicenseSection()
        if node?.componentName == "Embed" {
            embedText = controller.pendingEmbeds[blockId]?.text ?? stringValue(for: "src")
            readEmbedPermissions()
        }
    }

    private var node: BlockNode? { controller.model.blocks[blockId] }

    /// Whether the block shows a drawing, which the Drawing sheet can change.
    var isDrawing: Bool { node?.componentName == SiteDrawing.componentName }

    /// The editable props for this block's kind, from the site's list of blocks.
    var descriptors: [WYSIWYGPropDescriptor] {
        guard let node else { return [] }
        let hasCaptions = !stringValue(for: "captions").isEmpty
        return WYSIWYGBlockPalette.props(of: node.componentName, in: controller.blockPalette)
            .filter { $0.kind != .language || hasCaptions }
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
        var isEditedAbove = Set(descriptors.map(\.name))
        // They have a section of their own, but not for a block of the site.
        if microdata.availability == .element { isEditedAbove.formUnion(MicrodataAttribute.allCases.map(\.rawValue)) }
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

    /// The descriptions that the page doesn't have yet, by prop.
    private var sentDescriptions: [String: ImageDescription] = [:]

    func imageDescription(for name: String) -> ImageDescription {
        sentDescriptions[name] ?? ImageDescription(alt: node?.props[name])
    }

    func setImageDescription(_ description: ImageDescription, for name: String) {
        // Not only what the page has: the owner can take back a change that is still on its way.
        guard description != imageDescription(for: name) else { return }
        sentDescriptions[name] = description
        Task {
            await commit(name: name, value: description.alt)
            if sentDescriptions[name] == description { sentDescriptions[name] = nil }
        }
    }

    func numberValue(for name: String) -> Double {
        guard case .number(let value)? = node?.props[name] else { return 0 }
        return value
    }

    /// The value of a stepper: what the page's source says, or what the component uses while the source
    /// says nothing.
    func number(for descriptor: WYSIWYGPropDescriptor) -> Double {
        switch node?.props[descriptor.name] {
        case .number(let value)?: return value
        case .string(let text)?: if let value = Double(text) { return value }
        default: break
        }
        return descriptor.defaultValue.flatMap(Double.init) ?? 0
    }

    func setNumber(_ value: Double, for name: String) {
        // The attribute of an HTML element is text.
        let isAttribute = node?.kind == .element
        let text = value.formatted(.number.grouping(.never).locale(Locale(identifier: "en_US_POSIX")))
        Task { await commit(name: name, value: isAttribute ? .string(text) : .number(value)) }
    }

    /// Whether a switch of a block is on. The page's source has the attribute then, with a value or without:
    /// to a component, `"false"` is a text like each other, so it is on too.
    func boolValue(for name: String) -> Bool {
        switch node?.props[name] {
        case nil, .string("")?, .bool(false)?: false
        default: true
        }
    }

    /// Turns a switch of a block on, or takes its attribute away.
    func setBool(_ value: Bool, for name: String) {
        Task { await commit(name: name, value: value ? .string("true") : .null) }
    }

    @ObservationIgnored private var lastCommit: Task<Void, Never>?

    /// Changes one after the other: the page refuses a change made from the version before the last one,
    /// so a second change sent too early would be lost.
    private func commit(name: String, value: PropValue) async {
        let earlier = lastCommit
        let task = Task {
            await earlier?.value
            let previous = node?.props[name] ?? .null
            await controller.submit(.setProp(blockId: blockId, propName: name, value: value, previousValue: previous))
        }
        lastCommit = task
        await task.value
    }

    // MARK: - Embeds (#2944)

    @ObservationIgnored private let embedCheck: EmbedFrameCheck
    /// The text in the address field: the block's address, or what the owner is typing.
    var embedText = ""
    /// Why the text in the field can't be used, in owner terms.
    private(set) var embedProblem: String?
    /// The services that the site's blocks may show, from `.site-config`.
    private(set) var allowedEmbedHosts: [String] = []
    @ObservationIgnored private var embedSiteHost: String?

    /// Whether the app is asking the service if other sites may show the page.
    var isCheckingEmbed: Bool {
        if case .checking = controller.pendingEmbeds[blockId] { true } else { false }
    }

    /// The address that waits for the owner's answer: may the site show this service?
    var embedQuestion: EmbedAddress? {
        if case .question(let address) = controller.pendingEmbeds[blockId] { address } else { nil }
    }

    /// The service that the block shows now.
    var embedAddress: EmbedAddress? {
        try? EmbedAddress.parse(stringValue(for: "src"), siteHost: embedSiteHost).get()
    }

    var isEmbedAllowed: Bool { embedAddress.map { allowedEmbedHosts.contains($0.host) } ?? false }

    /// Whether the service said that other sites can't show this page.
    var isEmbedRefused: Bool { controller.refusedEmbedAddresses.contains(stringValue(for: "src")) }

    /// Whether this block is a link, whatever the site may show.
    var isEmbedLink: Bool { stringValue(for: "load") == Self.linkLoading }

    /// The value of `Embed.astro`'s `load` for a link in place of a frame. It is on the block, because
    /// the permission is for a whole service: another block can need it for an address that works.
    private static let linkLoading = "link"

    private func readEmbedPermissions() {
        guard let sourceDirectory, let config = try? WebsiteAnalyticsAsset.loadConfig(siteDirectory: sourceDirectory) else { return }
        allowedEmbedHosts = SiteConfigFile.frameHosts(in: config)
        let host = WebsiteAnalyticsAsset.bestHost(from: config, fallback: "")
        embedSiteHost = host.isEmpty ? nil : host
    }

    /// Reads the address field. A service that the site doesn't show yet becomes a question first, and
    /// the page doesn't change until the owner answers it. The newest text wins over one that the app
    /// still checks.
    func useEmbedText() async {
        guard embedQuestion == nil else { return }
        let text = embedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard controller.pendingEmbeds[blockId] != .checking(text) else { return }
        controller.pendingEmbeds[blockId] = nil
        embedProblem = nil
        guard text != stringValue(for: "src") else { return }
        guard !text.isEmpty else {
            await setEmbed(address: "", title: nil)
            return
        }
        readEmbedPermissions()
        switch EmbedAddress.parse(text, siteHost: embedSiteHost) {
        case .success(let address): await check(address, from: text)
        case .failure(let problem): embedProblem = Self.text(for: problem)
        }
    }

    /// Shows the service in a block that is a link now. The service can have changed its mind since.
    func showEmbed() async {
        guard embedQuestion == nil, !isCheckingEmbed, let address = embedAddress else { return }
        controller.refusedEmbedAddresses.remove(address.url.absoluteString)
        await check(address, from: address.url.absoluteString)
    }

    private func check(_ address: EmbedAddress, from text: String) async {
        controller.pendingEmbeds[blockId] = .checking(text)
        let answer = await embedCheck(address, siteHost: embedSiteHost)
        // The owner pasted something else meanwhile, or the block is gone.
        guard controller.pendingEmbeds[blockId] == .checking(text) else { return }
        controller.pendingEmbeds[blockId] = nil
        guard node != nil else { return }
        switch answer {
        case .refused:
            // A link works, and the inspector says where the right address is.
            controller.refusedEmbedAddresses.insert(address.url.absoluteString)
            await setEmbed(address: address.url.absoluteString, title: address.title, isLink: true)
        case .notRefused(let address):
            readEmbedPermissions()
            if allowedEmbedHosts.contains(address.host) {
                await setEmbed(address: address.url.absoluteString, title: address.title, isLink: false)
            } else {
                controller.pendingEmbeds[blockId] = .question(address)
            }
        }
    }

    /// The owner lets the site show the service.
    func allowEmbed(_ address: EmbedAddress) async {
        controller.pendingEmbeds[blockId] = nil
        guard updateEmbedPermission({ SiteConfigFile.allowFrameHost(address.host, in: $0) }) else { return }
        await setEmbed(address: address.url.absoluteString, title: address.title, isLink: false)
        await commitEmbedPermission()
    }

    /// The owner wants the address without the permission: visitors get a link.
    func linkEmbed(_ address: EmbedAddress) async {
        controller.pendingEmbeds[blockId] = nil
        await setEmbed(address: address.url.absoluteString, title: address.title, isLink: true)
    }

    /// The owner closed the question: the block stays as it was.
    func cancelEmbedQuestion() {
        controller.pendingEmbeds[blockId] = nil
        embedText = stringValue(for: "src")
    }

    /// Takes the permission of the block's service back, for the whole site.
    func stopAllowingEmbed() async {
        guard let host = embedAddress?.host else { return }
        guard updateEmbedPermission({ SiteConfigFile.disallowFrameHost(host, in: $0) }) else { return }
        await commitEmbedPermission()
    }

    private func updateEmbedPermission(_ change: (String) -> String) -> Bool {
        guard let sourceDirectory else { return false }
        do {
            try SiteConfigFile.update(in: sourceDirectory) { $0 = change($0) }
        } catch {
            log("couldn't save which services the site shows: \(error.localizedDescription)") // owner-error-text: not shown (Debug pane)
            embedProblem = String(localized: "Anglesite couldn't save this. Try again.")
            return false
        }
        readEmbedPermissions()
        return true
    }

    /// After the page edit, so that the two don't use the site's history at once.
    private func commitEmbedPermission() async {
        guard let sourceDirectory else { return }
        await SettingsCommitter.commitChanged(
            [WebsiteAnalyticsAsset.configRelativePath], in: sourceDirectory,
            message: "anglesite: update the services in frames", commit: controller.mediaCommit).value
    }

    /// The title from an embed code fills an empty one. The address goes last: a change of it makes the
    /// inspector start again with a new model, and a page that refuses frames never gets one.
    private func setEmbed(address: String, title: String?, isLink: Bool? = nil) async {
        if let title, stringValue(for: "title").isEmpty { await commit(name: "title", value: .string(title)) }
        if let isLink, isLink != isEmbedLink {
            await commit(name: "load", value: .string(isLink ? Self.linkLoading : "scroll"))
        }
        if address != stringValue(for: "src") { await commit(name: "src", value: .string(address)) }
        embedText = stringValue(for: "src")
    }

    static func text(for problem: EmbedAddress.Problem) -> String {
        switch problem {
        case .notAnAddress:
            String(localized: "This isn't an address or an embed code. Copy it again from the service.")
        case .notSecure:
            String(localized: "This address starts with http. Your site can only show one that starts with https.")
        case .scriptOnly:
            String(localized: "This code runs the service's own program on your page, so Anglesite didn't add it. Look for an embed code that starts with “iframe”, or paste the address.")
        case .ownSite:
            String(localized: "This is a page of your own site. Add a link to it instead.")
        }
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
    func chooseFile(
        at url: URL, for descriptor: WYSIWYGPropDescriptor, undoActionName: String = String(localized: "Choose File")
    ) async -> Bool {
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
            undoActionName: undoActionName)
        await controller.reconcileMedia()
        guard case .applied = result else {
            fileChoiceProblems[descriptor.name] = String(localized: "The file couldn't be added. Try again.")
            return false
        }
        fileChoiceProblems[descriptor.name] = nil
        await controller.commitMedia([path])
        return true
    }

    // MARK: - Captions

    /// The sheet in which the owner makes or corrects the captions of this Video Player.
    @ObservationIgnored private(set) lazy var captions = VideoCaptionsModel(inspector: self, siteDirectory: sourceDirectory)

    /// The site's own language tag.
    @ObservationIgnored private(set) lazy var siteLanguage =
        sourceDirectory.map { PageTranslationsEditor(sourceDirectory: $0).siteLanguage } ?? "en"

    /// The language of the block's captions, as a tag.
    var captionsLanguage: String {
        let own = stringValue(for: "captionsLanguage")
        return own.isEmpty ? siteLanguage : own
    }

    /// Sets a language, or goes back to the site's own with an empty tag.
    func setLanguage(_ tag: String, for name: String) {
        Task { await commit(name: name, value: tag.isEmpty ? .null : .string(tag)) }
    }

    /// Gives the block the captions file at `url`, and the language of the captions when the site's own is
    /// another one.
    ///
    /// - Parameter language: The language that the captions are in, as a tag. `nil` keeps what the block has.
    /// - Returns: Whether the block has the captions. If not, it is as before, and `fileChoiceProblems` says why.
    func setCaptions(fileAt url: URL, language: String?, undoActionName: String) async -> Bool {
        let name = "captionsLanguage"
        guard let descriptor = descriptors.first(where: { $0.fileKind == .captions }) else { return false }
        func primary(_ tag: String) -> Substring { tag.lowercased().prefix { $0 != "-" } }
        let before = node?.props[name] ?? .null
        let needed = language.map { primary($0) == primary(siteLanguage) ? PropValue.null : .string($0) } ?? before
        // The language first, so that Undo takes the captions back before it.
        if needed != before { await commit(name: name, value: needed) }
        let isSet = (node?.props[name] ?? .null) == needed
        if isSet, await chooseFile(at: url, for: descriptor, undoActionName: undoActionName) { return true }
        if !isSet { fileChoiceProblems[descriptor.name] = String(localized: "The file couldn't be added. Try again.") }
        if (node?.props[name] ?? .null) != before { await commit(name: name, value: before) }
        return false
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
            await LogCenter.shared.append(source: Self.logSource, level: .warn, text: text)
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
