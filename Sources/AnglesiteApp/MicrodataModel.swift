import AnglesiteCore
import Foundation
import Observation

/// The microdata of the element that is selected on the page, for the Microdata section of the inspector.
///
/// Each change goes to the page at once, as one undo step, like the other fields of the inspector.
@MainActor
@Observable
final class MicrodataModel {
    /// Whether the selection can have microdata.
    enum Availability: Equatable {
        case element
        /// A block of the site makes its own HTML, and it decides what it does with an attribute.
        case block
        /// Words that have no element of their own.
        case words
    }

    /// An element of the page that an item can refer to.
    struct ElementWithID: Identifiable, Equatable {
        let id: String
        let tag: String
    }

    @ObservationIgnored private let controller: WYSIWYGCanvasController
    @ObservationIgnored private let blockId: BlockId

    /// The attributes that only the page's own code can change. `nil` until the page's source is read.
    private(set) var locked: Set<MicrodataAttribute>?
    /// Whether the source of the element couldn't be read.
    private(set) var isUnreadable = false
    /// Why the last change didn't land, in owner terms.
    private(set) var failure: String?
    /// What the page says when the browser shows it.
    private var facts = PageFacts()
    @ObservationIgnored private let readFacts: () async -> PageFacts

    /// - Parameter readFacts: Reads the page. `nil` reads the one in the canvas.
    init(controller: WYSIWYGCanvasController, blockId: BlockId, readFacts: (() async -> PageFacts)? = nil) {
        self.controller = controller
        self.blockId = blockId
        self.readFacts = readFacts ?? { [weak controller] in await controller?.readPageFacts() ?? PageFacts() }
    }

    private var node: BlockNode? { controller.model.blocks[blockId] }

    /// Changes with each edit of the page, so that the section reads the page's source again.
    var pageVersion: String { controller.model.version }

    var availability: Availability {
        guard let node, let first = node.componentName.first else { return .words }
        return node.manifestName == nil && first.isLowercase ? .element : .block
    }

    var microdata: Microdata { node.map(Microdata.init(of:)) ?? Microdata() }

    /// The items that the element belongs to.
    var items: [BlockId] { controller.model.microdataItems(holding: blockId) }

    /// What the items that the element belongs to are.
    var itemTypes: [String] { items.flatMap { types(of: $0) } }

    var value: MicrodataValue? { facts.value(of: blockId, on: controller.model) }
    var problems: [MicrodataProblem] { controller.model.microdataProblems(of: blockId, value: value) }
    /// Where the page's JSON-LD says something else. Empty when the page already says the same about this item,
    /// and `nil` when it says nothing about it.
    var differences: [PageFacts.Difference]? { facts.differences(for: blockId, on: controller.model) }
    var isRepeated: Bool { controller.model.isRepeated(blockId) }

    /// The names of the properties that the item has on the page, each one once.
    var ownProperties: [String] {
        var seen: Set<String> = []
        return controller.model.microdataProperties(ofItem: blockId).flatMap { Microdata(of: $0).properties }
            .filter { seen.insert($0).inserted }
    }

    /// The properties that fit the items that the element belongs to.
    var suggestedProperties: [String] { SchemaVocabulary.properties(of: itemTypes).map(\.name) }

    func types(of item: BlockId) -> [String] { controller.model.blocks[item].map { Microdata(of: $0).types } ?? [] }

    func select(_ item: BlockId) { controller.select(item) }

    /// The elements of the page that have an ID.
    var elementsWithID: [ElementWithID] {
        controller.model.orderedBlocks.compactMap { block in
            guard block.id != blockId, case .string(let id)? = block.props["id"], !id.isEmpty,
                  !id.contains(where: \.isWhitespace) else { return nil }
            return ElementWithID(id: id, tag: block.componentName)
        }
    }

    /// Whether the owner can change all of `attributes` now.
    func canChange(_ attributes: Set<MicrodataAttribute>) -> Bool { locked.map { $0.isDisjoint(with: attributes) } ?? false }

    /// Reads what the page says, and which attributes its own code sets. Until then no control is on.
    func readSource() async {
        guard availability == .element else { return }
        let read = await controller.lockedMicrodata(of: blockId)
        guard !Task.isCancelled else { return }
        locked = read
        isUnreadable = read == nil
        let facts = await readFacts()
        guard !Task.isCancelled else { return }
        self.facts = facts
    }

    // MARK: - Changes

    /// Makes the element an item of the type at the address `type`, an item with no type for `""`, or no
    /// item for `nil`.
    func setType(_ type: String?) async {
        await change {
            $0.isItem = type != nil
            $0.types = [type ?? ""].filter { !$0.isEmpty }
        }
    }

    func setProperty(_ name: String, isOn: Bool) async {
        await change { microdata in
            microdata.properties.removeAll { $0 == name }
            if isOn { microdata.properties.append(name) }
        }
    }

    func removeProperties() async { await change { $0.properties = [] } }

    func setID(_ id: String) async {
        let id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id.isEmpty || BlockModel.isWholeAddress(id) else {
            failure = String(localized: "This isn't a complete address. It starts with https:// or, for a book, urn:isbn:")
            return
        }
        await change { $0.id = id.isEmpty ? nil : id }
    }

    func setReference(_ id: String, isOn: Bool) async {
        await change { microdata in
            microdata.references.removeAll { $0 == id }
            if isOn { microdata.references.append(id) }
        }
    }

    /// Takes away what only an item can have, from an element that isn't one.
    func removeItemParts() async { await change { $0.isItem = false } }

    private func change(_ edit: (inout Microdata) -> Void) async {
        var wanted = microdata
        edit(&wanted)
        failure = await controller.setMicrodata(wanted, of: blockId)
            ? nil : String(localized: "This couldn't be changed. Try again.")
    }
}
