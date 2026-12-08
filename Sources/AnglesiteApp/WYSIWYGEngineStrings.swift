import Foundation

/// The block editor engine's owner-facing text, translated (#2408). The engine
/// (`JS/wysiwyg-engine/src/strings.ts`) keeps each string's English text as a default under a
/// stable key; `WYSIWYGCanvasController.mountScript` sends this table into the engine's `mount()`,
/// so the engine shows the String Catalog's translation instead.
///
/// Keep the keys and the English text the same as `DEFAULT_STRINGS` in `strings.ts`:
/// `JS/wysiwyg-engine/test/strings.test.ts` reads this file and fails on any difference.
/// `{category}` and `{message}` are placeholders the engine fills in; a translation keeps them.
enum WYSIWYGEngineStrings {
    static var table: [String: String] {
        [
            "imageDrop.hint.replaceOrAdd": String(localized: "Drop onto a highlighted image to replace it, or anywhere else to add it to the page"),
            "imageDrop.hint.add": String(localized: "Drop anywhere to add this image to the page"),
            "imageDrop.busy": String(localized: "Already replacing this image — wait for it to finish"),
            "imageDrop.unreadable": String(localized: "Couldn't read the dropped file"),
            "imageDrop.notImage": String(localized: "Choose an image file to replace this image"),
            "imageDrop.timedOut": String(localized: "Image edit timed out"),
            "imageDrop.failed": String(localized: "Image edit failed"),
            "selectionToolbar.rewriting": String(localized: "Rewriting…"),
            "selectionToolbar.accept": String(localized: "Accept"),
            "selectionToolbar.discard": String(localized: "Discard"),
            "qualityGate.category.contrast": String(localized: "Contrast"),
            "qualityGate.category.altText": String(localized: "Alt text"),
            "qualityGate.category.headingOrder": String(localized: "Heading order"),
            "qualityGate.category.linkIntegrity": String(localized: "Broken link"),
            "qualityGate.category.imageWeight": String(localized: "Image size"),
            "qualityGate.chipLabel": String(localized: "{category} issue: {message}"),
            "qualityGate.apply": String(localized: "Apply"),
            "qualityGate.applyLabel.contrast": String(localized: "Apply fix for contrast issue"),
            "qualityGate.applyLabel.altText": String(localized: "Apply fix for alt text issue"),
            "qualityGate.applyLabel.headingOrder": String(localized: "Apply fix for heading order issue"),
            "qualityGate.applyLabel.linkIntegrity": String(localized: "Apply fix for broken link issue"),
            "qualityGate.applyLabel.imageWeight": String(localized: "Apply fix for image size issue"),
        ]
    }
}
