import Foundation

/// The block editor engine's owner-facing text, translated (#2408). The engine
/// (`JS/wysiwyg-engine/src/strings.ts`) keeps each string's English text as a default under a
/// stable key; `WYSIWYGCanvasController.mountScript` sends this table into the engine's `mount()`,
/// so the engine shows the String Catalog's translation instead.
///
/// Keep the keys and the English text the same as `DEFAULT_STRINGS` in `strings.ts`:
/// `JS/wysiwyg-engine/test/strings.test.ts` reads this file and fails on any difference.
///
/// Most entries use their English text as the catalog key, so the catalog's owner-vocabulary lint
/// reads them. A word that other screens already use with another meaning (`Apply`)
/// gets its own `wysiwyg.` key with a `defaultValue:`, because a catalog key has one
/// translation, and those words need different translations here.
enum WYSIWYGEngineStrings {
    static var table: [String: String] {
        [
            "imageDrop.hint.replaceOrAdd": String(localized: "Drop onto a highlighted image to replace it, or anywhere else to add it to the page", comment: "Block editor: hint while the owner drags an image file over a page that has images."),
            "imageDrop.hint.add": String(localized: "Drop anywhere to add this image to the page", comment: "Block editor: hint while the owner drags an image file over a page with no images."),
            "imageDrop.busy": String(localized: "Already replacing this image — wait for it to finish", comment: "Block editor notice: a second image was dropped on an image that is still being replaced."),
            "imageDrop.unreadable": String(localized: "Couldn't read the dropped file", comment: "Block editor notice: the dropped file could not be opened."),
            "imageDrop.notImage": String(localized: "Choose an image file to replace this image", comment: "Block editor notice: the file dropped on an image is not an image."),
            "imageDrop.timedOut": String(localized: "Image edit timed out", comment: "Block editor notice: replacing an image took too long, and the old image is back."),
            "imageDrop.failed": String(localized: "Image edit failed", comment: "Block editor notice: replacing an image failed, and the old image is back."),
            "handle.hint": String(localized: "Drag to move, or click for more", comment: "Block editor: tooltip of the small handle beside the selected part of the page. A click opens a menu."),
            "keyboard.lockedText": String(localized: "This text includes a button or a value that fills in by itself, so it can't be edited here.", comment: "Block editor notice, also read by VoiceOver: the owner pressed Return on text that also holds a part the editor can't keep, such as a button or a value the site fills in."),
            "typing.reloaded": String(localized: "Something went wrong with that change, so the page was loaded again. Check the last thing you typed.", comment: "Block editor notice, also read by VoiceOver: a new paragraph, or two joined paragraphs, maybe didn't reach the site's files, and the page shows its saved version again."),
            "paste.pictures": String(localized: "Pictures can't be pasted with text. To add one, drag its file onto the page.", comment: "Block editor notice, also read by VoiceOver: the owner pasted something with pictures in it. Its text is on the page now."),
            "paste.media": String(localized: "Videos and players weren't pasted.", comment: "Block editor notice, also read by VoiceOver: the owner pasted something with a video, a sound or a map in it. Its text is on the page now."),
            "paste.tables": String(localized: "The table was pasted as lines of text.", comment: "Block editor notice, also read by VoiceOver: the owner pasted a table, and each of its rows is a line of text now."),
            "rewrite.formula": String(localized: "A rewrite can't keep a formula. Select the words before or after it.", comment: "Block editor notice under the rewrite buttons: the owner asked for a rewrite of text with a math formula in it."),
            "qualityGate.category.contrast": String(localized: "Contrast", comment: "Block editor, page-quality check category: text that is hard to read against its background."),
            "qualityGate.category.altText": String(localized: "Alt text", comment: "Block editor, page-quality check category: an image with no description for people who can't see it."),
            "qualityGate.category.headingOrder": String(localized: "Heading order", comment: "Block editor, page-quality check category: headings that skip a level."),
            "qualityGate.category.linkIntegrity": String(localized: "Broken link", comment: "Block editor, page-quality check category: a link that goes nowhere."),
            "qualityGate.category.imageWeight": String(localized: "Image size", comment: "Block editor, page-quality check category: an image file that is too large and slows the page."),
            "qualityGate.chipLabel": String(localized: "{category} issue: {message}", comment: "VoiceOver label for a page-quality check. Keep {category} and {message} exactly as written; they are replaced at run time with the category name and the problem."),
            "qualityGate.apply": String(localized: "wysiwyg.qualityGate.apply", defaultValue: "Apply", comment: "Block editor button: apply the suggested fix for a page-quality problem."),
            "qualityGate.applyLabel.contrast": String(localized: "Apply fix for contrast issue", comment: "VoiceOver label for the button that fixes text that is hard to read."),
            "qualityGate.applyLabel.altText": String(localized: "Apply fix for alt text issue", comment: "VoiceOver label for the button that fixes an image with no description."),
            "qualityGate.applyLabel.headingOrder": String(localized: "Apply fix for heading order issue", comment: "VoiceOver label for the button that fixes headings that skip a level."),
            "qualityGate.applyLabel.linkIntegrity": String(localized: "Apply fix for broken link issue", comment: "VoiceOver label for the button that fixes a link that goes nowhere."),
            "qualityGate.applyLabel.imageWeight": String(localized: "Apply fix for image size issue", comment: "VoiceOver label for the button that fixes an image file that is too large."),
        ]
    }
}
