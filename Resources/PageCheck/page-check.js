// Runs axe-core on the page that the app's offscreen web view shows, and gives back only what the
// audit needs. `PageCheckWebView` injects this after axe.min.js, in a content world of its own, so a
// page can't see or change either of them.

// What the dev server adds to a page. It isn't on the published site.
const PREVIEW_ONLY = ["astro-dev-toolbar", "vite-error-overlay"];

const WCAG_TAGS = ["wcag2a", "wcag2aa", "wcag21a", "wcag21aa", "wcag22aa"];

/** The most elements reported for one rule on one page. */
const MAX_ELEMENTS = 20;

/** Ends each entrance animation: the web view is in no window, so time stands still in it, and axe
 *  ignores text that is still transparent. */
function finishAnimations() {
  for (const animation of document.getAnimations?.() ?? []) {
    try {
      animation.finish();
    } catch {
      // An endless animation can't be finished.
    }
  }
}

/** The contrast that axe measured, when it is what failed. */
function contrast(node) {
  const data = [...node.any, ...node.all].find(({ id }) => id === "color-contrast")?.data;
  if (!data?.contrastRatio) return {};
  return { ratio: data.contrastRatio, needed: Number.parseFloat(data.expectedContrastRatio) };
}

/**
 * @param {boolean} contrastOnly Check only the colors, for the second look in dark mode.
 * @returns {Promise<string>} JSON for `PageCheck.Report`.
 */
window.__anglesitePageCheck = async (contrastOnly) => {
  finishAnimations();
  const { violations } = await window.axe.run(
    { exclude: PREVIEW_ONLY.map((selector) => [selector]) },
    {
      runOnly: contrastOnly ? { type: "rule", values: ["color-contrast"] } : { type: "tag", values: WCAG_TAGS },
      // Off in axe-core unless asked for, though it has a WCAG 2.2 AA tag.
      rules: contrastOnly ? {} : { "target-size": { enabled: true } },
      resultTypes: ["violations"],
      // A video or a map from another site isn't the owner's to change. axe still checks the frame's name.
      iframes: false,
    },
  );
  return JSON.stringify({
    isDark: matchMedia("(prefers-color-scheme: dark)").matches,
    problems: violations.flatMap(({ id, impact, help, nodes }) =>
      nodes.slice(0, MAX_ELEMENTS).map((node) => ({
        rule: id,
        impact: node.impact ?? impact ?? "minor",
        help,
        // More than one part only inside a frame or a shadow root, which a selector can't reach.
        selector: node.target.length === 1 && typeof node.target[0] === "string" ? node.target[0] : null,
        ...contrast(node),
      })),
    ),
  });
};
