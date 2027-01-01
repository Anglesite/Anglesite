import Foundation

/// Alt-text quality — hand-ported from `Resources/Template/scripts/a11y-validate.ts`'s
/// `validateImageAlt` (design doc §2: no cross-language sharing bridge exists, and the logic is
/// small enough that porting is cheaper than building one). The TS version parses raw HTML with
/// regexes; this version walks the typed `BlockModel` instead — simpler, not harder, since no HTML
/// parsing is needed. Kept independent from this point: a change to one does not automatically
/// apply to the other.
public enum AltTextGate {
    /// A picture of a block, and what the page's source says it shows.
    private struct Picture {
        /// `nil` while nobody has said anything about the picture.
        let words: String?
        /// Whether an empty description says "this is decoration". The template's own blocks treat an
        /// empty one as not written, because their pictures are there to be seen.
        let canBeDecoration: Bool
    }

    /// The blocks with a `src` that is not a picture.
    private static let otherSources: Set<String> = [
        "AudioPlayer", "VideoPlayer", "Embed", "audio", "embed", "iframe", "input", "script", "source", "track", "video",
    ]

    /// The picture in `node`, if it has one. Blocks with a `src` prop count whatever their name is: an
    /// Astro `<Image>` component, an `<img>`, or a custom element. A card has its picture in
    /// `image` or `imageSrc`, beside the card's words.
    private static func picture(in node: BlockNode, context: GateContext) -> Picture? {
        func text(_ name: String) -> String? {
            guard case .string(let value)? = node.props[name] else { return nil }
            return value
        }
        if ["Card", "TiltCard"].contains(node.componentName) {
            guard let source = text("image") ?? text("imageSrc"), !source.isEmpty,
                  context.cardsWithImageDescription.contains(node.componentName) else { return nil }
            return Picture(words: text("imageAlt"), canBeDecoration: false)
        }
        guard let source = text("src"), !otherSources.contains(node.componentName) else { return nil }
        // A new block of the gallery has no file yet, so there is nothing to describe.
        if node.componentName == "GalleryImage" { return source.isEmpty ? nil : Picture(words: text("alt"), canBeDecoration: false) }
        return Picture(words: text("alt"), canBeDecoration: true)
    }

    private static let placeholderPatterns: Set<String> = [
        "image", "photo", "picture", "img", "untitled", "placeholder", "screenshot", "banner", "hero",
    ]

    public static func analyze(model: BlockModel, context: GateContext) throws -> [Finding] {
        var findings: [Finding] = []
        for node in model.orderedBlocks {
            guard let picture = picture(in: node, context: context) else { continue }
            let trimmed = picture.words?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let alt = picture.words, picture.canBeDecoration || !trimmed.isEmpty else {
                findings.append(Finding(
                    blockId: node.id, category: .altText, severity: .warning,
                    message: "This image has no alt text — screen reader visitors won't know what it shows."))
                continue
            }
            if trimmed.isEmpty { continue } // intentionally decorative, matches a11y-validate.ts
            if placeholderPatterns.contains(trimmed.lowercased()) {
                findings.append(Finding(
                    blockId: node.id, category: .altText, severity: .advisory,
                    message: "The alt text \"\(alt)\" is a placeholder — describe what the image actually shows."))
            }
        }
        return findings
    }
}
