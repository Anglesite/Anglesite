// Shapes `PreviewAnnotationProvider`'s stored annotations into `[AppEntityUIElement]` for
// `WKWebView.appEntityUIElementProvider` (macOS: B.4 / #148; iOS: #1386). `AppEntityUIElement`/
// `AppEntityUIElementsContext` come from the `_AppIntents_AppKit` / `_AppIntents_UIKit`
// cross-import overlays, which auto-load when both `AppIntents` and the platform UI framework
// are imported explicitly in the consuming file. One shared file (rather than two near-
// duplicates) means the macOS-only Swift Testing suite (`PreviewAnnotationProviderTests`)
// exercises the exact code iOS ships too, instead of each platform's copy drifting unchecked.
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif
import AppIntents
import CoreGraphics
import Foundation

extension PreviewAnnotationProvider {
    /// Shape annotations into `[AppEntityUIElement]` for `NSView`/`WKWebView`'s
    /// `appEntityUIElementProvider` (B.4 / #148). The system asks for either
    /// `.visible(rect:)` — return everything whose stored rect intersects `rect` — or
    /// `.selected`, the element that the owner selected in the block editor. With nothing selected,
    /// `.selected` yields `[]`.
    public func uiElements(for context: AppEntityUIElementsContext) -> [AppEntityUIElement] {
        uiElements(forRequests: context.requests)
    }

    /// Inner helper taking the raw request set so tests can drive it directly —
    /// `AppEntityUIElementsContext` has no public initializer.
    public func uiElements(
        forRequests requests: Set<AppEntityUIElementsContext.ElementsRequest>
    ) -> [AppEntityUIElement] {
        var out: [AppEntityUIElement] = []
        var wantsSelected = false
        for request in requests {
            switch request {
            case .visible(let rect):
                for (annoRect, entity) in annotations() where annoRect.intersects(rect) {
                    // The selected element goes in once, below.
                    if let selected, (entity as? ElementEntity)?.id == selected.entity.id { continue }
                    out.append(makeUIElement(entity: entity, bounds: annoRect))
                }
                if let selected, selected.rect.intersects(rect) { wantsSelected = true }
            case .selected:
                wantsSelected = true
            @unknown default:
                continue
            }
        }
        if wantsSelected, let selected {
            out.insert(
                AppEntityUIElement(selected.entity, bounds: selected.rect, state: .init(isSelected: true)), at: 0)
        }
        return out
    }

    /// Existential-opening helper. `AppEntityUIElement.init<E: AppEntity>(_ entity:, bounds:)` is
    /// generic over a concrete entity type; each of the four concrete types we map to gets a
    /// dedicated branch so the compiler can specialize. The trailing fallback exists only to
    /// satisfy the type checker — the four cases above are exhaustive given `resolve`'s rules.
    /// If a fifth entity type is ever returned by `resolve` without updating this switch, the
    /// `assertionFailure` makes the regression loud in debug builds; release builds fall through
    /// to the placeholder so production keeps working.
    private func makeUIElement(entity: any AppEntity, bounds: CGRect) -> AppEntityUIElement {
        if let e = entity as? PageEntity { return AppEntityUIElement(e, bounds: bounds) }
        if let e = entity as? PostEntity { return AppEntityUIElement(e, bounds: bounds) }
        if let e = entity as? ImageEntity { return AppEntityUIElement(e, bounds: bounds) }
        if let e = entity as? ElementEntity { return AppEntityUIElement(e, bounds: bounds) }
        assertionFailure("makeUIElement: unhandled entity type \(type(of: entity)) — extend the switch in PreviewAnnotationProvider")
        let placeholder = ElementEntity(
            id: "unknown", displayName: "unknown", siteID: siteID,
            selector: "{}", pagePath: "/"
        )
        return AppEntityUIElement(placeholder, bounds: bounds)
    }
}
