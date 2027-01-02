import AnglesiteCore
import Foundation
import Observation

/// What the Style tab shows and changes for one element of a page: the style that only this element has.
@MainActor
@Observable
public final class ElementStyleModel {
    /// The selected block.
    public let blockId: BlockId
    /// When the shown style applies.
    public var condition: StyleCondition = .always
    /// Whether the element can have a style of its own. `nil` until the page's source says.
    public private(set) var canStyle: Bool?
    /// What the page's browser has of CSS.
    public private(set) var support = StyleSupport()
    /// What CSS says about each property. `nil` when the app has no list of them.
    @ObservationIgnored public var catalog: CSSPropertyCatalog?

    @ObservationIgnored private let controller: WYSIWYGCanvasController
    @ObservationIgnored private let sourceDirectory: URL?
    @ObservationIgnored private let register: @MainActor ([AssistantEditSnapshot.FileChange]) -> Void
    /// The last change, for the next one to wait for: each needs the page as the one before left it.
    @ObservationIgnored private var lastChange: Task<Bool, Never>?
    private var page: ComponentModel?

    /// - Parameters:
    ///   - controller: The editor of the page.
    ///   - blockId: The selected block.
    ///   - sourceDirectory: The folder with the site's source. Without one, a change is no undo step.
    ///   - register: Makes what a change wrote one undo step.
    public init(
        controller: WYSIWYGCanvasController, blockId: BlockId, sourceDirectory: URL?,
        register: @escaping @MainActor ([AssistantEditSnapshot.FileChange]) -> Void
    ) {
        self.controller = controller
        self.blockId = blockId
        self.sourceDirectory = sourceDirectory
        self.register = register
        catalog = controller.shell.cssProperties
    }

    /// Changes with each change of the page.
    public var pageVersion: String { controller.model.version }
    /// The page's file in the site.
    public var pagePath: String { controller.model.path }
    /// The class that only this element has, once it has a style.
    public var marker: String? { controller.model.ownStyleClass(of: blockId) }

    /// Where the values of the element come from.
    public var cascade: StyleCascade? {
        guard let catalog, let report = controller.matchedStyles else { return nil }
        return StyleCascade(report: report, catalog: catalog)
    }

    /// What the element's own style sets. `nil` until the page's source is there.
    public var sections: StyleSections? {
        guard let catalog, let page else { return nil }
        let style = PageElementStyle(marker: marker, page: page, condition: condition)
        return StyleSections(
            catalog: catalog, declarations: style.declarations,
            reported: controller.matchedStyles?.rules.filter(style.owns) ?? [], cascade: cascade)
    }

    /// Reads the page again. Call it at the start and when ``pageVersion`` changes.
    public func load() async {
        controller.watchStyles(of: blockId)
        // No answer can mean that the page changes now. Until the next load, both stay as they are.
        canStyle = await controller.canStyle(blockId: blockId) ?? canStyle ?? false
        if let page = await controller.stylesOfPage() { self.page = page }
    }

    /// Ends the reports that ``load()`` started.
    public func stop() {
        controller.stopWatchingStyles(of: blockId)
    }

    /// Asks the page's browser what it has of CSS. It is the same for each element.
    public func loadSupport() async {
        guard let catalog, let found = await controller.page?.styleSupport(for: catalog) else { return }
        support = found
    }

    /// Gives a property a value.
    ///
    /// - Parameters:
    ///   - property: The name of the property.
    ///   - value: The value, as CSS has it.
    ///   - condition: When the element has it. Without one, in ``condition``.
    /// - Returns: `false` when CSS does not accept the value, or when the page did not change.
    public func set(_ property: String, to value: String, when condition: StyleCondition? = nil) async -> Bool {
        let condition = condition ?? self.condition
        if let page = controller.page, await !page.acceptsStyle(property, value) { return false }
        return await change { [controller, blockId] in
            await controller.submitStyle(blockId: blockId, property: property, value: value, when: condition)
        }
    }

    /// Takes a property out of the element's style in ``condition``.
    public func remove(_ property: String) async -> Bool {
        let condition = condition
        return await change { [controller, blockId] in
            await controller.removeStyle(blockId: blockId, property: property, when: condition)
        }
    }

    /// Shows a value without writing it. `nil` takes it away again.
    public func preview(_ property: String, _ value: String?) {
        // The preview can't be in a condition, so it would show a change that the page does not have now.
        guard condition == .always else { return }
        controller.previewStyle(property, value, on: blockId)
    }

    /// Makes one change after the last one, and then one undo step of it.
    private func change(_ submit: @escaping @MainActor @Sendable () async -> Bool) async -> Bool {
        let register = register
        var apply: @Sendable (String) async -> Bool = { _ in await submit() }
        if let sourceDirectory {
            apply = AssistantEditSnapshot.wrap(
                apply, relativePaths: [pagePath], sourceDirectory: sourceDirectory, register: { await register($0) })
        }
        let previous = lastChange
        let running = controller.runningChanges
        running.begin()
        let task = Task { [apply] in
            defer { running.end() }
            _ = await previous?.value
            return await apply("")
        }
        lastChange = task
        return await task.value
    }
}
