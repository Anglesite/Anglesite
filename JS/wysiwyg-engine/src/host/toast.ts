export const TOAST_CLASS = "anglesite-toast";
export const ANNOUNCER_ATTR = "data-anglesite-announcer";

/**
 * The page's one polite live region, for VoiceOver (#2404 review). A toast is a plain `<div>`,
 * which VoiceOver never reads on its own, and a live region only speaks reliably when it was
 * already in the page before its text changed, so this one stays in the page: `mount()` creates
 * it before any toast can show, and each toast puts its text into it. Visually hidden, not
 * `display: none`, which would hide it from VoiceOver too.
 */
export function ensureAnnouncer(doc: Document = document): HTMLElement {
  const existing = doc.querySelector(`[${ANNOUNCER_ATTR}]`) as HTMLElement | null;
  if (existing) return existing;
  const region = doc.createElement("div");
  region.setAttribute(ANNOUNCER_ATTR, "");
  region.setAttribute("role", "status");
  region.setAttribute("aria-live", "polite");
  region.setAttribute("aria-atomic", "true");
  region.style.cssText =
    "position:fixed;width:1px;height:1px;margin:-1px;padding:0;overflow:hidden;clip:rect(0 0 0 0);white-space:nowrap;border:0;";
  doc.body.appendChild(region);
  return region;
}

/** Says `text` through the live region. The same text twice in a row is still spoken: the region
 *  is cleared first. */
function announce(text: string): void {
  const region = ensureAnnouncer();
  region.textContent = "";
  region.textContent = text;
}

/**
 * Mount a small bottom-right toast with the given text. Auto-dismisses after
 * `durationMs` (default 4000). Stacks: subsequent toasts appear above earlier
 * ones until they self-remove.
 */
export function showToast(text: string, durationMs = 4000): void {
  ensureStyles();
  announce(text);
  const el = document.createElement("div");
  el.className = TOAST_CLASS;
  // VoiceOver hears the text through the live region above; reading the toast too would say it twice.
  el.setAttribute("aria-hidden", "true");
  el.textContent = text;
  const existing = document.querySelectorAll(`.${TOAST_CLASS}`).length;
  el.style.bottom = `${16 + existing * 56}px`;
  document.body.appendChild(el);

  setTimeout(() => {
    el.remove();
  }, durationMs);
}

let stylesInstalled = false;
function ensureStyles(): void {
  if (stylesInstalled) return;
  stylesInstalled = true;
  const style = document.createElement("style");
  style.setAttribute("data-anglesite-toast", "");
  style.textContent = `
.${TOAST_CLASS} {
  position: fixed;
  right: 16px;
  bottom: 16px;
  max-width: 360px;
  padding: 10px 14px;
  background: rgba(20, 20, 24, 0.92);
  color: #fff;
  font: 13px/1.4 -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;
  border-radius: 8px;
  box-shadow: 0 4px 12px rgba(0, 0, 0, 0.25);
  z-index: 2147483647;
  pointer-events: none;
}
`;
  document.head.appendChild(style);
}
