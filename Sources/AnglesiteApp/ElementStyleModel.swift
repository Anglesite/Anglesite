import Foundation
import Observation
import WebKit
import AnglesiteBridgeCore
import AnglesiteCore

/// What the Style tab shows and changes for one element of a page: the style that only this element has.
@MainActor
@Observable
final class ElementStyleModel {
    let blockId: BlockId
    /// When the shown style applies.
    var condition: StyleCondition = .always
    /// Whether the element can have a style of its own. `nil` until the page's source says.
    private(set) var canStyle: Bool?
    /// What CSS says about each property.
    @ObservationIgnored var catalog = ComponentEditorModel.bundledCSSProperties

    @ObservationIgnored private let controller: WYSIWYGCanvasController
    @ObservationIgnored private let sourceDirectory: URL?
    @ObservationIgnored private let register: @MainActor ([AssistantEditSnapshot.FileChange]) -> Void
    /// The last change, for the next one to wait for: each needs the page as the one before left it.
    @ObservationIgnored private var lastChange: Task<Bool, Never>?
    private var page: ComponentModel?

    /// - Parameter register: Makes what a change wrote one undo step.
    init(
        controller: WYSIWYGCanvasController, blockId: BlockId, sourceDirectory: URL?,
        register: @escaping @MainActor ([AssistantEditSnapshot.FileChange]) -> Void
    ) {
        self.controller = controller
        self.blockId = blockId
        self.sourceDirectory = sourceDirectory
        self.register = register
    }

    /// Changes with each change of the page.
    var pageVersion: String { controller.model.version }
    /// The page's file in the site.
    var pagePath: String { controller.model.path }
    /// The class that only this element has, once it has a style.
    var marker: String? { controller.model.ownStyleClass(of: blockId) }
    /// The page's web view, which says what CSS its browser has.
    var webView: WKWebView? { controller.webView }

    /// Where the values of the element come from.
    var cascade: StyleCascade? {
        guard let catalog, let report = controller.matchedStyles else { return nil }
        return StyleCascade(report: report, catalog: catalog)
    }

    /// What the element's own style sets. `nil` until the page's source is there.
    var sections: StyleSections? {
        guard let catalog, let page else { return nil }
        let style = PageElementStyle(marker: marker, page: page, condition: condition)
        return StyleSections(
            catalog: catalog, declarations: style.declarations,
            reported: controller.matchedStyles?.rules.filter(style.owns) ?? [], cascade: cascade)
    }

    /// Reads the page again. Call it at the start and when ``pageVersion`` changes.
    func load() async {
        controller.watchStyles(of: blockId)
        canStyle = await controller.canStyle(blockId: blockId)
        if let page = await controller.stylesOfPage() { self.page = page }
    }

    /// Ends the reports that ``load()`` started.
    func stop() {
        controller.stopWatchingStyles(of: blockId)
    }

    func set(_ property: String, to value: String) async -> Bool {
        let condition = condition
        return await change { [controller, blockId] in
            await controller.submitStyle(blockId: blockId, property: property, value: value, when: condition)
        }
    }

    func remove(_ property: String) async -> Bool {
        let condition = condition
        return await change { [controller, blockId] in
            await controller.removeStyle(blockId: blockId, property: property, when: condition)
        }
    }

    func preview(_ property: String, _ value: String?) {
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
        let task = Task { [apply] in
            _ = await previous?.value
            return await apply("")
        }
        lastChange = task
        return await task.value
    }
}
