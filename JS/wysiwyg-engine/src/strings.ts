/**
 * The engine's owner-facing text (#2408). Each string has a stable key and its English text as
 * the default. The Mac app sends its translations for these keys into `mount()`
 * (`WYSIWYGEngineStrings.swift`, built with `String(localized:)`, so they live in the app's
 * String Catalog); {@link setStrings} installs them, and {@link t} reads them, falling back to
 * the English default for a key the host didn't send.
 *
 * `{name}` in a string is a placeholder that {@link t} fills in. A translation keeps it as is.
 *
 * Add a string here and in `WYSIWYGEngineStrings.swift` together, with the same English text:
 * `test/strings.test.ts` fails on any difference.
 */
export const DEFAULT_STRINGS = {
  "imageDrop.hint.replaceOrAdd": "Drop onto a highlighted image to replace it, or anywhere else to add it to the page",
  "imageDrop.hint.add": "Drop anywhere to add this image to the page",
  "imageDrop.busy": "Already replacing this image — wait for it to finish",
  "imageDrop.unreadable": "Couldn't read the dropped file",
  "imageDrop.notImage": "Choose an image file to replace this image",
  "imageDrop.timedOut": "Image edit timed out",
  "imageDrop.failed": "Image edit failed",
  "handle.hint": "Drag to move, or click for more",
  "keyboard.lockedText": "This text includes a button or a value that fills in by itself, so it can't be edited here.",
  "typing.reloaded": "Something went wrong with that change, so the page was loaded again. Check the last thing you typed.",
  "paste.pictures": "Pictures can't be pasted with text. To add one, drag its file onto the page.",
  "paste.media": "Videos and players weren't pasted.",
  "paste.tables": "The table was pasted as lines of text.",
  "rewrite.formula": "A rewrite can't keep a formula. Select the words before or after it.",
  "qualityGate.category.contrast": "Contrast",
  "qualityGate.category.altText": "Alt text",
  "qualityGate.category.headingOrder": "Heading order",
  "qualityGate.category.linkIntegrity": "Broken link",
  "qualityGate.category.imageWeight": "Image size",
  "qualityGate.chipLabel": "{category} issue: {message}",
  "qualityGate.apply": "Apply",
  "qualityGate.applyLabel.contrast": "Apply fix for contrast issue",
  "qualityGate.applyLabel.altText": "Apply fix for alt text issue",
  "qualityGate.applyLabel.headingOrder": "Apply fix for heading order issue",
  "qualityGate.applyLabel.linkIntegrity": "Apply fix for broken link issue",
  "qualityGate.applyLabel.imageWeight": "Apply fix for image size issue",
} as const;

export type StringKey = keyof typeof DEFAULT_STRINGS;

let table: Partial<Record<string, string>> = {};

/** Installs the host's translations. Unknown keys are ignored; missing ones use the default. */
export function setStrings(strings: Record<string, string> | undefined | null): void {
  table = { ...strings };
}

/** The text for `key`, with each `{name}` in it replaced by `vars[name]`. */
export function t(key: StringKey, vars: Record<string, string> = {}): string {
  const text = table[key] || DEFAULT_STRINGS[key];
  return text.replace(/\{([A-Za-z]+)\}/g, (whole, name: string) => vars[name] ?? whole);
}
